# Bug 跟踪

> 约定（Claude/Codex 必须遵守）：用户报一个 bug → **先沿真实代码路径验真伪**（复现或定位根因）。
>
> **数据结构：一 bug 一文件。** 每条 bug 是 `docs/bugs/BUG-NNN[-slug].md` 一个独立文件；
> 本文件（`docs/BUGS.md`）只是「头部约定 + 自动生成的索引表」，索引区**勿手改**。
> 这样并发 agent 各写各的文件，永不在同一处产生 git 冲突；撞号也只是两个不同文件名，
> 由 develop 上的 settle 自动改号，不再有冲突标记手术。
>
> 新建一条：`dart run tool/bug.dart new <slug> [标题...]`（取「本地 + origin/develop + 本机已预留」最大号 + 1、生成骨架；
> 不 fetch、不遍历其它分支；本机并行工作区共用 `.git/` 里的预留计数，取到的号互不相同）。
>
> **索引是派生物，PR 不改它。** 下面 marker 之间的索引表只由 develop 上的 `bug-number-settle.yml` 重建并推送
> （develop 每收到一次改 `docs/bugs/` 的 push，就在最新尖端上跑 `bug.dart settle`：收口撞号 + reindex + `check --index`）。
> PR 只增改 `docs/bugs/` 下的单文件：`new` / `renumber` / `settle` 在分支上都不写索引，`reindex` 不在 develop 尖端就拒跑，
> `bug.dart check` 发现本分支改过索引区就报错。原因：GitHub 网页合并不认本地合并驱动，PR 与 develop 两边都改索引，
> PR 就变成 CONFLICTING，合一次 develop 又要重跑整轮 gate。分支上的索引区被改过（旧流程留下的）时，丢掉它、只留单文件：
> `git checkout "$(git merge-base HEAD origin/develop)" -- docs/BUGS.md`（先 `git fetch origin develop`）。
>
> **撞号全自动改号，分支上什么都不用做**：与别的机器撞号不用提前防、不用汇报，分支 / PR（含把 develop 合进来之后）
> 也**不要**跑 `settle` 或 `renumber` 改号——分支树上同号是设计内的常态，`bug.dart check` 与 `bugs_per_file_guard_test`
> 都不判红。合进 develop 后 `bug-number-settle.yml` 在最新尖端上跑 `settle`：每组同号文件里**最早进入 develop 首父链**的
> 那份保留原号，其余改到下一个空号（文件名 + 正文 H2 + 它那次合并带进来的代码/测试引用一起改），推送被拒就整轮重算，
> 被取消 / 乱序的 run 留下的撞号由下一次一并收口；号唯一只在 develop 尖端由 `check --index` 要求。
> 只有想换号的其它理由（不是撞号）才手动 `dart run tool/bug.dart renumber <old> <new>`
> （文件名 + 正文 H2 + 代码/测试引用一把改 + 自校验；别手改——文件名号与正文 H2 号不一致会让 `bugs_per_file_guard_test` 变红）。
> **自动进反馈**：develop 收到 push 时 `bug-feedback-sync.yml`（`tool/bug_feedback_sync.mjs`）把「① 未修复」的条目按 BUG 号
> 幂等同步成应用内反馈里的一条（开发者处理台可见）；勾上 `[x] ①` 自动标已修复，文件删掉 / 改号 / 标 ❌ 未复现自动结案。
> 不用再为仓库 BUG 手动 `fushi_cli feedback submit`（细节见 `docs/agent/build.md`「仓库 BUG 同步进反馈」）。
>
> 每条 bug 文件里：
> - **是真 bug** → 记报告日期、根因 `file:line`，然后：
>   - **① 修复**（根因修，不补丁），完成后把 `[ ] ①` 改成 `[x] ①`，记提交哈希。① 可以分几行记（已修部分 / 余项），
>     但**只要还有一行 `[ ] ①` 就算未修**（索引与反馈同步同一口径）；余项要另开一轮做的，拆成新号。
>   - **② 增加自动化测试**（最强可落地层：真 widget 行为 / CSS 生成器 / 源码扫描守卫；
>     纯视觉像素只能设备截图兜底并注明），完成后把 `[ ] ②` 改成 `[x] ②`，记测试文件。
> - **不是真 bug / 无法复现** → 也建一条，标「未复现」并说明，不勾 ① ②。
> - reader/WebView/导入/播放/布局类修复：代码正确 + 单测无回归后，仍需**设备肉眼复测原始失败路径**
>   （CLAUDE.md 验证纪律）；未做的在「备注」标注待补。
>
> 分层测试选型见 [docs/specs/2026-06-03-test-flow-refactor-*.md] 与各守卫测试范式
> （源码扫描：`test/pages/reader_paginate_lyrics_guard_static_test.dart` 的 `_functionSource`；
> CSS 生成器：`test/reader/reader_content_styles_test.dart`；widget 行为：`test/settings/`）。

---

<!-- BUGS-INDEX:BEGIN（自动生成，勿手改；只由 develop 上的 bug-number-settle.yml 重建，PR 不改这里）-->

> 共 6104 条。点号进各自文件。

| BUG | 修复 | 测试 | 标题 |
|---|:--:|:--:|---|
| [BUG-7136](bugs/BUG-7136-sched-admission-ignores-processors.md) | ✅ | ✅ | 准入只看槽位和内存，不看处理器，多进程脚本同时放行拖慢全机 |
| [BUG-7135](bugs/BUG-7135-sched-slot-held-while-waiting-worktree-lock.md) | ✅ | ✅ | 拿到本机槽才去等工作树锁，三分钟的测试占槽一小时 |
| [BUG-7134](bugs/BUG-7134-slow-test-files-hold-up-batch.md) | ✅ | ✅ | slow-test-files-hold-up-batch |
| [BUG-7133](bugs/BUG-7133-gal-dom-voice-write-index-lag.md) | ✅ | ✅ | TyranoScript DOM 语音写盘后，语音索引要等系统通知才看得到它 |
| [BUG-7132](bugs/BUG-7132-windows-wheel-starved-during-glide.md) | ✅ | ✅ | Windows 滚轮滑行期间输入被引擎唤醒饿死，拨了没反应、随后猛跳一段 |
| [BUG-7131](bugs/BUG-7131-sync-exit-warning-inner-pop-scope.md) | ✅ | ✅ | 同步进行中从内层页面返回误弹退出警告 |
| [BUG-7130](bugs/BUG-7130-popup-stuck-dict-label-not-full-width.md) | ✅ | ✅ | 查词弹窗词典名吸顶后，变色的底没铺满整行 |
| [BUG-7129](bugs/BUG-7129-today-stat-grid.md) | ✅ | ✅ | 首页「今日」小统计按固定宽度分列，长时长被截断 |
| [BUG-7128](bugs/BUG-7128-music-swipe-order.md) | ✅ | ✅ | 库页横滑未跟随自定义页签顺序 |
| [BUG-7127](bugs/BUG-7127-fullscreen-mine-notice-bottom-left.md) | ✅ | ✅ | 视频全屏制卡时「制卡中」跑到左下角，还比结果卡大一号 |
| [BUG-7126](bugs/BUG-7126-gate-lanes-held-by-rerun-tails.md) | ✅ | ✅ | gate-lanes-held-by-rerun-tails |
| [BUG-7125](bugs/BUG-7125-setup-silent-wait-on-sdk-launcher-lock.md) | ✅ | ✅ | setup-silent-wait-on-sdk-launcher-lock |
| [BUG-7124](bugs/BUG-7124-warm-batch-kills-next-snapshot-push.md) | ✅ | ✅ | warm-batch-kills-next-snapshot-push |
| [BUG-7123](bugs/BUG-7123-dist-batch-overhead-never-measured-on-linux.md) | ✅ | ✅ | dist-batch-overhead-never-measured-on-linux |
| [BUG-7122](bugs/BUG-7122-dart-test-green-never-remembered.md) | ✅ | ✅ | `dart test` 的包整批跑绿也从不进逐份缓存 |
| [BUG-7121](bugs/BUG-7121-command-rewrite-hooks-refuse-each-other.md) | ✅ | ✅ | 改写命令的几个钩子互相拒绝，会话要把重活重发一遍 |
| [BUG-7120](bugs/BUG-7120-popup-crumb-late-reflow.md) | ✅ | ✅ | 查词标题行的位置条晚到，词典名从一行折成两行、正文下移 |
| [BUG-7119](bugs/BUG-7119-stationary-hover-lookup-pointer-vs-anchor.md) | ✅ | ✅ | 鼠标停在字上再按查词键没有反应；滚动 / 翻页 / 关弹窗后原地再按也没有 |
| [BUG-7118](bugs/BUG-7118-popup-hover-wheel-shortcut-lost-modifiers.md) | ✅ | ✅ | Windows 网页区滚轮丢修饰键：弹窗内 Alt+滚轮只滚动、WebView 先认领后复习页 Ctrl+滚轮失效 |
| [BUG-7117](bugs/BUG-7117-cloud-box-concurrent-object-writes.md) | ✅ | ✅ | 同一信箱仓库并发取件在 Windows 上偶发写对象失败 |
| [BUG-7116](bugs/BUG-7116-youtube-backfill-overlap-cooldown-gate.md) | ✅ | ✅ | 断网加入的 YouTube 视频不补标题和封面；补取重叠、主动刷新被冷却拦住、下载占着封面门 |
| [BUG-7115](bugs/BUG-7115-macos-fifo-count-and-flock.md) | ✅ | ✅ | macOS 上调度器数不出编译令牌，真 cargo 一直等不到线程 |
| [BUG-7114](bugs/BUG-7114-same-name-asset-wrong-source.md) | ✅ | ✅ | 同名资产追踪到错误的源文件，应用资产改了仍命中绿结果缓存 |
| [BUG-7113](bugs/BUG-7113-nested-scheduler-wrapper-stays-local.md) | ✅ | ✅ | 变量里装着 heavy.dart 的测试被套两层，只能留在本机跑 |
| [BUG-7112](bugs/BUG-7112-stale-asset-bundle-green.md) | ✅ | ✅ | 删了资产后测试仍对着旧资产包跑绿，还记进共用缓存 |
| [BUG-7111](bugs/BUG-7111-linux-webview-fractional-scroll-rest-blur.md) | ✅ | ✅ | Linux：小说滚动停在某些位置时整页文字发虚 |
| [BUG-7110](bugs/BUG-7110-sched-relay-stale-job-done.md) | ✅ | ✅ | 转交给共用调度器的作业：事件在中间缓存，作业可能在补跑的批次开跑前就算做完 |
| [BUG-7109](bugs/BUG-7109-sched-handover-loses-job-state.md) | ✅ | ✅ | 换代移交只交回剩余单元：排队算进运行时限，不能再去的机器丢了，旧客户端会整份重跑 |
| [BUG-7108](bugs/BUG-7108-bash4-builtins-in-portable-scripts.md) | ✅ | ✅ | 几个工具脚本用了 bash 4 才有的 mapfile，macOS 自带 bash 3.2 上跑不起来 |
| [BUG-7107](bugs/BUG-7107-ci-queue-cancels-manual-rerun.md) | ✅ | ✅ | 有人手动重跑 develop 旧提交的检查，被队列清理当成「被新提交取代」撤掉 |
| [BUG-7106](bugs/BUG-7106-native-build-source-moved-poisons-store.md) | ✅ | ✅ | 编原生库期间源码变了，产物仍按旧源码键写戳记并存进整台机器共用的本机仓 |
| [BUG-7105](bugs/BUG-7105-popup-legacy-webkit-rect-mix.md) | ✅ | ✅ | 弹窗里多处把旧 WebKit 的元素框直接和视口坐标混用；扩展里 MDX 页内跳转滚的是网页 |
| [BUG-7104](bugs/BUG-7104-popup-sticky-title-hit-offset.md) | ✅ | ✅ | 查词弹窗滚动后词典标题的点击区偏移 |
| [BUG-7103](bugs/BUG-7103-popup-table-export-css-override.md) | ✅ | ✅ | 词典表格制卡后撑破卡片、表头错位，词典自己的表格样式被默认样式压掉 |
| [BUG-7102](bugs/BUG-7102-leaderboard-wrangler-error-output.md) | ✅ | ✅ | 部署前置核对的报错：注解只剩一行、会带出账户邮箱，诊断出错时盖掉原错误 |
| [BUG-7101](bugs/BUG-7101-feedback-sample-file-formats-missing.md) | ✅ | ✅ | 反馈附件收不下能导入的漫画包、词典包和部分音视频格式 |
| [BUG-7100](bugs/BUG-7100-node-cli-ignores-env-proxy.md) | ✅ | ✅ | 需要代理的环境里，拍板台等命令行脚本不走代理，报 401 |
| [BUG-7099](bugs/BUG-7099-metadata-error-source-name-repeated.md) | ✅ | ✅ | 资料源报错里源名写两遍（AniList AniList …） |
| [BUG-7098](bugs/BUG-7098-txt-glued-titles-vs-prose.md) | ✅ | ✅ | TXT 分章：正文句子被当成卷或章，真卷名真章名又会被误丢 |
| [BUG-7097](bugs/BUG-7097-scan-scope-guard-cross-scope-roots.md) | ✅ | ✅ | 扫描范围守卫跨作用域串根、漏认经实例绕回的递归与模式变量遮蔽 |
| [BUG-7096](bugs/BUG-7096-real-wait-default-timeout-truncates-test.md) | ✅ | ✅ | 等待 helper 的默认时限盖过普通 test() 自己声明的超时 |
| [BUG-7095](bugs/BUG-7095-ci-red-watch-wakes-for-develop-red.md) | ✅ | ✅ | develop 自己的红也会叫醒 PR 会话 |
| [BUG-7094](bugs/BUG-7094-rerun-waits-for-paused-node.md) | ✅ | ✅ | 复验红测试时等一台已暂停的机器，白等 10 分钟 |
| [BUG-7093](bugs/BUG-7093-sched-generation-collision.md) | ✅ | ✅ | 两条改调度器的 PR 总会取到同一个代数 |
| [BUG-7092](bugs/BUG-7092-manga-ai-ocr-text-loses-glyph-anchors.md) | ✅ | ✅ | manga-ai-ocr-text-loses-glyph-anchors |
| [BUG-7091](bugs/BUG-7091-popup-head-meta-inline-flip.md) | ✅ | ✅ | 查词弹窗在某些宽度下一直抖：词条头第二行在第一行里外来回翻 |
| [BUG-7090](bugs/BUG-7090-windows-hdr-off-screen-stale.md) | ✅ | ✅ | Windows：关掉 HDR 输出（退出播放页）后画面停住，程序仍在正常运行 |
| [BUG-7089](bugs/BUG-7089-srs-trash-select-all-dead-button.md) | ✅ | ✅ | 已删除的笔记：点全选后马上点恢复或永久删除没反应 |
| [BUG-7088](bugs/BUG-7088-develop-guards-red-after-0101-merges.md) | ✅ | ✅ | 2027-01-01 合并后 develop 上 4 个守卫和 2 处 analyze 是红的 |
| [BUG-7087](bugs/BUG-7087-update-segment-timeout-drops-progress.md) | ✅ | ✅ | 更新下载中途网络卡一下，进度归零从头重下 |
| [BUG-7086](bugs/BUG-7086-selected-row-foreground-contrast.md) | ✅ | ✅ | 选中行文字与底色撞色（视频章节、制作台步骤、快捷键侧栏、声音列表） |
| [BUG-7085](bugs/BUG-7085-music-volume-slider-no-end-inset.md) | ✅ | ✅ | 音乐播放条的音量滑杆顶到弹层右边缘 |
| [BUG-7084](bugs/BUG-7084-jellyfin-book-sync-silent-when-item-gone.md) | ✅ | ✅ | Jellyfin 上改名 / 移动文件后书类进度静默停止同步 |
| [BUG-7083](bugs/BUG-7083-theme-card-label-corner-clipped.md) | ✅ | ✅ | 主题卡名称的首尾字被圆角切掉一角 |
| [BUG-7082](bugs/BUG-7082-jellyfin-book-sync-retries-401.md) | ✅ | ✅ | Jellyfin 书类进度同步在登录失效后每 15 分钟一直重试 |
| [BUG-7081](bugs/BUG-7081-disc-menu-eof-latch-pause-seeks-zero.md) | ✅ | ✅ | 从原盘菜单进正片后，按暂停直接跳回 0:00 |
| [BUG-7080](bugs/BUG-7080-card-menu-clipped-long-press-lost.md) | ✅ | ✅ | 卡片右键菜单显示不全，长按不再出抽屉 / 面板 |
| [BUG-7079](bugs/BUG-7079-develop-guards-red-0101.md) | ✅ | ✅ | develop 上 11 个守卫套件与 analyze 既有红 |
| [BUG-7078](bugs/BUG-7078-server-gate-unused-imports.md) | ✅ | ✅ | fushi_server gate：三处多余 import 让 server 检查一直红 |
| [BUG-7077](bugs/BUG-7077-srs-purge-rebuilds-alias-table-per-note.md) | ✅ | ✅ | srs-purge-rebuilds-alias-table-per-note |
| [BUG-7076](bugs/BUG-7076-popup-webview-creation-failure.md) | ✅ | ✅ | Windows 上网页视图建不起来时查词一片空白，没有任何提示 |
| [BUG-7075](bugs/BUG-7075-mihon-sidecar-orphan-after-exit.md) | ✅ | ✅ | macOS / Linux 上 Fushi 退出后，漫画源的 Java 进程还留在后台占满 CPU |
| [BUG-7074](bugs/BUG-7074-hidden-library-in-continue-row.md) | ✅ | ✅ | 关掉的 Jellyfin / Emby 媒体库，里面的节目还出现在首页「继续」 |
| [BUG-7073](bugs/BUG-7073-lnreader-plugin-error-module-missing.md) | ✅ | ✅ | LNReader 官方索引里 46 个插件装上就报「Module not available」，完全不能用 |
| [BUG-7072](bugs/BUG-7072-split-cour-sorted-after-later-seasons.md) | ✅ | ✅ | 一季分两段的动画按总集号命名时，后半段被折到后面几季 |
| [BUG-7071](bugs/BUG-7071-rate-limit-shown-as-storage-full.md) | ✅ | ✅ | 云盘请求太频繁被限流，界面却说云端空间已满 |
| [BUG-7070](bugs/BUG-7070-network-image-cache-200-cap.md) | ✅ | ✅ | 远程封面磁盘缓存只留 200 张，封面多的书架每次进去都重新下载 |
| [BUG-7069](bugs/BUG-7069-pitch-field-duplicate-positions.md) | ✅ | ✅ | 多本音调词典时卡片里同一个音调重复 |
| [BUG-7068](bugs/BUG-7068-manga-crop-lost-without-suggestions.md) | ✅ | ✅ | 高级制卡里裁了漫画页，卡片仍是整页 |
| [BUG-7067](bugs/BUG-7067-linux-anki-media-path-sandbox.md) | ✅ | ✅ | Linux 上 Anki 读不到媒体路径，制卡全部失败 |
| [BUG-7066](bugs/BUG-7066-pdf-restore-drifts-back.md) | ✅ | ✅ | PDF 每次重开都回到更前面的一页 |
| [BUG-7065](bugs/BUG-7065-audiobook-follow-lands-wrong-page.md) | ✅ | ✅ | 听书时个别句子让页面多翻一页，下一句又翻回来 |
| [BUG-7064](bugs/BUG-7064-sentence-splits-inside-token.md) | ✅ | ✅ | 英文句点夹在 NO.11、3.5 里也被当成句末 |
| [BUG-7063](bugs/BUG-7063-subtitle-body-rebuild-overlap.md) | ✅ | ✅ | 同一本字幕书并发重建正文，书内锚点被搬两次 |
| [BUG-7062](bugs/BUG-7062-screen-ocr-kept-session-late-frames.md) | ✅ | ✅ | screen-ocr-kept-session-late-frames |
| [BUG-7061](bugs/BUG-7061-sonnet-grain-odd-point-count.md) | ✅ | ✅ | 歌词动画「商籁」开后期颗粒时，部分窗口大小下每帧报错、画面出不来 |
| [BUG-7060](bugs/BUG-7060-txt-rechapter-cast-lines-shift.md) | ✅ | ✅ | TXT 书换分章写法后，朗读选角里逐句指定的角色对到别的句子 |
| [BUG-7059](bugs/BUG-7059-txt-rechapter-audiobook-cue-chapter-href.md) | ✅ | ✅ | TXT 书换分章写法后，有声书字幕的章节文件名还指着旧章 |
| [BUG-7058](bugs/BUG-7058-db-create-not-atomic.md) | ✅ | ✅ | 首次建库半路被杀，之后再也打不开 |
| [BUG-7057](bugs/BUG-7057-mihon-sidecar-login-session-header-overflow.md) | ✅ | ✅ | mihon-sidecar-login-session-header-overflow |
| [BUG-7056](bugs/BUG-7056-android-permission-result-null-callback.md) | ✅ | ✅ | Android 从系统设置页返回时闪退：权限插件调用空回调 |
| [BUG-7055](bugs/BUG-7055-epub-href-literal-hash.md) | ✅ | ✅ | EPUB 里文件名带 # 或 ? 的章节、图片打不开，目录跳转落错 |
| [BUG-7054](bugs/BUG-7054-lookup-back-leaves-page.md) | ✅ | ✅ | 制卡重放页、texthooker、卡片浏览预览里查词时按返回，直接离开页面 |
| [BUG-7053](bugs/BUG-7053-music-crossfade-seek-past-fade-start.md) | ✅ | ✅ | 开着交叉淡入时拖到歌尾，会立刻切到下一首 |
| [BUG-7052](bugs/BUG-7052-review-mining-hand-edited-fields-dropped.md) | ✅ | ✅ | 制卡落进 Fushi 复习时，落卡前手改的字段不生效 |
| [BUG-7051](bugs/BUG-7051-audio-track-choice-saved-when-switch-failed.md) | ✅ | ✅ | 切音轨失败时，没生效的选择已经存下来 |
| [BUG-7050](bugs/BUG-7050-video-volume-lowered-by-config-limit.md) | ✅ | ✅ | 切到音量上限更低的配置，用户存的音量被压低且不恢复 |
| [BUG-7049](bugs/BUG-7049-lyric-animation-lookup-highlight.md) | ✅ | ✅ | lyric-animation-lookup-highlight |
| [BUG-7048](bugs/BUG-7048-popup-head-meta-toggle-layout.md) | ✅ | ✅ | 宽查词页里点开词频 / 音调来源后显示不全，音调药丸收起后整枚消失 |
| [BUG-7047](bugs/BUG-7047-jellyfin-book-recheck-outlives-page.md) | ✅ | ✅ | 打开过书或漫画页后每次切回窗口都会问一遍 Jellyfin |
| [BUG-7046](bugs/BUG-7046-shared-dir-movies-extras-unowned.md) | ✅ | ✅ | shared-dir-movies-extras-unowned |
| [BUG-7045](bugs/BUG-7045-music-library-masthead-never-collapses.md) | ✅ | ✅ | music-library-masthead-never-collapses |
| [BUG-7044](bugs/BUG-7044-jellyfin-mark-played-jumps-to-end.md) | ✅ | ✅ | 在 Jellyfin 上点「标为已播放」把本机跳到末尾 |
| [BUG-7043](bugs/BUG-7043-gal-same-moment-callsite-duplicate-lines.md) | ✅ | ✅ | 同一系统绘字函数的两个调用点同时送来同一句，工作台每句出现两遍 |
| [BUG-7042](bugs/BUG-7042-fingerprint-stop-before-join.md) | ✅ | ✅ | 互联 host 停机恰逢本机制卡查文件状态：制卡要的指纹计算被打断，停机还等它停下 |
| [BUG-7041](bugs/BUG-7041-pdf-manga-rollback-deletes-restored-book.md) | ✅ | ✅ | 就地恢复的同名书被后续步骤失败的回滚删掉 |
| [BUG-7040](bugs/BUG-7040-nested-flutter-test-wipes-running-assets.md) | ✅ | ✅ | nested-flutter-test-wipes-running-assets |
| [BUG-7039](bugs/BUG-7039-mine-lost-when-popup-changes.md) | ✅ | ✅ | 点制卡后马上关弹窗或查下一个词，这张卡没做成也没有提示 |
| [BUG-7038](bugs/BUG-7038-txt-chapter-rule-not-stored.md) | ✅ | ✅ | TXT 书不存卷章层级与章节写法，重新导入恢复时章节与阅读位置错位 |
| [BUG-7037](bugs/BUG-7037-native-player-no-proxy-bypasses-relay.md) | ✅ | ✅ | 用户环境设了 NO_PROXY 时，播放器绕开应用内中继直连 |
| [BUG-7036](bugs/BUG-7036-ci-windows-gated-cases-never-run.md) | ✅ | ✅ | ci-windows-gated-cases-never-run |
| [BUG-7035](bugs/BUG-7035-windows-nvidia-d3d11-driver-null-critical-section.md) | 🚧 | 🚧 | Windows 上 NVIDIA D3D11 驱动里访问冲突闪退 |
| [BUG-7034](bugs/BUG-7034-dict-browse-refresh-after-db-close.md) | ✅ | ✅ | 开过词典翻阅后退出 / 换库，抛「词典仓库还没建」未捕获异常 |
| [BUG-7033](bugs/BUG-7033-music-ab-loop-crossfades-away.md) | ✅ | ✅ | 音乐 A-B 循环的区间靠近曲尾时，交叉淡入会切走下一首 |
| [BUG-7032](bugs/BUG-7032-music-crossfade-completed-count.md) | ✅ | ✅ | 开了交叉淡入，音乐的「听完次数」漏记 |
| [BUG-7031](bugs/BUG-7031-masthead-buttons-touch-target-40.md) | ✅ | ✅ | 手机页头的图标按钮只有 40 宽可点 |
| [BUG-7030](bugs/BUG-7030-music-analysis-cancel-other-consumer.md) | ✅ | ✅ | 音乐分析：一处退出会取消别处正在等的分析 |
| [BUG-7029](bugs/BUG-7029-advanced-mining-manual-dismiss.md) | ✅ | ✅ | 高级制卡提交后无法手动关闭 |
| [BUG-7028](bugs/BUG-7028-ext-youtube-mine-bot-check.md) | ✅ | ✅ | 浏览器扩展 YouTube 制卡：YouTube 判 bot 时整张卡失败 |
| [BUG-7027](bugs/BUG-7027-flutter-test-kernel-per-file.md) | ✅ | ✅ | flutter-test-kernel-per-file |
| [BUG-7026](bugs/BUG-7026-sgre-repacked-voice-archive.md) | ✅ | ✅ | 命运石之门（SGRE）装第三方配音补丁后，游戏有声但取不到语音 |
| [BUG-7025](bugs/BUG-7025-music-disc-art-visibility.md) | ✅ | ✅ | 互联盘面图：没解锁的设备能取到上锁专辑的扫描图 |
| [BUG-7024](bugs/BUG-7024-shared-pool-double-wake-and-idle-hold.md) | ✅ | ✅ | 共用云机池：一个号叫两台、空机器被整池占住、占用者认错 |
| [BUG-7023](bugs/BUG-7023-audiobook-relisten-stuck-at-normal-speed.md) | ✅ | ✅ | 有声书往回跳后一直是 1 倍速，倍速按钮却还显示原来的倍速 |
| [BUG-7022](bugs/BUG-7022-srs-card-long-press-select-too-slow.md) | ✅ | ✅ | 复习卡里的词典释义长按选不了字（安卓要按住近一秒） |
| [BUG-7021](bugs/BUG-7021-tyrano-voice-ownership-lost-on-teardown.md) | ✅ | ✅ | TyranoScript 退出瞬间正在取的语音被改按时间猜，可能配错台词 |
| [BUG-7020](bugs/BUG-7020-sched-session-job-black-box.md) | ✅ | ✅ | 会话作业交给开发机后没有任何消息，跑完的批次也要等整个作业结束才交回 |
| [BUG-7019](bugs/BUG-7019-linux-absolute-pointer-taken-as-gamepad.md) | ✅ | ✅ | Linux 把虚拟机数位板等绝对坐标指针当成手柄，焦点被「摇杆」不停推走 |
| [BUG-7018](bugs/BUG-7018-cloud-pool-split-by-scheduler.md) | ✅ | ✅ | 每个调度器各有一套云机，互相用不上 |
| [BUG-7017](bugs/BUG-7017-sched-retired-queue-goes-on.md) | ✅ | ✅ | 调度器换代后，旧的那个带着自己的队列继续排，和新的抢云机 |
| [BUG-7016](bugs/BUG-7016-sched-cloud-box-shared-ref.md) | ✅ | ✅ | 两个调度器同时读一份信箱仓库，抢同一个 ref，正在干活的云机被判不可达 |
| [BUG-7015](bugs/BUG-7015-anti-leech-state-shared-across-torrents.md) | ✅ | ✅ | 同时下两个种子的正常用户被反吸血误封 |
| [BUG-7014](bugs/BUG-7014-sched-called-machine-never-came-unexplained.md) | ✅ | ✅ | 叫云机被受理了却一台都没来，日志里查不到原因 |
| [BUG-7013](bugs/BUG-7013-sched-snapshot-uplink-crowded.md) | ✅ | ✅ | 十几台云机同时等同一条上行，代码谁也传不完 |
| [BUG-7012](bugs/BUG-7012-sched-never-ran-counted-as-failed.md) | ✅ | ✅ | 测试一次都没在云端开跑，却被记成「每台云机都失败过」 |
| [BUG-7011](bugs/BUG-7011-interconnect-title-slash-rejected.md) | ✅ | ✅ | 书名里有斜杠就传不上互联主机 |
| [BUG-7010](bugs/BUG-7010-sched-generation-record-left-behind.md) | ✅ | ✅ | 改了调度代码却没更新登记的代数，新检出全落进私有调度器 |
| [BUG-7009](bugs/BUG-7009-ftp-reply-polling-300ms.md) | ✅ | ✅ | FTP 同步每条命令至少空等 0.3 秒，应答分包时还会卡满超时 |
| [BUG-7008](bugs/BUG-7008-sched-queue-never-shorter-asks-no-machine.md) | ✅ | ✅ | 排队一直不见短，却不再多叫云机 |
| [BUG-7007](bugs/BUG-7007-modal-sheet-dead-tab-stop.md) | ✅ | ✅ | 窄屏底部弹层里 Tab 会停在一个看不见的空站上，按确认键没反应 |
| [BUG-7006](bugs/BUG-7006-sched-waiters-crowd-out-compiler.md) | ✅ | ✅ | 排队的客户端占满内存，内核杀掉编译进程，测试起步就不动 |
| [BUG-7005](bugs/BUG-7005-music-lookup-swipe-close-keeps-paused.md) | ✅ | ✅ | 音乐歌词页查词弹窗逐层关或滑动关掉后不续播 |
| [BUG-7004](bugs/BUG-7004-gal-overlay-click-shield-lookup-disabled.md) | ✅ | ✅ | 关闭游戏内查词时点击查词卡内部会穿透推进 galgame 文本 |
| [BUG-7003](bugs/BUG-7003-srs-card-lookup-popup-input-bridge-missing.md) | ✅ | ✅ | SRS 卡面查词弹窗未接入输入回传桥且关词典未开放鼠标通道 |
| [BUG-7002](bugs/BUG-7002-shortcut-mouse-recorder-no-pointer-claim.md) | ✅ | ✅ | 快捷键设置页鼠标录制未认领指针，按侧键同步触发外层返回退出设置页 |
| [BUG-7001](bugs/BUG-7001-reader-manga-esc-dismiss-all-popup-layers.md) | ✅ | ✅ | 阅读器与漫画页 Esc/关闭词典一次清整栈与视频页逐层关闭不统一 |
| [BUG-7000](bugs/BUG-7000-windows-parked-dict-popup-os-focus-trap.md) | ✅ | ✅ | Windows 嵌套查词弹窗退入停驻槽后 OS 焦点卡死导致 Esc 失效 |
| [BUG-6999](bugs/BUG-6999-extension-sends-raw-token-when-host-capability-unknown.md) | ✅ | ✅ | 扩展问不出词典媒体该用哪种凭据时，把原 token 交给页面拼进图片地址 |
| [BUG-6998](bugs/BUG-6998-extension-errors-point-server-users-to-app-settings.md) | ✅ | ✅ | 浏览器扩展连 fushi_server 或手动地址出错时，提示仍叫人去本机 Fushi 的设置里找 |
| [BUG-6997](bugs/BUG-6997-popup-source-toggle-per-frame-webview-resize.md) | ✅ | ✅ | 应用外查词展开 / 收起句子时逐帧改 WebView 高度，快捷跳转按钮条停顿与分步跳变 |
| [BUG-6996](bugs/BUG-6996-extension-http-only-cannot-reach-https-server.md) | ✅ | ✅ | 浏览器扩展只会说 http，连不上放在 https 后面的 fushi_server |
| [BUG-6995](bugs/BUG-6995-popup-nav-m3e-opaque-white-bar.md) | ✅ | ✅ | Fushi 设计系统下快捷跳转按钮条铺整宽白底、两侧露出白色空白 |
| [BUG-6994](bugs/BUG-6994-subagent-wait-cap-hides-backlog.md) | ✅ | ✅ | subagent-wait-cap-hides-backlog |
| [BUG-6993](bugs/BUG-6993-native-builds-had-no-machine-wide-limit.md) | ✅ | ✅ | 几个工作区同时备原生库时整机没有并发与内存上限 |
| [BUG-6992](bugs/BUG-6992-session-pool-never-asks-first-machine.md) | ✅ | ✅ | session-pool-never-asks-first-machine |
| [BUG-6991](bugs/BUG-6991-script-tests-booked-as-builds.md) | ✅ | ✅ | 几秒的脚本测试按 8 GB 重活订，排队比运行长几百倍 |
| [BUG-6990](bugs/BUG-6990-sched-unclaimed-grant-holds-slot.md) | ✅ | ✅ | 没人接的本机授权一直占着槽，机器看起来总是满的 |
| [BUG-6989](bugs/BUG-6989-dictionary-update-not-synced.md) | ✅ | ✅ | 词典更新后别的设备收不到新版，旧版越堆越多 |
| [BUG-6988](bugs/BUG-6988-netflix-card-source-title-only-site-name.md) | ✅ | ✅ | 网飞制卡的来源只有「Netflix」，没有剧名和集数 |
| [BUG-6987](bugs/BUG-6987-android-check-download-cut-rebuilt-elsewhere.md) | ✅ | ✅ | 安卓编译检查因下载依赖断网失败，整个在另一台机器从头再编 |
| [BUG-6986](bugs/BUG-6986-inprocess-json-cli-hijacks-test-stdout.md) | ✅ | ✅ | fushi_server 整包测试里有几份「没有任何输出」，整批判红，要手动重跑 |
| [BUG-6985](bugs/BUG-6985-ctl-favorite-clear-deletes-locked.md) | ✅ | ✅ | AI / 命令行清空收藏句会连上锁作品的一起删掉 |
| [BUG-6984](bugs/BUG-6984-test-loopback-client-uses-env-proxy.md) | ✅ | ✅ | 设了代理的机器上，接本机假服务器的 https 测试必红 |
| [BUG-6983](bugs/BUG-6983-ctl-media-lock-bypass.md) | ✅ | ✅ | 控制通道与AI按条目键取书、字幕书、视频时不查媒体锁 |
| [BUG-6982](bugs/BUG-6982-cloud-session-mailbox-not-attached.md) | ✅ | ✅ | 云端会话没挂信箱仓库时悄悄退回本机，机器池一台都用不上 |
| [BUG-6981](bugs/BUG-6981-video-card-rereads-whole-file.md) | ✅ | ✅ | 视频制卡先整份读视频算指纹，不要的图片 / 音频也照抽 |
| [BUG-6980](bugs/BUG-6980-manga-volume-order-not-natural.md) | ✅ | ✅ | 漫画导入：卷 / 系列按字典序排，全角数字的页名也排错 |
| [BUG-6979](bugs/BUG-6979-windows-card-face-webview-blank.md) | 🚧 | 🚧 | Windows 复习卡释义与笔记编辑器释义预览空白，根因未定位 |
| [BUG-6978](bugs/BUG-6978-auto-reposition-skips-unpositioned.md) | ✅ | ✅ | 自动按词频重排只给新制的卡记位置，其余没有位置的新卡一直排在最后（误报：复习侧没有自动重排） |
| [BUG-6977](bugs/BUG-6977-gal-kirikiri-direct-card-term-highlight-single-char.md) | ✅ | ✅ | KiriKiri 游戏内查词弹卡后，台词只亮点中的一个字 |
| [BUG-6976](bugs/BUG-6976-fushi-review-work-tags.md) | ✅ | ✅ | 制到 Fushi 复习的卡没有附加作品的自定义标签 |
| [BUG-6975](bugs/BUG-6975-linux-popup-mine-reply-lost.md) | ✅ | ✅ | Linux 查词弹窗制卡成功却提示导出失败 |
| [BUG-6974](bugs/BUG-6974-lookup-refine-row-per-frame-webview-resize.md) | ✅ | ✅ | 换词词块行出现 / 切换时逐帧改同列 WebView 的高度 |
| [BUG-6973](bugs/BUG-6973-card-fingerprint-bluray-episode-virtual-path.md) | ✅ | ✅ | card-fingerprint-bluray-episode-virtual-path |
| [BUG-6972](bugs/BUG-6972-reclaimer-child-delete-voids-pending-dir.md) | ✅ | ✅ | reclaimer-child-delete-voids-pending-dir |
| [BUG-6971](bugs/BUG-6971-shared-scheduler-taken-by-unreleased-branch.md) | ✅ | ✅ | 未发布的分支一跑测试就顶掉正在服务的共用调度器 |
| [BUG-6970](bugs/BUG-6970-audiobook-numeric-dir-leaks-after-release.md) | ✅ | ✅ | audiobook-numeric-dir-leaks-after-release |
| [BUG-6969](bugs/BUG-6969-sched-quick-and-keep-estimates.md) | ✅ | ✅ | 小作业按权重而不是按时间判，准备失败两处记账不一致 |
| [BUG-6968](bugs/BUG-6968-video-quality-lock-lost-on-reconnect.md) | ✅ | ✅ | video-quality-lock-lost-on-reconnect |
| [BUG-6967](bugs/BUG-6967-settings-masthead-scroll-progress.md) | ✅ | ✅ | 设置页页头完全收起后仍随滚轮补间重复重建 |
| [BUG-6966](bugs/BUG-6966-android-popup-see-through-hcpp.md) | ✅ | ✅ | Android 自编包的查词弹窗没有底，词条直接叠在书页上 |
| [BUG-6965](bugs/BUG-6965-windows-update-concurrent-launcher-installer-race.md) | ✅ | ✅ | Windows 应用内更新缺少单实例互斥：双更新链并发写目录并撞进 DLL 替换空窗（找不到 fbdcdio_paranoia-2.dll） |
| [BUG-6964](bugs/BUG-6964-paused-read-unit-accounting.md) | ✅ | ✅ | 停表期间翻动后，恢复阅读会重复计数或误扣字数和页数 |
| [BUG-6963](bugs/BUG-6963-study-clock-millisecond-drift.md) | ✅ | ✅ | 高频阅读事件逐次截掉不足一毫秒，读速随采样频率漂移 |
| [BUG-6962](bugs/BUG-6962-ankiconnect-https-plain-socket.md) | ✅ | ✅ | AnkiConnect 开启 HTTPS 后连接工厂仍用明文 Socket，导致向 HTTPS 端口发明文 HTTP 报 400 |
| [BUG-6961](bugs/BUG-6961-manga-webtoon-visible-page-no-text.md) | ✅ | ✅ | 条漫滚进视口的页没有文字层，识别过的气泡点不出字 |
| [BUG-6960](bugs/BUG-6960-webtoon-touch-scroll-not-native.md) | ✅ | ✅ | 手机端条漫滚动不如原生列表顺滑 |
| [BUG-6959](bugs/BUG-6959-continuous-page-viewport-gap.md) | ✅ | ✅ | 连续滚动整屏翻动时，相邻可见区间之间漏掉整行 |
| [BUG-6958](bugs/BUG-6958-extension-sentence-tts-fallback.md) | ✅ | ✅ | 浏览器插件制卡忽略例句 TTS 兜底发音 |
| [BUG-6957](bugs/BUG-6957-srs-card-frequency-placeholder.md) | ✅ | ✅ | 没有词频的词，复习卡上显示「9999999」 |
| [BUG-6956](bugs/BUG-6956-windows-reader-study-focus.md) | ✅ | ✅ | Windows 阅读时钟误把 WebView2 取得焦点当成切窗 |
| [BUG-6955](bugs/BUG-6955-fushidicts-multi-path-deinflect-drops-glossaries.md) | ✅ | ✅ | 查词多变形路径同词头先到先得导致主力词典释义被丢弃 |
| [BUG-6954](bugs/BUG-6954-video-mine-notice-hover.md) | ✅ | ✅ | 悬停视频制卡气泡时撤销按钮上下闪动，撤销后下一张卡停表 |
| [BUG-6953](bugs/BUG-6953-api-server-missing-dictionary-media-route.md) | ✅ | ✅ | 浏览器扩展连着 app 时，查词弹窗里的词典图片全部取不到 |
| [BUG-6952](bugs/BUG-6952-video-loop-clock-target.md) | ✅ | ✅ | 视频循环当前句在紧邻字幕交接时反复跳到上一句 |
| [BUG-6951](bugs/BUG-6951-winfsp-sidecar-validation.md) | ✅ | ✅ | Windows 虚拟盘路径校验报 1005，刮削仍下载无法写入的图片 |
| [BUG-6950](bugs/BUG-6950-per-suite-green-cache.md) | ✅ | ✅ | 改一行就把没受影响的测试全部重跑 |
| [BUG-6949](bugs/BUG-6949-sched-idle-while-queued.md) | ✅ | ✅ | 几百份测试在排队，本机却空着，准备到一半的云机停掉重来 |
| [BUG-6948](bugs/BUG-6948-disk-fills-from-reproducible-files.md) | ✅ | ✅ | 可再生产物与被杀的 git 传输把磁盘写满 |
| [BUG-6947](bugs/BUG-6947-cli-launcher-reads-real-install-dirs.md) | ✅ | ✅ | CLI 测试在装了 Fushi 的 macOS 上必红：启动器查找读到真实 /Applications |
| [BUG-6946](bugs/BUG-6946-link-music-cover-missing.md) | ✅ | ✅ | 关系网与「同一作品」里的歌曲、专辑不显示封面 |
| [BUG-6945](bugs/BUG-6945-dart-test-spellings-bypass-scheduler.md) | ✅ | ✅ | Dart 测试换个写法就不进调度器 |
| [BUG-6944](bugs/BUG-6944-linux-screen-stays-awake-after-reading.md) | ✅ | ✅ | Linux 打开过书之后系统不再自动锁屏，直到退出 Fushi |
| [BUG-6943](bugs/BUG-6943-lens-japanese-strips-latin-word-spaces.md) | ✅ | ✅ | Google Lens 识别语言为日语时，英文单词之间的空格被删掉 |
| [BUG-6942](bugs/BUG-6942-sheet-full-detent-bottom-content-cut.md) | ✅ | ✅ | 底部面板展开到全高后，贴底的输入栏被屏幕底边切掉 |
| [BUG-6941](bugs/BUG-6941-ai-refusal-misreported-as-reasoning-setting.md) | ✅ | ✅ | 没开推理却提示「请把推理改为默认」 |
| [BUG-6940](bugs/BUG-6940-sheet-reversed-list-drag-closes.md) | ✅ | ✅ | 底部面板里翻看 AI 长回复，面板被收起 |
| [BUG-6939](bugs/BUG-6939-interconnect-test-connection-p2p-url-rejected.md) | ✅ | ✅ | 互联「测试连接」对 P2P 地址恒失败 |
| [BUG-6938](bugs/BUG-6938-media-server-subpages-bounce-when-services-off.md) | ✅ | ✅ | 「在线服务」模块关着时，媒体服务器页里点任何一种服务器都弹回 |
| [BUG-6937](bugs/BUG-6937-duplicate-card-skips-after-mining.md) | ✅ | ✅ | 给已有卡的词再制卡后不执行制卡后动作 |
| [BUG-6936](bugs/BUG-6936-popup-browse-button-squeezes-dict-name.md) | ✅ | ✅ | MDX 词典标题被翻阅按钮挤成竖排 |
| [BUG-6935](bugs/BUG-6935-status-bar-icons-ignore-page-top-color.md) | ✅ | ✅ | 安卓浅色主题下黑底页面的状态栏图标看不清 |
| [BUG-6934](bugs/BUG-6934-youtube-dubbed-audio-track-picked.md) | ✅ | ✅ | 多语言配音的 YouTube 视频时而进到配音音轨 |
| [BUG-6933](bugs/BUG-6933-lyric-visualizer-wall-clock-frames.md) | ✅ | ✅ | 全屏歌词动画按墙钟推进，与出帧时间对不上 |
| [BUG-6932](bugs/BUG-6932-cloud-batch-outlives-session.md) | ✅ | ✅ | 云机上会话已经断开，批次还照跑 |
| [BUG-6931](bugs/BUG-6931-popup-settings-chip-touch-width.md) | ✅ | ✅ | 弹窗设置面板里的短名按钮块触屏命中区不足 44 |
| [BUG-6930](bugs/BUG-6930-develop-batch1-leftover-reds.md) | 🚧 | 🚧 | 2026-12-30 第一批集成合入后 develop 自己还红的几处，所有 PR 的 CI 必红 |
| [BUG-6929](bugs/BUG-6929-dead-scheduler-trial-holds-node.md) | ✅ | ✅ | 调度器退出后，它派出的「试跑批」还占着云机两小时，健康的机器没人用 |
| [BUG-6928](bugs/BUG-6928-text-menu-covers-edited-text-ui-scale.md) | ✅ | ✅ | 界面缩放不是 100% 时，文字菜单错位、盖住正在编辑的字 |
| [BUG-6927](bugs/BUG-6927-reader-author-font-size-family-ignores-user-settings.md) | ✅ | ✅ | 书里写死字号 / 字体时，阅读设置落不到正文 |
| [BUG-6926](bugs/BUG-6926-reader-author-dark-text-unreadable-on-dark-theme.md) | ✅ | ✅ | 深色主题下，书里写死的深色字看不见 |
| [BUG-6925](bugs/BUG-6925-reader-docked-bar-covers-text.md) | ✅ | ✅ | 阅读器工具栏选「贴边」时，栏盖住正文底部几行 |
| [BUG-6924](bugs/BUG-6924-video-profile-switch-remaining-startup-prefs.md) | ✅ | ✅ | 切换配置后，已打开的视频页有五项设置仍停在开片时的值 |
| [BUG-6923](bugs/BUG-6923-cloud-push-promisor-lookup.md) | ✅ | ✅ | 推快照给云机前在部分克隆里问「有没有这个提交」，一问一分多钟，被当成推送卡住杀掉 |
| [BUG-6922](bugs/BUG-6922-develop-guards-red-after-1230-merges.md) | 🚧 | ✅ | 12-30 几次合并后 develop 上 analyze 与四条守卫是红的 |
| [BUG-6921](bugs/BUG-6921-sched-cloud-not-asked-while-overloaded.md) | ✅ | ✅ | 本机过载、排着一个多小时的测试，云端机器一台也没叫 |
| [BUG-6920](bugs/BUG-6920-emby-uhd-stream-disconnect-seamless-resume.md) | ✅ | ✅ | emby-uhd-stream-disconnect-seamless-resume |
| [BUG-6919](bugs/BUG-6919-ajatt-sequel-season-not-found.md) | ✅ | ✅ | ajatt-sequel-season-not-found |
| [BUG-6918](bugs/BUG-6918-paged-list-next-page-failure-silent.md) | ✅ | ✅ | 分页列表下一页失败时没有提示也没有重试 |
| [BUG-6917](bugs/BUG-6917-settings-row-release-dark-flash.md) | ✅ | ✅ | 设置行松手时整行闪一下深灰 |
| [BUG-6916](bugs/BUG-6916-video-controls-zero-duration-fade.md) | ✅ | ✅ | 墨水屏或减弱动态效果下，控制条与阅读器换章遮罩在构建途中标脏 |
| [BUG-6915](bugs/BUG-6915-dist-mac-flutter-test-disk-writes.md) | ✅ | ✅ | dist-mac-flutter-test-disk-writes |
| [BUG-6914](bugs/BUG-6914-popover-covers-trigger.md) | ✅ | ✅ | 菜单、音量条等弹层盖住触发它的按钮 |
| [BUG-6913](bugs/BUG-6913-emby-episode-art.md) | ✅ | ✅ | Emby 合集已有分集封面，播放时选集缺图 |
| [BUG-6912](bugs/BUG-6912-mac-lookup-main-thread-file-open.md) | ✅ | ✅ | Mac 查词偶发卡住：主线程每次查词都新建 / 删除标记文件 |
| [BUG-6911](bugs/BUG-6911-lyric-visualizer-ignores-font-settings.md) | ✅ | ✅ | 歌词动画八种样式不跟字体设置，落到系统默认字体 |
| [BUG-6910](bugs/BUG-6910-fushi-dialog-follows-system-brightness.md) | ✅ | ✅ | 系统浅色、应用深色时，确认框正文是深字压深底 |
| [BUG-6909](bugs/BUG-6909-onboarding-last-step-back-asks-skip.md) | ✅ | ✅ | 新手引导走到最后一步，按返回还问「确定跳过新手引导？」 |
| [BUG-6908](bugs/BUG-6908-onboarding-hero-blob-missing.md) | ✅ | ✅ | 新手引导头图的花形底板不见了，只剩小图标和两枚孤立的点缀 |
| [BUG-6907](bugs/BUG-6907-slow-ci-wall-clock-tests.md) | ✅ | ✅ | 两条测试靠机器够快才绿：慢 CI 上误红，挡住无关 PR |
| [BUG-6906](bugs/BUG-6906-eq-fader-thumb-overlap.md) | ✅ | ✅ | eq-fader-thumb-overlap |
| [BUG-6905](bugs/BUG-6905-crash-summary-wrong-build.md) | ✅ | ✅ | 开发构建的崩溃被记到安装版头上 |
| [BUG-6904](bugs/BUG-6904-rwkv-weights-cache-no-develop-writer.md) | ✅ | ✅ | RWKV 权重的 CI 缓存在 develop 上没有写入者，每次都去第三方现下载 |
| [BUG-6903](bugs/BUG-6903-analyze-double-quotes-hook-registry.md) | ✅ | 🚧 | develop 的 analyze 因守卫登记表双引号报 2 条 info，所有 PR 的 build 必红 |
| [BUG-6902](bugs/BUG-6902-codex-recompiles-what-claude-compiled.md) | ✅ | ✅ | codex-recompiles-what-claude-compiled |
| [BUG-6901](bugs/BUG-6901-posix-suites-pinned-to-mac.md) | ✅ | ✅ | 只跳过 Windows 的测试被钉在 Mac 上：Linux 机器闲着不接 |
| [BUG-6900](bugs/BUG-6900-unit-voided-by-unserved-mac-copy.md) | ✅ | ✅ | 替 GitHub 跑的分片：Mac 没空跑额外一份就整片作废 |
| [BUG-6899](bugs/BUG-6899-assist-refuses-own-machines.md) | ✅ | ✅ | 排队分片：PR 改了调度器时自己的机器闲着不接 |
| [BUG-6898](bugs/BUG-6898-native-stamp-rename-sharing-violation.md) | ✅ | ✅ | Windows 并发备原生库时戳记改名偶发共享冲突（错误 32） |
| [BUG-6897](bugs/BUG-6897-setup-worktree-wrong-checkout.md) | ✅ | ✅ | setup_worktree.ps1 从别的检出启动时初始化错目录还报就绪 |
| [BUG-6896](bugs/BUG-6896-music-android-fdsan.md) | 🚧 | 🚧 | Android 互联音乐切换整首时出现 fdsan 原生崩溃 |
| [BUG-6895](bugs/BUG-6895-music-row-pointer-dispose.md) | ✅ | ✅ | 曲目行被移除后抬手触发已销毁状态更新 |
| [BUG-6894](bugs/BUG-6894-music-host-open-failure.md) | ✅ | ✅ | 互联音乐切歌或预排取流失败抛出未处理异常 |
| [BUG-6893](bugs/BUG-6893-layout-nested-overlays.md) | ✅ | ✅ | 桌面自研排版滚动后点词报错，选区高亮未按嵌套裁剪及变换绘制 |
| [BUG-6889](bugs/BUG-6889-paused-bluray-menu-activation.md) | ✅ | ✅ | 蓝光主菜单暂停时确认后画面停在菜单 |
| [BUG-6887](bugs/BUG-6887-heavy-guest-tool-path.md) | ✅ | ✅ | 指定 Cargo 安装路径的作业仍可能改用云端工具链 |
| [BUG-6886](bugs/BUG-6886-heavy-windows-argv.md) | ✅ | ✅ | Windows 重活经 cmd 转发时把正则参数误当成管道 |
| [BUG-6885](bugs/BUG-6885-heavy-status-argument.md) | ✅ | ✅ | 调度入口把子命令的 --status 当成状态查询 |
| [BUG-6884](bugs/BUG-6884-sched-cloud-outage-reason.md) | ✅ | ✅ | 云端掉线后新的触发错误未显示在调度状态 |
| [BUG-6883](bugs/BUG-6883-dist-capability-assertion.md) | ✅ | ✅ | 测试断言中的程序名让调度器误判节点要求 |
| [BUG-6882](bugs/BUG-6882-sched-cloud-legacy-wake.md) | ✅ | ✅ | 旧调度器未写时间的唤醒会抢新任务的云机 |
| [BUG-6881](bugs/BUG-6881-sched-guest-capacity.md) | ✅ | ✅ | 外部仓库调度漏掉热缓存和本机并发上限，还会为空闲队列叫云机 |
| [BUG-6880](bugs/BUG-6880-sched-cloud-unit-capacity.md) | ✅ | ✅ | 云端补位只看提供商许可，忽略具体机器能接的单元 |
| [BUG-6879](bugs/BUG-6879-cloud-step-before-start.md) | ✅ | ✅ | 云端步骤读取或启动失败后，机器一直忙碌且无法回收 |
| [BUG-6878](bugs/BUG-6878-cloud-wake-after-publish-failed.md) | ✅ | ✅ | 信箱无法写入时仍唤醒云端机器 |
| [BUG-6877](bugs/BUG-6877-windows-hang-dump-self-deadlock.md) | ✅ | ✅ | Windows 卡顿监视写 dump 时把整个进程冻死 |
| [BUG-6876](bugs/BUG-6876-cappella-joint-speaker-single-avatar.md) | ✅ | ✅ | 两个人一起说的台词在群唱气泡里只有一个首字头像 |
| [BUG-6875](bugs/BUG-6875-heavy-foreign-repo-exit-255.md) | ✅ | ✅ | 在别的仓库目录里跑 heavy.dart 以 255 崩溃（FormatException: Missing extension byte） |
| [BUG-6874](bugs/BUG-6874-codex-late-by-claudes-clock.md) | ✅ | ✅ | codex-late-by-claudes-clock |
| [BUG-6873](bugs/BUG-6873-real-libmpv-tests-skipped-everywhere.md) | ✅ | ✅ | 依赖真 libmpv 的实机测试在所有机器上一直跳过 |
| [BUG-6872](bugs/BUG-6872-gnu-touch-in-worker-tests-red-on-mac.md) | ✅ | ✅ | 调度脚本的测试用了 Mac 不认的 touch 写法，派到 Mac 上必红 |
| [BUG-6871](bugs/BUG-6871-worker-javac-stand-in-counted-as-jdk.md) | ✅ | ✅ | Mac 没装 JDK 却被当成能编译 Java，合并门在它上面必红 |
| [BUG-6870](bugs/BUG-6870-codex-umask-077-modes.md) | ✅ | ✅ | codex-umask-077-modes |
| [BUG-6869](bugs/BUG-6869-sched-local-one-batch-per-worktree.md) | ✅ | ✅ | 同一份代码在本机一次只能跑一批测试，合并门收尾时本机的槽空着排队 |
| [BUG-6868](bugs/BUG-6868-gate-machine-own-red-needs-whole-rerun.md) | ✅ | ✅ | gate-machine-own-red-needs-whole-rerun |
| [BUG-6867](bugs/BUG-6867-cappella-old-bubbles-flash-back.md) | ✅ | ✅ | 歌词动画「群唱」一句唱完到下一句之间，顶上已滚走的旧消息闪回一下 |
| [BUG-6866](bugs/BUG-6866-epub-image-index-cache-replace-denied-by-lockless-handles.md) | ✅ | ✅ | Windows 上插图表缓存的替换会被不经锁打开缓存文件的探测 / 扫描挡住 |
| [BUG-6865](bugs/BUG-6865-sched-slow-machines-hoard-tests.md) | ✅ | ✅ | sched-slow-machines-hoard-tests |
| [BUG-6864](bugs/BUG-6864-node-kept-getting-suites-it-gets-wrong.md) | ✅ | ✅ | node-kept-getting-suites-it-gets-wrong |
| [BUG-6863](bugs/BUG-6863-windows-pinned-suites-any-node.md) | ✅ | ✅ | 与平台无关的测试被钉在 Windows，合并门收尾只能在本机一批批跑 |
| [BUG-6862](bugs/BUG-6862-sched-outage-probe-stops-six-hours.md) | ✅ | ✅ | Claude 云端恢复后最长 6 小时没人探，期间一直花 Codex 额度 |
| [BUG-6861](bugs/BUG-6861-gate-red-of-node-not-code.md) | ✅ | ✅ | 合并门把节点的毛病判成新红：ssh 会话用不了 DPAPI、测试进程没起来 |
| [BUG-6860](bugs/BUG-6860-scrape-verified-binding-lost-when-season-unfetched.md) | ✅ | ✅ | 核对过的绑定所在的季这一轮没取到时，文件被解绑、整季被删 |
| [BUG-6859](bugs/BUG-6859-server-admin-config-odds.md) | ✅ | ✅ | fushi_server：管理端、配置与凭据的零散问题 |
| [BUG-6858](bugs/BUG-6858-server-backup-restore-gaps.md) | ✅ | ✅ | 服务端整机备份在几种常见部署下漏内容或还原不了 |
| [BUG-6857](bugs/BUG-6857-server-background-task-failures.md) | ✅ | ✅ | 服务端日志、补字幕、局域网广播出错会拖垮或卡死服务 |
| [BUG-6856](bugs/BUG-6856-kavita-foreign-progress-treated-as-own.md) | ✅ | ✅ | 别的设备在 Kavita 上的进度被认成本机写的，不问就盖掉 |
| [BUG-6855](bugs/BUG-6855-admin-cookie-same-host-csrf.md) | ✅ | ✅ | 管理端写请求只靠 SameSite=Strict，挡不住同主机其他端口和同域子域的页面 |
| [BUG-6854](bugs/BUG-6854-kavita-landing-page-marks-finished-chapter-unread.md) | ✅ | ✅ | 联网打开 Kavita 上读完的漫画，不翻页就关，已读被清成未读 |
| [BUG-6853](bugs/BUG-6853-upload-same-target-concurrency.md) | ✅ | ✅ | 两路同时上传同一个文件时，已经传完的文件会被删掉 |
| [BUG-6852](bugs/BUG-6852-scrape-map-outage-overwrites-sequel-titles.md) | ✅ | ✅ | 映射表坏一轮时，第 2 季的集名被首季的盖掉 |
| [BUG-6851](bugs/BUG-6851-webui-settings-save-mismatch.md) | ✅ | ✅ | WebUI 设置页保存后，实际生效的值和页面显示的不一致 |
| [BUG-6850](bugs/BUG-6850-server-import-and-path-arguments.md) | ✅ | ✅ | 导入和路径类命令处理不好相对路径、逗号和坏文件 |
| [BUG-6849](bugs/BUG-6849-kavita-last-agreed-page-stale-or-missing.md) | ✅ | ✅ | Kavita 同步会话拿到的「上次一致的页」不对，该推的不推 |
| [BUG-6848](bugs/BUG-6848-server-docker-bundle-update-stays-old.md) | ✅ | 🚧 | 发布包方式的 Docker 部署照文档更新后仍是旧版 |
| [BUG-6847](bugs/BUG-6847-video-specs-offline-file-marked-specless.md) | ✅ | ✅ | 网盘 / 移动硬盘离线时，全库被记成「没有规格」，恢复后要重启才好 |
| [BUG-6846](bugs/BUG-6846-server-mining-while-review-opening.md) | ✅ | ✅ | 复习库还在打开时收到的制卡落进别的库 |
| [BUG-6845](bugs/BUG-6845-video-spec-filter-works-while-hidden.md) | ✅ | ✅ | 开着 4K / HDR 筛选离开视频页，全库探测与整页重筛不停 |
| [BUG-6844](bugs/BUG-6844-server-ankiconnect-profile-keys-only-open-local.md) | ✅ | ✅ | AnkiConnect 只配 profile_keys 时本机不带 key 仍放行 |
| [BUG-6843](bugs/BUG-6843-kavita-lost-push-response-false-conflict.md) | ✅ | ✅ | Kavita 推送已被服务器收下但答复丢了，下次打开误弹冲突 |
| [BUG-6842](bugs/BUG-6842-server-cli-json-and-exit-codes.md) | ✅ | ✅ | 服务端命令行的 JSON 输出、退出码和报错不一致 |
| [BUG-6841](bugs/BUG-6841-kavita-section-mismatch-pushes-wrong-chapter.md) | ✅ | ✅ | Kavita 书两侧章数对不上时仍会推错位的章号，缓存还清不掉 |
| [BUG-6840](bugs/BUG-6840-server-cli-extra-or-empty-args.md) | ✅ | ✅ | 服务端命令行多给或给空的参数被忽略：删多了、漏删了还报成功 |
| [BUG-6839](bugs/BUG-6839-kavita-mark-read-page-count-false-conflict.md) | ✅ | ✅ | Kavita 读完一章后重读，被当成别的设备推进、弹假冲突 |
| [BUG-6838](bugs/BUG-6838-server-cli-silent-output-overwrite.md) | ✅ | ✅ | 服务端 transcribe 和 video clip 不提示就覆盖、甚至删掉已有文件 |
| [BUG-6837](bugs/BUG-6837-persisted-remote-list-test-runasync-deadlock.md) | ✅ | ✅ | home_video_persisted_remote_list_test 等落盘时与 fake zone 互等，写盘稍慢就挂满 10 分钟 |
| [BUG-6836](bugs/BUG-6836-video-spec-filter-stale-service.md) | ✅ | ✅ | 开着 4K / HDR 筛选时换库，仍订阅旧的规格服务 |
| [BUG-6835](bugs/BUG-6835-video-spec-filter-drops-unprobed.md) | ✅ | ✅ | 4K / HDR 筛选不再重试没得出结论的文件，大库只探到一部分 |
| [BUG-6834](bugs/BUG-6834-kavita-undecided-conflict-overwrites-server.md) | ✅ | ✅ | Kavita 冲突弹窗没选就关掉，关书仍把服务器进度盖掉 |
| [BUG-6833](bugs/BUG-6833-golden-renders-host-temp-path.md) | ✅ | ✅ | 界面截图测试把宿主机临时目录画进基准图，TEMP 路径长短不同的机器必红 |
| [BUG-6832](bugs/BUG-6832-srs-trust-card-hides-held-history.md) | ✅ | ✅ | 待确认设备卡片没说旧历史与媒体也被扣着，看起来像同步失败 |
| [BUG-6831](bugs/BUG-6831-tts-cache-audio-extension-avplayer.md) | ✅ | ✅ | iOS 与 macOS 上语音试听和按文件播放的合成音频全部打不开 |
| [BUG-6830](bugs/BUG-6830-reader-blank-tap-ignored-when-bar-docked.md) | ✅ | ✅ | 阅读器控制栏占位时点正文空白不收栏，只有底部能点 |
| [BUG-6829](bugs/BUG-6829-library-auto-organize-dropped-while-running.md) | ✅ | ✅ | 自动 AI 整理正在跑时又入库的书，要等下次触发才整理 |
| [BUG-6828](bugs/BUG-6828-audiobookshelf-pause-sync-dropped-while-flushing.md) | ✅ | ✅ | Audiobookshelf 定时同步在途时暂停，暂停位置没有立即同步 |
| [BUG-6827](bugs/BUG-6827-video-auto-scrape-snapshot-dropped-while-sweeping.md) | ✅ | ✅ | 自动刮封面正在跑时入库的本地视频被漏掉 |
| [BUG-6826](bugs/BUG-6826-subscription-check-now-dropped-while-checking.md) | ✅ | ✅ | 订阅检查正在跑时新建 / 手动检查的订阅被漏查 |
| [BUG-6825](bugs/BUG-6825-popup-dict-header-crumb-jitter.md) | ✅ | ✅ | 查词标题行随位置条文字在一行与两行之间来回抽搐 |
| [BUG-6824](bugs/BUG-6824-download-pipeline-wake-dropped-while-draining.md) | ✅ | ✅ | 下载管线运行期间的唤醒被丢掉，任务要等下一次轮询才开始 |
| [BUG-6823](bugs/BUG-6823-youtube-search-streamed-date.md) | ✅ | ✅ | YouTube 搜索结果里有直播回放时整次搜索失败 |
| [BUG-6822](bugs/BUG-6822-filename-trailing-title-number-as-season.md) | ✅ | ✅ | 文件名里作品名末尾的数字被当成季号 |
| [BUG-6821](bugs/BUG-6821-dsl-multiple-headwords-lost.md) | ✅ | ✅ | DSL 词典一张卡片有多个词头时，只有最后一个能查到 |
| [BUG-6820](bugs/BUG-6820-remote-local-episode-season-mismatch.md) | ✅ | ✅ | 季号只写在目录上时，本机与远端的同一集出两张卡 |
| [BUG-6819](bugs/BUG-6819-anki-deck-id-list-index.md) | ✅ | ✅ | AnkiConnect / AnkiMobile 刷新后选中的牌组变成另一个 |
| [BUG-6818](bugs/BUG-6818-library-presence-directory-season.md) | ✅ | ✅ | 本地季目录里的集让新一季的发布被误判为已有 |
| [BUG-6817](bugs/BUG-6817-webdav-propfind-parsing.md) | ✅ | ✅ | WebDAV 把 rclone 的子目录当成文件，名字带 & 的目录请求到错误地址 |
| [BUG-6816](bugs/BUG-6816-tts-voice-picker-unlazy-unfilterable.md) | ✅ | ✅ | 选声音的列表划动卡、没法筛选 |
| [BUG-6815](bugs/BUG-6815-lyrics-illustration-popup-blocked-by-blur.md) | ✅ | ✅ | 开着「图片模糊」时，歌词模式播放走过插图从不弹出 |
| [BUG-6814](bugs/BUG-6814-glass-menu-overflow-ui-scale.md) | ✅ | ✅ | 界面缩放下 Apple 右键菜单伸出窗口 |
| [BUG-6813](bugs/BUG-6813-sftp-host-key-not-verified.md) | ✅ | ✅ | SFTP 不校验服务器主机密钥 |
| [BUG-6812](bugs/BUG-6812-settings-jumpbar-flash-on-switch.md) | ✅ | ✅ | 设置页切换详情时跳转条弹出又收起 |
| [BUG-6811](bugs/BUG-6811-sftp-ftp-partial-upload-counted-as-uploaded.md) | ✅ | ✅ | SFTP / FTP 传书中途断线，残缺文件一直被当成已上传 |
| [BUG-6810](bugs/BUG-6810-scrape-sequel-duplicate-episodes.md) | ✅ | ✅ | 续作条目经 TMDB 补充后同一集出现两遍 |
| [BUG-6809](bugs/BUG-6809-remote-mine-audio-trust-boundary.md) | ✅ | ✅ | 已配对设备能借制卡请求读主机文件、让主机请求内网地址 |
| [BUG-6808](bugs/BUG-6808-scrape-directory-season-unbound.md) | ✅ | ✅ | 季号只写在目录名上时，刮出来的分集绑不到文件 |
| [BUG-6807](bugs/BUG-6807-repair-after-revoke-without-device-key.md) | ✅ | ✅ | 主机移除一台没有设备钥匙的已配对设备后，它再也配不回来 |
| [BUG-6806](bugs/BUG-6806-update-video-scenes-recorded-offscreen.md) | ✅ | ✅ | 更新视频场景被当成离屏跑 |
| [BUG-6805](bugs/BUG-6805-uploaded-video-dir-collision.md) | ✅ | ✅ | 上传到主机的两部日文视频共用一个目录，删一部把另一部也删了 |
| [BUG-6804](bugs/BUG-6804-visualizer-monet-crops-book-cover.md) | ✅ | ✅ | 歌词动画「莫奈」把竖版书封裁成正方形 |
| [BUG-6803](bugs/BUG-6803-collection-readd-undone-by-own-tombstone.md) | ✅ | ✅ | 互联：移出合集同步后再加回，下一轮又被移出 |
| [BUG-6802](bugs/BUG-6802-audiobook-visualizer-style-stale-when-paused.md) | ✅ | ✅ | 有声书歌词动画暂停时换样式，画面不刷新 |
| [BUG-6801](bugs/BUG-6801-backup-retention-calendar-buckets.md) | ✅ | ✅ | 每天自动备份时「每周 / 每月」保留档不生效，最老只有 7 天前 |
| [BUG-6800](bugs/BUG-6800-music-visualizer-font-scale-clamped.md) | ✅ | ✅ | 歌词动画「群唱」字号拖到约 144% 就不再变大 |
| [BUG-6799](bugs/BUG-6799-download-delete-keeps-foreign-file.md) | ✅ | ✅ | 删除撞名失败的下载任务会删掉库里原有的视频 |
| [BUG-6798](bugs/BUG-6798-dict-frame-webkit-zoom-runaway-width.md) | ✅ | 🚧 | Mac / iPhone 上放大正文后，带脚本的词典页排得过宽、竖排开头几列看不见 |
| [BUG-6797](bugs/BUG-6797-dict-sandbox-tap-rect-ignores-zoom.md) | ✅ | ✅ | 放大正文后点词，查词弹窗不贴着被点的字 |
| [BUG-6796](bugs/BUG-6796-dict-browse-horizontal-page-in-vertical-dictionary.md) | ✅ | ✅ | 竖排词典里的横排附录 / 索引页挤成右边一窄条，也不好滚 |
| [BUG-6795](bugs/BUG-6795-lookup-popup-covers-vertical-dictionary-column.md) | ✅ | ✅ | 从竖排词典正文里点词，弹窗压住正在读的那一列 |
| [BUG-6794](bugs/BUG-6794-browse-article-width-ignores-font-scale.md) | ✅ | ✅ | 翻阅正文字号不是百分之百时整页被撑宽、右边切掉 |
| [BUG-6793](bugs/BUG-6793-dict-browse-switch-slow.md) | ✅ | ✅ | 翻阅切换词条要等 0.5～1.4 秒 |
| [BUG-6792](bugs/BUG-6792-dict-media-percent-encoded-path.md) | ✅ | ✅ | dict-media-percent-encoded-path |
| [BUG-6791](bugs/BUG-6791-audiobook-relisten-drops-speed.md) | ✅ | ✅ | 有声书往回跳后倍速突然变成 1×，暂停续播也不恢复 |
| [BUG-6790](bugs/BUG-6790-dict-browse-internal-id-headwords.md) | ✅ | ✅ | dict-browse-internal-id-headwords |
| [BUG-6789](bugs/BUG-6789-dict-browse-appendix-flattened.md) | ✅ | ✅ | dict-browse-appendix-flattened |
| [BUG-6788](bugs/BUG-6788-dict-browse-article-switch-flicker.md) | ✅ | ✅ | 词典翻阅切换词条会闪：先露出一根底色柱子、字体突然切换、中间空白约半秒 |
| [BUG-6787](bugs/BUG-6787-dict-index-backfill-dropped-during-import.md) | ✅ | ✅ | 启动补建翻阅索引时碰上导入词典，剩下的词典整轮放弃，「正在建立索引…」一直不消失 |
| [BUG-6786](bugs/BUG-6786-android-mihon-injekt-context.md) | ✅ | ✅ | Android：带设置项的 Mihon 漫画源全部 InjektionException（宿主没注册 Context） |
| [BUG-6785](bugs/BUG-6785-subagent-foreground-polling.md) | ✅ | ✅ | 子代理前台轮询自己的日志：代理定义教分片等，停轮钩子也在等，两套规则打架 |
| [BUG-6784](bugs/BUG-6784-sched-small-dev-jobs-wait-behind-gate.md) | ✅ | ✅ | 写代码时的小测试排在合并门后面，几分钟的活要等很久 |
| [BUG-6783](bugs/BUG-6783-visualizer-blank-tap-looks-up-hidden-lyrics.md) | ✅ | ✅ | 全屏歌词动画里查词弹窗开着时点空白，会查到停在屏外的歌词页上的字 |
| [BUG-6504](bugs/BUG-6504-rtl-subtitle-shaping.md) | ✅ | ✅ | 波斯语 / 阿拉伯语等连写文字幕与查词表面逐字拆分导致断字与反排 |
| [BUG-6503](bugs/BUG-6503-linux-vertical-glyphs-missing.md) | ✅ | ✅ | Linux 竖排的标点、长音符、破折号画成横排形 |
| [BUG-6502](bugs/BUG-6502-sched-speed-from-guessed-weights.md) | ✅ | ✅ | 小包测试把一台机器的速度量成 25 倍，整套门排队时云端机器一台也不叫 |
| [BUG-6501](bugs/BUG-6501-fushi-dialog-apple-gray.md) | ✅ | ✅ | Fushi 外观的确认框与弹层用了 Apple 系统灰，不跟主题色 |
| [BUG-6500](bugs/BUG-6500-sched-waits-for-cloud-machine-never-asked.md) | ✅ | ✅ | 两家云端都配置时，本机一直等一台没叫过的 Codex 机器 |
| [BUG-6499](bugs/BUG-6499-local-machine-takes-offloadable-work.md) | ✅ | ✅ | 能外派的测试压在本机：改了调度器的分支整轮上不了云，`--here` 不用理由就能钉住 |
| [BUG-6498](bugs/BUG-6498-local-gate-skips-jsdom-tests.md) | ✅ | ✅ | 本机合并门的 browser-extension 项不跑 test/js（jsdom），绿了也可能盖过托管的红 |
| [BUG-6497](bugs/BUG-6497-wight-win-links-and-python3.md) | ✅ | ✅ | wight-win 上打不开目录链接、没有 python3，两类测试只在这台机器上红 |
| [BUG-6496](bugs/BUG-6496-cloud-slot-held-by-cancelled-prepare.md) | ✅ | ✅ | 作业取消后云端名额几十分钟不放，一直显示 stopping |
| [BUG-6494](bugs/BUG-6494-studio-bilingual-line-breaks-flattened.md) | ✅ | ✅ | 字幕工作台认不出每句两行的双语字幕、拆日语会把中文一起留下 |
| [BUG-6493](bugs/BUG-6493-heavy-commands-bypass-scheduler.md) | ✅ | ✅ | 重活要靠人记得加前缀才进调度器，原生编译全部绕过 |
| [BUG-6492](bugs/BUG-6492-native-host-libs-not-in-machine-store.md) | ✅ | ✅ | 主机原生库不进本机仓，同一份源码反复重编 |
| [BUG-6491](bugs/BUG-6491-cloud-machine-leaves-with-work-coming.md) | ✅ | ✅ | 有活要派时云端机器照样因闲置退出 |
| [BUG-6490](bugs/BUG-6490-chat-lookup-mines-subtitle-sentence.md) | ✅ | ✅ | 聊天回放里查词制卡，句子写成了当时的字幕 |
| [BUG-6489](bugs/BUG-6489-srs-donation-exclusion-keeps-old-content.md) | ✅ | ✅ | 捐赠排除名单改了，服务器上的旧词与查词数据仍含被排除的牌组 / 卡 |
| [BUG-6488](bugs/BUG-6488-ai-theme-auto-sends-locked-music.md) | ✅ | ✅ | 上锁 / 临时授权的歌自动发给 AI 生成歌词动画主题，并在本机留缓存与学习统计 |
| [BUG-6487](bugs/BUG-6487-music-sequential-icon-same-as-repeat.md) | ✅ | ✅ | 音乐「顺序播放」与「列表循环」是同一个图标，插件页「随机播放」也画成循环 |
| [BUG-6486](bugs/BUG-6486-lazy-list-jump-to-estimated-end.md) | ✅ | ✅ | lazy-list-jump-to-estimated-end |
| [BUG-6485](bugs/BUG-6485-box-select-loses-on-scroll.md) | ✅ | ✅ | box-select-loses-on-scroll |
| [BUG-6484](bugs/BUG-6484-android-hybrid-composition-resize-deadlock.md) | ✅ | ✅ | Android 阅读页改窗口尺寸时引擎主线程与 raster 线程互相等待（ANR） |
| [BUG-6483](bugs/BUG-6483-dash-xmlcleanupparser-abort.md) | 🚧 | ✅ | 两路 DASH 同时打开时进程中止（FFmpeg 每次解析清单都拆掉 libxml2 全局锁） |
| [BUG-6482](bugs/BUG-6482-youtube-mined-still-uses-360p-stream.md) | ✅ | ✅ | YouTube 制卡的静态截图固定取 360p |
| [BUG-6481](bugs/BUG-6481-local-audio-restore-not-atomic.md) | ✅ | ✅ | 发音库恢复留下半截文件且以后永远跳过；读库失败显示成没有来源 |
| [BUG-6480](bugs/BUG-6480-video-caret-secondary-first.md) | ✅ | ✅ | 播放中进选词光标先落在副字幕 |
| [BUG-6479](bugs/BUG-6479-ext-youtube-live-chat-lookup.md) | ✅ | ✅ | 浏览器扩展：YouTube 直播聊天 / 聊天回放里查不了词；弹出式聊天被当成视频页 |
| [BUG-6478](bugs/BUG-6478-voice-exec-param-needs-user.md) | ✅ | ✅ | AI 助手能悄悄换掉朗读引擎合成时启动的程序 |
| [BUG-6477](bugs/BUG-6477-ftp-truncated-dictionary-package-not-detected.md) | ✅ | ✅ | FTP 上旧版本留下的残缺词典包认不出来，一直不重传 |
| [BUG-6476](bugs/BUG-6476-webdav-move-non-ascii-destination.md) | ✅ | ✅ | WebDAV 地址含中日文目录时，旧文件夹改名迁移每次都失败 |
| [BUG-6475](bugs/BUG-6475-stats-file-deleted-after-reupload.md) | ✅ | ✅ | 导出阅读进度时，按文件名寻址的云端会把刚传的统计文件删掉 |
| [BUG-6474](bugs/BUG-6474-update-relay-metadata-trusted.md) | ✅ | ✅ | 第三方镜像给的更新信息能让 App 自动安装、并提供提权哈希 |
| [BUG-6473](bugs/BUG-6473-srs-mistyped-register-values-break-whole-batch.md) | ✅ | ✅ | 别的设备同步来一条类型不对的笔记类型 / 卡片标志，复习库读不出来或再也写不进去 |
| [BUG-6472](bugs/BUG-6472-dsl-ansi-code-page-silent-garbage.md) | ✅ | ✅ | 老 Lingvo 的 ANSI 编码 .dsl 词典导入成功，但全是乱码、查不到词 |
| [BUG-6471](bugs/BUG-6471-disc-managed-subtitle-name-collision.md) | ✅ | ✅ | 两张日文原盘的托管字幕撞名，第二张补不上字幕 |
| [BUG-6470](bugs/BUG-6470-analyzer-plugin-double-resolve-memory.md) | ✅ | ✅ | fushi_lints 插件让 flutter analyze 的内存与时间翻倍 |
| [BUG-6469](bugs/BUG-6469-ios-glass-menu-gray-over-webview.md) | ✅ | ✅ | iOS 阅读器上打开的玻璃菜单变成灰块，或原样透出正文 |
| [BUG-6468](bugs/BUG-6468-pipeline-tests-spawn-real-ffmpeg.md) | ✅ | ✅ | 下载管线测试在忙机器上超时 |
| [BUG-6467](bugs/BUG-6467-remote-progress-old-session-overwrites-new.md) | ✅ | ✅ | 重开同一本后，旧会话迟到的推送把远端进度退回旧位置 |
| [BUG-6466](bugs/BUG-6466-early-import-request-hangs-after-stop.md) | ✅ | ✅ | 边下边播请求撞上管线停止时永远不返回 |
| [BUG-6465](bugs/BUG-6465-library-curate-auto-dropped-while-busy.md) | ✅ | ✅ | 库管家自动整理撞上正在跑的一趟时被丢掉 |
| [BUG-6464](bugs/BUG-6464-download-drain-starves-late-jobs.md) | ✅ | ✅ | 同时下载的任务多时，排在后面的任务一直轮不到 |
| [BUG-6463](bugs/BUG-6463-collection-section-ignores-scraped-season.md) | ✅ | ✅ | 合集分栏照没核对过的目录季号，与刮削绑定不是同一季 |
| [BUG-6462](bugs/BUG-6462-episode-binding-dialog-preselects-first-episode.md) | ✅ | ✅ | 手动指定季集对话框替没绑上的文件选了第一集，直接保存会钉错 |
| [BUG-6461](bugs/BUG-6461-feedback-push-and-reply-check-dropped-while-running.md) | ✅ | ✅ | 反馈推送登记与回复检查正在跑时，新的变化被漏掉 |
| [BUG-6460](bugs/BUG-6460-kavita-close-flush-merges-into-stale-push.md) | ✅ | ✅ | Kavita 推送在途时关书，最后翻到的页没推上去 |
| [BUG-6459](bugs/BUG-6459-leaderboard-avatar-dimensions.md) | ✅ | ✅ | 排行榜头像能传几十 KB 却声明上万像素见方的图 |
| [BUG-6458](bugs/BUG-6458-deck-settings-type-tolerance.md) | ✅ | ✅ | 牌组设置里一个类型不对的值让整个复习库打不开 |
| [BUG-6457](bugs/BUG-6457-ai-exec-target-needs-confirm.md) | ✅ | ✅ | AI 助手能不经确认换掉 App 之后要启动的程序 |
| [BUG-6456](bugs/BUG-6456-update-manifest-unsigned.md) | ✅ | ✅ | 更新清单可以来自第三方镜像，没有签名 |
| [BUG-6455](bugs/BUG-6455-manifest-digest-dropped.md) | ✅ | ✅ | 更新清单里的 sha256 和 size 被客户端丢掉 |
| [BUG-6454](bugs/BUG-6454-yomitan-json-escapes-not-decoded.md) | ✅ | ✅ | 用 \uXXXX 转义的 Yomitan 词典导入成功，却一个词都查不到 |
| [BUG-6453](bugs/BUG-6453-mdx-legacy-encoding-silent-garbage.md) | ✅ | ✅ | GBK / Big5 编码的 MDX 词典导入报成功，但查不到词、释义乱码 |
| [BUG-6452](bugs/BUG-6452-sched-connect-at-null-hides-why.md) | 🚧 | ✅ | 调度器测试偶发连不上本机回环的守护进程，`schedConnectAt` 只返回 null、不说原因 |
| [BUG-6451](bugs/BUG-6451-sched-cloud-machines-asked-by-fixed-steps.md) | ✅ | ✅ | 叫云端机器按固定档位，第几台要多少活写死，与它值不值得来无关 |
| [BUG-6450](bugs/BUG-6450-sched-cold-prepare-estimate-fixed.md) | ✅ | ✅ | 冷机器的准备时间固定按 20 秒估，实际要几分钟 |
| [BUG-6449](bugs/BUG-6449-dropbox-conflict-and-unicode-paths.md) | ✅ | ✅ | Dropbox 同步第二轮起报 Not found，中日文书名的书全部失败 |
| [BUG-6448](bugs/BUG-6448-cloud-native-libs-shared-only-when-idle.md) | ✅ | ✅ | 云端机器编好的原生库要等它闲下来才交给别的机器 |
| [BUG-6447](bugs/BUG-6447-sched-batch-floor-ignores-node-overhead.md) | ✅ | ✅ | 批次下限不看节点的固定开销，云端片尾一批只有几个文件 |
| [BUG-6446](bugs/BUG-6446-sched-lost-batch-counted-unrun.md) | ✅ | ✅ | 被节点退回、后来跑绿的批次仍被合并门当成没跑，整批白重跑 |
| [BUG-6445](bugs/BUG-6445-cloud-analyze-whole-oom.md) | ✅ | ✅ | 合并门的整仓代码分析派到云端会因内存不够被杀 |
| [BUG-6444](bugs/BUG-6444-cloud-whole-analyze-oom-not-learned.md) | ✅ | ✅ | cloud-whole-analyze-oom-not-learned |
| [BUG-6443](bugs/BUG-6443-cloud-machine-not-seen-yet-quarantined.md) | ✅ | ✅ | cloud-machine-not-seen-yet-quarantined |
| [BUG-6442](bugs/BUG-6442-cloud-wake-test-five-second-budget.md) | ✅ | ✅ | cloud-wake-test-five-second-budget |
| [BUG-6441](bugs/BUG-6441-sched-mem-limit-outlives-other-schedulers-work.md) | ✅ | ✅ | 调度器：内存拒收后缩小的批，占内存的若不是本调度器的任务就永远不恢复，作业被切成 1～2 个文件一批 |
| [BUG-6440](bugs/BUG-6440-managed-sweep-deletes-user-files.md) | ✅ | ✅ | 对账扫描把用户自己的有声书、恢复前的有声书、登记成来源的书库目录当孤儿删掉 |
| [BUG-6439](bugs/BUG-6439-cloud-snapshot-full-push.md) | ✅ | ✅ | 推给云端的快照每次都整份重传，8 台同时推就断线 |
| [BUG-6438](bugs/BUG-6438-cloud-gate-review-leftovers.md) | 🚧 | 🚧 | 合并门用上云端机器后的五处收尾：golden 误红、双平台漏跑、信箱来回覆盖 |
| [BUG-6437](bugs/BUG-6437-m4b-export-subtitle-chapter-drift.md) | ✅ | ✅ | m4b-export-subtitle-chapter-drift |
| [BUG-6436](bugs/BUG-6436-manga-audio-package-avatars.md) | ✅ | ✅ | 有声漫画包带了角色头像的记录却不带图片 |
| [BUG-6435](bugs/BUG-6435-video-collection-detail-open-build-regression.md) | 🚧 | 🚧 | 打开视频合集详情页时 UI 线程总耗时比上一批合入前多约 26% |
| [BUG-6434](bugs/BUG-6434-popup-toc-outline-misses-levels-and-labels.md) | ✅ | ✅ | 词典目录缺层级、标签不是释义 |
| [BUG-6433](bugs/BUG-6433-popup-stale-width-after-window-resize.md) | ✅ | ✅ | 改窗口宽度后词典内容停在旧宽度 |
| [BUG-6432](bugs/BUG-6432-dict-search-field-too-narrow-on-phone-width.md) | ✅ | ✅ | 窄屏查词页搜索框太窄，看不到自己输入了什么 |
| [BUG-6431](bugs/BUG-6431-dict-browse-building-notice-lists-unsupported-dicts.md) | ✅ | ✅ | 翻阅页「正在建立索引」列出几十本词典名、占满屏幕且永远不结束 |
| [BUG-6430](bugs/BUG-6430-leaderboard-stale-deploy-d1-reads.md) | ✅ | ✅ | 排行榜 Worker 从旧分支部署，退掉线上优化，D1 日读额度告警 |
| [BUG-6429](bugs/BUG-6429-catalog-broadcast-inside-tx-blocks-dict-writes.md) | ✅ | ✅ | 开着服务器查词时，导入词典停在 0%，词典排序 / 开关也一直不返回 |
| [BUG-6428](bugs/BUG-6428-source-condition-watch-cancel-in-flight-probe.md) | ✅ | ✅ | 书架状况表取消订阅后，做到一半的重算还会把剩下的书探完 |
| [BUG-6427](bugs/BUG-6427-sched-config-reload-waits-for-idle.md) | ✅ | ✅ | 调度器忙时改 workers / cloud 配置迟迟不生效 |
| [BUG-6426](bugs/BUG-6426-disc-reclaimed-row-member-returns.md) | 🚧 | 🚧 | 原盘回收重复行后，成员记录又回到旧合集，留下 0 条目空壳 |
| [BUG-6425](bugs/BUG-6425-playlist-scan-imports-missing-files.md) | ✅ | ✅ | 扫描播放列表清单时，文件已不存在的集和 CD 音轨也照样入库 |
| [BUG-6424](bugs/BUG-6424-cloud-worker-no-gcc14.md) | ✅ | ✅ | 自动接活的云端机器没装 g++-14，派去的活全部准备失败 |
| [BUG-6423](bugs/BUG-6423-fushi-server-install-engine-cascade.md) | 🚧 | 🚧 | fushi_server 测试在托管 CI 偶发大片「installEngine 已经在这个 isolate 里调用过」连锁失败 |
| [BUG-6422](bugs/BUG-6422-disc-box-partial-episode-playlists.md) | ✅ | ✅ | disc-box-partial-episode-playlists |
| [BUG-6421](bugs/BUG-6421-collection-header-duplicate-apple-icons.md) | ✅ | ✅ | Apple 合集页头横幅与获取封面、清除封面与删除合集图标相同 |
| [BUG-6420](bugs/BUG-6420-shelf-meta-tags-overflow.md) | ✅ | ✅ | 书架合集卡标签多时副行溢出 5～9 像素 |
| [BUG-6419](bugs/BUG-6419-section-tab-order-unsubscribed.md) | ✅ | ✅ | Apple 库页读「页签顺序」却没订阅，改了顺序画面停在旧值 |
| [BUG-6418](bugs/BUG-6418-collection-hero-banner-blurry-decode.md) | ✅ | ✅ | 合集 / 作品详情页整宽横幅按 720 像素解码，宽屏发糊有锯齿 |
| [BUG-6417](bugs/BUG-6417-collection-apply-deletes-standalone-member-work.md) | ✅ | ✅ | 合集建档 / 刮削落库会删掉自成一部作品的成员已刮好的资料 |
| [BUG-6416](bugs/BUG-6416-srs-sync-ingest-per-slice-reopen.md) | ✅ | ✅ | 同步收段每 256 项重开整段、逐条进索引，收一次 4000 条笔记的导入要 37 秒以上 |
| [BUG-6415](bugs/BUG-6415-dict-browse-shared-scroll-controller.md) | ✅ | ✅ | 宽屏词典翻阅与查词左栏共用一个滚动控制器，滚动条反复报错 |
| [BUG-6414](bugs/BUG-6414-popup-toc-search-mdx-index-jank.md) | ✅ | ✅ | 查词目录 / 内容内搜索卡顿且「词性标签」目录来源失效，MDX 导入与建键表过慢 |
| [BUG-6413](bugs/BUG-6413-apple-glass-lens-black-in-edge-fade.md) | ✅ | ✅ | Apple 外观分类栏切换时选中玻璃变成黑块 |
| [BUG-6412](bugs/BUG-6412-closed-glass-menu-traps-tab.md) | ✅ | ✅ | 合着的锚点菜单把 Tab 键盘焦点困住，走不到主导航 |
| [BUG-6411](bugs/BUG-6411-lyrics-selection-clip-first-sentence-only.md) | ✅ | ✅ | lyrics-selection-clip-first-sentence-only |
| [BUG-6410](bugs/BUG-6410-popup-reading-anchor-eats-scroll.md) | ✅ | ✅ | 弹窗改宽后守阅读位置把手柄、目录跳转、惯性滚动拉回原处 |
| [BUG-6409](bugs/BUG-6409-local-screen-ocr-idle-close-during-decode.md) | ✅ | ✅ | 本机屏幕识别：连续识别时，截图还在解码，会话就可能被空闲计时器关掉、又重新加载模型 |
| [BUG-6408](bugs/BUG-6408-macos-added-trust-roots-ignored.md) | 🚧 | 🚧 | macOS 上用 SecurityContext 追加的信任根不生效，证书链仍被判不受信 |
| [BUG-6407](bugs/BUG-6407-windows-posix-rename-access-denied-under-contention.md) | ✅ | ✅ | Windows 并发读写同一个文件时，原子写的改名偶发「拒绝访问」 |
| [BUG-6406](bugs/BUG-6406-raw-animated-size-zero-duration-relayout.md) | ✅ | ✅ | 墨水屏或减弱动态效果下，直接用 AnimatedSize 的地方会报「mutated in its own performLayout」 |
| [BUG-6405](bugs/BUG-6405-sched-daemon-shared-probe-health-flake.md) | 🚧 | 🚧 | sched-daemon-shared-probe-health-flake |
| [BUG-6404](bugs/BUG-6404-data-root-copy-not-flushed-before-source-delete.md) | ✅ | ✅ | 跨盘搬数据目录：复制出的文件内容没有强制落盘就删源，紧接着断电可能丢数据 |
| [BUG-6403](bugs/BUG-6403-delete-local-file-compares-path-text.md) | 🚧 | 🚧 | 删除条目并勾选「同时删除本地文件」时只比路径文本，会误删经另一条路径入库、还在用的文件 |
| [BUG-6402](bugs/BUG-6402-dist-worker-unused-caches-chrome-clones.md) | ✅ | ✅ | dist-worker-unused-caches-chrome-clones |
| [BUG-6401](bugs/BUG-6401-host-collection-manifest-stale-on-external-write.md) | 🚧 | 🚧 | host-collection-manifest-stale-on-external-write |
| [BUG-6400](bugs/BUG-6400-audiobook-panel-full-rebuild-per-second.md) | ✅ | ✅ | audiobook-panel-full-rebuild-per-second |
| [BUG-6399](bugs/BUG-6399-player-profile-switch-stale-style.md) | ✅ | ✅ | 切换配置后，已打开的视频页仍显示旧字幕和弹幕样式 |
| [BUG-6398](bugs/BUG-6398-server-smoke-no-log-on-timeout.md) | ✅ | ✅ | server-smoke-no-log-on-timeout |
| [BUG-6397](bugs/BUG-6397-anidb-sequel-duplicate-season-one.md) | ✅ | ✅ | anidb-sequel-duplicate-season-one |
| [BUG-6396](bugs/BUG-6396-windows-engine-abort-while-commit-exhausted.md) | 🚧 | 🚧 | Windows 后台无操作时引擎 abort（系统提交内存几乎耗尽） |
| [BUG-6395](bugs/BUG-6395-lookup-crash-false-report-on-clean-exit.md) | ✅ | ✅ | 弹窗开着时正常退出，下次启动被误报成查词闪退 |
| [BUG-6394](bugs/BUG-6394-lyrics-selection-favorite-without-position.md) | ✅ | ✅ | lyrics-selection-favorite-without-position |
| [BUG-6393](bugs/BUG-6393-ext-page-sentence-non-p-block.md) | ✅ | ✅ | 浏览器扩展：词不在 `<p>` 里（YouTube 标题等）时制卡没有句子 |
| [BUG-6392](bugs/BUG-6392-popup-tail-render-repeated-style.md) | ✅ | ✅ | 查词弹窗补齐大词条时重复计算样式与排版 |
| [BUG-6391](bugs/BUG-6391-dict-browse-duplicate-section-keys.md) | ✅ | ✅ | 词典翻阅索引页同名分段共用一个 key，报 Duplicate keys |
| [BUG-6390](bugs/BUG-6390-cloudflare-verify-overwrites-login-session.md) | ✅ | ✅ | 过一次 Cloudflare 站点验证，已登录的漫画 / 小说源会掉登录 |
| [BUG-6389](bugs/BUG-6389-extension-card-busy-overflow.md) | ✅ | ✅ | 扩展目录多列时安装进度条把卡片撑溢出 18px |
| [BUG-6388](bugs/BUG-6388-sidecar-android-graphics-gaps.md) | ✅ | ✅ | 桌面端 Mihon 漫画源：解密 / 拼图页图打不开（AndroidCompat 缺 android.graphics 成员） |
| [BUG-6387](bugs/BUG-6387-linux-webview-http-error-not-reported.md) | ✅ | ✅ | Linux 内嵌网页不上报 HTTP 错误（4xx / 5xx） |
| [BUG-6386](bugs/BUG-6386-cloudflare-clearance-browser-user-agent.md) | ✅ | ✅ | Linux 上「站点验证」过了仍然被 Cloudflare 拦（WebView 冒充 Chrome 解题） |
| [BUG-6385](bugs/BUG-6385-linux-webview-hover-key-lookup-dead.md) | ✅ | ✅ | Linux：小说 / 漫画按住 Shift 悬停查词无效（只能点击查词，视频字幕正常） |
| [BUG-6384](bugs/BUG-6384-same-disc-via-two-paths-archive.md) | ✅ | ✅ | 同一张盘经两条路径入库时，归档其中一套会连带删掉另一套还在用的码流，事先不提示 |
| [BUG-6383](bugs/BUG-6383-cross-domain-clearance-not-sent.md) | 🚧 | 🚧 | 漫画源的接口在另一个域名上被 Cloudflare 拦时，验证通过了仍一直要求验证 |
| [BUG-6382](bugs/BUG-6382-srs-apkg-import-per-op-cost.md) | ✅ | ✅ | 导入 .apkg 按操作逐条写库、逐条触发，4000 条笔记要半分钟 |
| [BUG-6381](bugs/BUG-6381-locked-work-blanks-stats.md) | ✅ | ✅ | 有作品上锁时统计中心的合计、阅读速度与会话流变空 |
| [BUG-6380](bugs/BUG-6380-consistency-rerun-drops-pinned-evidence.md) | ✅ | ✅ | 改完专名表「只重跑写法统一」，会把付过费的 AI 校对整个作废重来 |
| [BUG-6379](bugs/BUG-6379-fast-gate-selection-misses-dir-const-guards.md) | ✅ | ✅ | 快门选测漏选：守卫只写目录常量、文件名另外拼时，改被读文件选不中它 |
| [BUG-6378](bugs/BUG-6378-srs-web-face-frozen-builtin-css.md) | 🚧 | 🚧 | 复习网页卡面沿用冻住的旧版内置样式，内置样式的修复到不了改过模板的用户 |
| [BUG-6377](bugs/BUG-6377-yt-visitor-identity-window-limited.md) | ✅ | ✅ | yt-visitor-identity-window-limited |
| [BUG-6376](bugs/BUG-6376-step-pipe-read-cancelled-on-thread-exit.md) | ✅ | ✅ | step-pipe-read-cancelled-on-thread-exit |
| [BUG-6375](bugs/BUG-6375-managed-file-release-time-truncated-1ms-early.md) | 🚧 | 🚧 | managed-file-release-time-truncated-1ms-early |
| [BUG-6374](bugs/BUG-6374-audiobook-update-never-resynced.md) | ✅ | ✅ | Changed audiobook (added chapters, new subtitles) never reaches the interconnect peer |
| [BUG-6373](bugs/BUG-6373-data-root-move-back-to-default-refused.md) | ✅ | ✅ | 数据根搬到自定义位置后再也迁不回默认位置 |
| [BUG-6372](bugs/BUG-6372-data-root-move-drags-platform-fixed.md) | ✅ | ✅ | 数据根搬走后浏览器扩展、扩展签名私钥、快捷方式图标等平台固定内容失效 |
| [BUG-6371](bugs/BUG-6371-data-root-move-no-durable-journal.md) | ✅ | ✅ | 数据根同盘搬移到一半被强杀或断电：下次启动按旧根开出空库，看起来像全新安装，数据分散在两处 |
| [BUG-6370](bugs/BUG-6370-video-lookup-user-takeover-resume.md) | ✅ | ✅ | 查词中途用户自己播放又暂停，收起查词仍被续播 |
| [BUG-6369](bugs/BUG-6369-settings-jump-bar-lazy-loop.md) | ✅ | ✅ | 设置页分组跳转条与懒加载列表互相推，停着也无休止重排 |
| [BUG-6368](bugs/BUG-6368-manga-audio-uncovered-ocr-blocks-unreported.md) | ✅ | ✅ | manga-audio-uncovered-ocr-blocks-unreported |
| [BUG-6367](bugs/BUG-6367-manga-audio-silent-render-passes-done.md) | ✅ | ✅ | manga-audio-silent-render-passes-done |
| [BUG-6366](bugs/BUG-6366-irodori-local-server-redirection-guard.md) | ✅ | ✅ | irodori-local-server-redirection-guard |
| [BUG-6365](bugs/BUG-6365-ai-reasoning-off-not-off.md) | ✅ | ✅ | ai-reasoning-off-not-off |
| [BUG-6364](bugs/BUG-6364-file-picker-failure-silent.md) | ✅ | ✅ | 文件 / 文件夹选择器出错时界面无提示（只进错误日志，安卓 SAF 连日志都没有） |
| [BUG-6363](bugs/BUG-6363-windows-folder-dialog-missing-start.md) | ✅ | ✅ | Windows 选文件夹对话框起始目录不存在时整个不弹（本地 Irodori 安装位置选不了） |
| [BUG-6362](bugs/BUG-6362-vn-text-leads-resume-snaps-back.md) | ✅ | ✅ | VN 文字领读：停在屏末后翻屏续播，正文被拽回上一屏、音频从上一屏首句重播 |
| [BUG-6361](bugs/BUG-6361-settings-search-subpage-duplicate-result.md) | ✅ | ✅ | settings-search-subpage-duplicate-result |
| [BUG-6360](bugs/BUG-6360-popup-scheme-button-label-lost-on-design-flip.md) | ✅ | ✅ | popup-scheme-button-label-lost-on-design-flip |
| [BUG-6359](bugs/BUG-6359-popup-header-buttons-overflow-right-edge.md) | ✅ | ✅ | popup-header-buttons-overflow-right-edge |
| [BUG-6358](bugs/BUG-6358-settings-shared-scroll-controller.md) | ✅ | ✅ | 桌面宽屏设置主从左栏分类列表与右栏滚动视图共用 tab 主滚动控制器，Scrollbar 报多 ScrollPosition |
| [BUG-6357](bugs/BUG-6357-mining-target-blocked-silent.md) | ✅ | ✅ | mining-target-blocked-silent |
| [BUG-6356](bugs/BUG-6356-m3e-mining-button-label-clipped.md) | ✅ | ✅ | m3e-mining-button-label-clipped |
| [BUG-6355](bugs/BUG-6355-dropdown-dialog-intrinsics.md) | ✅ | ✅ | 桌面端对话框里的 FushiDropdown 让整个对话框布局失败（debug 打不开制卡按钮编辑器） |
| [BUG-6354](bugs/BUG-6354-generated-book-language-hardcoded-ja.md) | ✅ | ✅ | generated-book-language-hardcoded-ja |
| [BUG-6353](bugs/BUG-6353-vertical-baseline-font-patch-all-platforms.md) | ✅ | ✅ | vertical-baseline-font-patch-all-platforms |
| [BUG-6352](bugs/BUG-6352-reader-content-language-not-effective.md) | ✅ | ✅ | reader-content-language-not-effective |
| [BUG-6351](bugs/BUG-6351-cover-block-watermark-missing-long-title.md) | ✅ | ✅ | 封面色块标题背后的大字水印：长标题不画、短标题与前景标题叠字 |
| [BUG-6350](bugs/BUG-6350-music-home-scroll-reset-on-plugin-change.md) | ✅ | ✅ | 音乐首页往下滚会弹回顶部：插件变更事件把整页换成加载态 |
| [BUG-6349](bugs/BUG-6349-apple-row-dead-focus-node.md) | ✅ | ✅ | 焦点归外层管的列表行仍留一个取不到焦点的节点 |
| [BUG-6348](bugs/BUG-6348-animated-size-freezes-after-reparent.md) | ✅ | ✅ | 尺寸动画途中换父节点后停在半截 |
| [BUG-6347](bugs/BUG-6347-apple-video-chrome-low-contrast-custom-buttons.md) | ✅ | ✅ | Apple 外观播放器控制条在亮画面上看不清、按钮不是玻璃组件 |
| [BUG-6346](bugs/BUG-6346-side-sheet-caption-halo-page-color.md) | ✅ | ✅ | 右侧面板盖住标题行时窗口按钮仍按底下页面取色 |
| [BUG-6345](bugs/BUG-6345-apple-manga-settings-tabs-cut-off.md) | ✅ | ✅ | Apple 外观的漫画设置分类栏被折碎、最右一项截断 |
| [BUG-6344](bugs/BUG-6344-apple-system-accent-not-followed.md) | ✅ | ✅ | Apple 外观选「跟随系统」却是黑白，纯黑系统色还会看不清 |
| [BUG-6343](bugs/BUG-6343-home-collage-continue-block-in-widget-cell.md) | ✅ | ✅ | 首页「继续」在拼贴布局下错位、留白、条目重复 |
| [BUG-6342](bugs/BUG-6342-srs-folded-hint-collapsed-width.md) | ✅ | ✅ | srs-folded-hint-collapsed-width |
| [BUG-6341](bugs/BUG-6341-remote-dictionary-empty-unreachable.md) | ✅ | ✅ | 查词服务器全部断连且本机无结果时误报未找到词条 |
| [BUG-6340](bugs/BUG-6340-windows-long-path-recursive-listing.md) | ✅ | ✅ | windows-long-path-recursive-listing |
| [BUG-6339](bugs/BUG-6339-manga-audio-pages-shift-on-volume-update.md) | ✅ | ✅ | 漫画卷就地更新后有声漫画的演出稿与成品仍按旧页号对页 |
| [BUG-6338](bugs/BUG-6338-video-archive-unattributed-root-android.md) | ✅ | ✅ | 没有来源归属的视频在安卓上原件已删也不采用同步来的归档标记 |
| [BUG-6337](bugs/BUG-6337-video-archive-settle-sync-probe-under-lock.md) | ✅ | ✅ | 视频归档标记落地时在主 isolate、同步状态锁内同步探测原件，网络盘卡住就连界面和互联 host 一起冻结 |
| [BUG-6336](bugs/BUG-6336-overwrite-card-drops-game-origin.md) | ✅ | ✅ | 覆写卡片漏带游戏出处 |
| [BUG-6335](bugs/BUG-6335-generated-book-language-html-sample-and-script.md) | ✅ | ✅ | 生成的书判语言时被网页样式和同字母语言带偏 |
| [BUG-6334](bugs/BUG-6334-music-backup-filename-portability.md) | ✅ | ✅ | 含特殊文件名或链接的曲库做不了加密音乐备份，换系统恢复不出来 |
| [BUG-6333](bugs/BUG-6333-cli-irreversible-delete-no-yes.md) | ✅ | ✅ | 命令行里部分不可恢复的删除不要求 --yes |
| [BUG-6332](bugs/BUG-6332-srs-source-series-not-from-library.md) | ✅ | ✅ | 复习出处的系列只看卡上存的名字，旧卡与散开的视频仍按集分组 |
| [BUG-6331](bugs/BUG-6331-ai-library-review-skips-truncated-segment.md) | ✅ | ✅ | AI 自动整理书库：回复没动手就被截断，这一段仍算做完 |
| [BUG-6330](bugs/BUG-6330-browser-extension-update-published-before-disk.md) | ✅ | ✅ | 浏览器扩展自动更新在磁盘副本就绪前就公布新指纹并耗掉唯一一次重载 |
| [BUG-6329](bugs/BUG-6329-manga-source-volume-changes-ignored.md) | ✅ | ✅ | 已入库的漫画卷在来源里加页 / 换图后重扫不更新 |
| [BUG-6328](bugs/BUG-6328-manga-audio-uncovered-kind-ignores-language.md) | ✅ | ✅ | 英文等非中日韩漫画漏念的台词被当成杂讯 |
| [BUG-6327](bugs/BUG-6327-manga-audio-short-volume-all-silent.md) | ✅ | ✅ | 不足 12 句的漫画卷或小说章，新出的句子全失败仍替换旧音频 |
| [BUG-6326](bugs/BUG-6326-write-op-failure-reported-ok.md) | ✅ | ✅ | 写操作有失败项，命令行仍报成功 |
| [BUG-6325](bugs/BUG-6325-scrape-undo-keeps-new-banner.md) | ✅ | ✅ | 撤销刮削写回后，原来的横幅没有还原 |
| [BUG-6324](bugs/BUG-6324-srs-video-save-throws-on-mobile.md) | ✅ | ✅ | 手机上保存复习卡片里的视频片段直接失败 |
| [BUG-6323](bugs/BUG-6323-voice-undo-marks-fallback-selected.md) | ✅ | ✅ | 撤销默认声音后，自动回落的声音变成用户手选 |
| [BUG-6322](bugs/BUG-6322-manga-package-export-digest-mismatch.md) | ✅ | ✅ | 有声漫画导出期间成品被改，打出来的包自己校验不过 |
| [BUG-6321](bugs/BUG-6321-tts-cast-voicing-lost-update.md) | ✅ | ✅ | 小说有声书的选角表与未配音账本被并发任务互相覆盖 |
| [BUG-6320](bugs/BUG-6320-curator-undo-overwritten-by-run.md) | ✅ | ✅ | 库管家跑的过程中撤销上一趟，撤销记录被整份状态覆盖 |
| [BUG-6319](bugs/BUG-6319-manga-drama-rerun-destroys-old-result.md) | ✅ | ✅ | 漫画广播剧重做中途取消或失败，把旧成品一起毁掉 |
| [BUG-6318](bugs/BUG-6318-ai-stream-cut-as-complete.md) | ✅ | ✅ | AI 流式应答没写完就结束，被当成完整结果 |
| [BUG-6317](bugs/BUG-6317-ttu-rebuild-language-default-ja.md) | ✅ | ✅ | ttu-rebuild-language-default-ja |
| [BUG-6316](bugs/BUG-6316-pending-destination-card-dropped-before-landing.md) | ✅ | ✅ | 复习后台制卡还没写完就删掉持久暂存，退出或写入失败时卡丢失 |
| [BUG-6315](bugs/BUG-6315-srs-donation-lost-after-page-closed.md) | ✅ | ✅ | 捐赠上传 / 撤回 / 关掉内容期间离开捐赠页，服务端成功了本机状态却没落地 |
| [BUG-6314](bugs/BUG-6314-managed-subtitle-same-name-overwrite.md) | ✅ | ✅ | 同一视频导入同名主副字幕、多集各集导入同名字幕时互相覆盖受管副本 |
| [BUG-6313](bugs/BUG-6313-lyric-ai-theme-before-lyrics.md) | ✅ | ✅ | 歌词动画 AI 主题在歌词加载完之前自动生成，有歌词的歌被当成纯音乐缓存 |
| [BUG-6312](bugs/BUG-6312-lyric-ai-theme-stuck-loading.md) | ✅ | ✅ | 歌词动画 AI 主题：回复字段类型不对或落盘失败时一直停在生成中 |
| [BUG-6311](bugs/BUG-6311-mihon-store-refresh-revives-removed.md) | ✅ | ✅ | Mihon 仓库刷新期间删除或改地址的仓库被这一轮刷新写回 |
| [BUG-6310](bugs/BUG-6310-youtube-subscribe-late-revive.md) | ✅ | ✅ | YouTube 订阅：同一频道连点两次添加，退订后迟到的那次又把它加回来 |
| [BUG-6309](bugs/BUG-6309-dict-browse-retry-history.md) | ✅ | ✅ | 词典浏览打开词条失败后重试丢了后退历史 |
| [BUG-6308](bugs/BUG-6308-immersion-mine-hardcoded-chinese.md) | ✅ | ✅ | 网页视频制卡失败时，非中文界面显示中文原因 |
| [BUG-6307](bugs/BUG-6307-copy-sentence-dead-button.md) | ✅ | ✅ | 「复制当前句」按钮在多数查词界面点了没有内容 |
| [BUG-6306](bugs/BUG-6306-lookup-purge-word-exact-match.md) | ✅ | ✅ | 按单词清除查词记录：写法和记录不逐字相同就一条都清不掉 |
| [BUG-6305](bugs/BUG-6305-manga-mining-sentence-crosses-half-width.md) | ✅ | ✅ | 漫画制卡例句越过半角 ! ? 取到下一句 |
| [BUG-6304](bugs/BUG-6304-popup-find-same-node-marks.md) | ✅ | ✅ | 弹窗内搜索：同一段文字里命中两处时，后面的高亮抛错或标错位置 |
| [BUG-6303](bugs/BUG-6303-macos-coreaudio-fallback-avfoundation.md) | ✅ | ✅ | macOS 音乐共享输出 coreaudio 打不开时没有第二个输出可退 |
| [BUG-6302](bugs/BUG-6302-music-same-name-lrc-fails-playback.md) | ✅ | ✅ | 歌曲旁边有同名 lrc 就报「Can not open external file」、播放失败 |
| [BUG-6301](bugs/BUG-6301-monet-cover-shows-custom-portrait.md) | ✅ | ✅ | 莫奈肖像选「封面」却显示之前导入的自定义图 |
| [BUG-6300](bugs/BUG-6300-drive-same-name-files-survive-overwrite.md) | ✅ | ✅ | Google Drive 同名文件只删一份：覆盖写 / 删除留下旧副本，之后按名读可能读到旧内容 |
| [BUG-6299](bugs/BUG-6299-glance-trampoline-activity-empty-intent-crash.md) | ✅ | ✅ | Glance 的 trampoline Activity 被空 Intent 拉起导致进程崩溃 |
| [BUG-6298](bugs/BUG-6298-tool-page-bottom-bar-hidden-by-soft-keyboard.md) | ✅ | ✅ | 工具页底部的保存 / 取消键被软键盘盖住 |
| [BUG-6297](bugs/BUG-6297-apple-notification-permission-never-requested.md) | ✅ | ✅ | iOS / macOS 系统通知权限从未申请，「系统通知」开关打不开 |
| [BUG-6296](bugs/BUG-6296-desktop-selection-lookup-silent.md) | ✅ | ✅ | 桌面应用外查词没选中文字或取词失败时没有任何提示 |
| [BUG-6295](bugs/BUG-6295-reader-audiobook-panel-toc-cue-scan-anr.md) | ✅ | ✅ | 阅读中打开有声书面板时主线程逐目录项扫描全书字幕导致无响应 |
| [BUG-6294](bugs/BUG-6294-collection-delete-local-copy-deletes-own-original.md) | ✅ | ✅ | 合集详情页「删除本机副本」会删掉用户自己导入的原片 |
| [BUG-6293](bugs/BUG-6293-remote-manga-index-placeholder-lifecycle.md) | ✅ | ✅ | 网络漫画索引占位行的生命周期没有收口 |
| [BUG-6292](bugs/BUG-6292-music-folder-playlist-missing-tracks.md) | ✅ | ✅ | 按目录生成歌单漏歌：按来源选曲且已登记目录不重扫 |
| [BUG-6291](bugs/BUG-6291-karaoke-preview-tap-looks-up.md) | ✅ | ✅ | 歌词页滑动预览后点字不跳行、变成查词 |
| [BUG-6290](bugs/BUG-6290-android-ffmpeg-session-log-retention.md) | ✅ | ✅ | Android FFmpeg 处理会话逐行保留诊断并在收尾整串复制 |
| [BUG-6289](bugs/BUG-6289-windows-wgc-capture-init-null.md) | ✅ | ✅ | Windows WebView 捕获帧池创建失败后访问空对象 |
| [BUG-6288](bugs/BUG-6288-ai-truncated-tool-call-executed.md) | ✅ | ✅ | AI 回复被输出上限截断时，参数残缺的工具调用照样执行 |
| [BUG-6287](bugs/BUG-6287-audio-snapshot-rebind.md) | ✅ | ✅ | 切换配置或导入设置后仍查询上一份本地音频库 |
| [BUG-6286](bugs/BUG-6286-feedback-link-stacked-merge.md) | ✅ | ✅ | 集成 PR 间接合入的子 PR 描述独有反馈没有登记 |
| [BUG-6285](bugs/BUG-6285-font-family-name-as-identity.md) | ✅ | ✅ | 字体显示名被当成身份：同名的另一个文件注册被跳过 / CSS 里两个不相干文件被合成一个家族 |
| [BUG-6284](bugs/BUG-6284-font-file-health-split-judgement.md) | ✅ | ✅ | 「字体文件能不能用」四处各判各的：字体库说无法加载，阅读器照样给它写 @font-face |
| [BUG-6283](bugs/BUG-6283-font-file-delete-cross-profile.md) | ✅ | ✅ | 删字体文件只看当前这份目录，别的配置还引用的文件被删 |
| [BUG-6282](bugs/BUG-6282-font-catalog-raw-stored-paths.md) | ✅ | ✅ | 字体库按库内形态直读字体目录，保存过的字体全部「无法加载此字体」 |
| [BUG-6281](bugs/BUG-6281-irodori-quote.md) | ✅ | ✅ | Irodori 日语对白拆句后声音包合成续说 |
| [BUG-6280](bugs/BUG-6280-server-layout-dangling-lease-false-qbittorrent.md) | ✅ | ✅ | server-layout-dangling-lease-false-qbittorrent |
| [BUG-6279](bugs/BUG-6279-download-delete-retained-backend-torrent.md) | ✅ | ✅ | download-delete-retained-backend-torrent |
| [BUG-6278](bugs/BUG-6278-download-backend-transient-loss-fails-job.md) | ✅ | ✅ | 下载后端暂时看不到种子（重启 / 断连）时任务约 5 分钟就判成终态 failed，后端回来、下完也不再整理入库 |
| [BUG-6277](bugs/BUG-6277-movie-series-folder-merged-as-episodes.md) | ✅ | ✅ | movie-series-folder-merged-as-episodes |
| [BUG-6276](bugs/BUG-6276-disc-box-set-bare-ordinal.md) | ✅ | ✅ | disc-box-set-bare-ordinal |
| [BUG-6275](bugs/BUG-6275-anki-auto-reposition-overwrites-synced-progress.md) | ✅ | ✅ | anki-auto-reposition-overwrites-synced-progress |
| [BUG-6274](bugs/BUG-6274-dist-mac-orphan-tester-holds-swept-tmp.md) | ✅ | ✅ | dist-mac-orphan-tester-holds-swept-tmp |
| [BUG-6273](bugs/BUG-6273-mining-button-card-type-builtin.md) | ✅ | ✅ | 制卡按钮的卡型下拉在内置笔记类型上只有「单词卡 / 单词 + 例句」 |
| [BUG-6272](bugs/BUG-6272-anime-group-text-filter-name.md) | ✅ | ✅ | 视频源分组里的文本过滤条件被填成它自己的名字 |
| [BUG-6271](bugs/BUG-6271-flatpak-mpv-hwdec-screenshot.md) | ✅ | ✅ | flatpak-mpv-hwdec-screenshot |
| [BUG-6270](bugs/BUG-6270-tachiyomix-17-manga-abi.md) | ✅ | ✅ | keiyoushi 漫画源全部报 `SManga$ContentRating`：宿主缺 tachiyomix 1.7 ABI |
| [BUG-6269](bugs/BUG-6269-video-frame-capture-failure-silent.md) | ✅ | ✅ | video-frame-capture-failure-silent |
| [BUG-6252](bugs/BUG-6252-audio-profile-copy-ownership.md) | ✅ | ✅ | 非活动配置引用的音频库副本被当作孤儿回收 |
| [BUG-6251](bugs/BUG-6251-feedback-decision-read-amplification.md) | ✅ | ✅ | 反馈巡检逐条扫描拍板表，放大 D1 读取量 |
| [BUG-6250](bugs/BUG-6250-lyrics-illustration-state.md) | ✅ | ✅ | 歌词插图已看状态未分享给图集，跳读也解锁插图 |
| [BUG-6249](bugs/BUG-6249-lyrics-caret-transform.md) | ✅ | ✅ | 歌词模式换句后焦点框停在原屏幕位置 |
| [BUG-6248](bugs/BUG-6248-rank-account-profile-totals.md) | ✅ | ✅ | 同一账号多个配置上传的每日字数互相覆盖 |
| [BUG-6247](bugs/BUG-6247-silent-playback-fixtures.md) | ✅ | ✅ | 自动播放测试把验证时序用的提示音送到真实输出设备 |
| [BUG-6246](bugs/BUG-6246-video-resume-progress-lost.md) | ✅ | ✅ | 视频播放经常回不到上次进度：慢流起播提前清 `start` 并丢守护、未就绪上报 0 抹进度、媒体服务器 0 断点覆盖本机进度 |
| [BUG-6245](bugs/BUG-6245-media-server-reconcile-covers.md) | ✅ | ✅ | 媒体服务器（Emby/Jellyfin/Plex）剧集重索引后重复入库、分集资料与剧照错绑、已同步/改名合集封面缺失 |
| [BUG-6244](bugs/BUG-6244-dict-sticky-header-overlap-and-toc-jank.md) | ✅ | ✅ | 词典滚动时粘顶标题栏错位遮挡正文，隐藏目录搜索与词典翻阅及后台建索引 |
| [BUG-6243](bugs/BUG-6243-manga-shelf-sidecar-race.md) | ✅ | ✅ | 漫画自动刷新与保留下载移出书架并发写坏侧车 |
| [BUG-6242](bugs/BUG-6242-irodori-v5-server-rejects-caption.md) | ✅ | ✅ | irodori-v5-server-rejects-caption |
| [BUG-6241](bugs/BUG-6241-gen4-anonymous-card-trace.md) | ✅ | ✅ | 复习库迁移失败报告缺卡片调度和身份收敛证据 |
| [BUG-6240](bugs/BUG-6240-remote-stream-interrupt-next-episode.md) | ✅ | ✅ | remote-stream-interrupt-next-episode |
| [BUG-6239](bugs/BUG-6239-sched-release-export-empty-from-subdir.md) | ✅ | ✅ | sched-release-export-empty-from-subdir |
| [BUG-6238](bugs/BUG-6238-ci-gate-process-gaps-20261217.md) | 🚧 | 🚧 | 合并门流程缺口（2026-12-17 合并批次登记） |
| [BUG-6237](bugs/BUG-6237-main-old-pr-head-flutter-installer.md) | 🚧 | 🚧 | main.yml 给早于 setup-fushi-flutter 的 PR head 补装安装动作（过渡期兼容层，待清理） |
| [BUG-6236](bugs/BUG-6236-download-host-policy-before-config.md) | ✅ | ✅ | download-host-policy-before-config |
| [BUG-6235](bugs/BUG-6235-ios-hdr-video-dark.md) | ✅ | ✅ | iOS 播 HDR 视频比系统播放器暗一截 |
| [BUG-6234](bugs/BUG-6234-srs-multi-cap-minutes-display.md) | ✅ | ✅ | 多条每日复习上限并存时到期一格误显示剩余分钟 |
| [BUG-6233](bugs/BUG-6233-audiobook-exact-cursor.md) | ✅ | ✅ | 有声书连续原文匹配把下一句的短词定位到上一句尾部 |
| [BUG-6232](bugs/BUG-6232-desktop-wheel-dead-all-pages.md) | ✅ | ✅ | 桌面端滚轮在所有页面失效（拖滚动条正常） |
| [BUG-6231](bugs/BUG-6231-yt-rqh-head-probe-403.md) | ✅ | ✅ | yt-rqh-head-probe-403 |
| [BUG-6230](bugs/BUG-6230-ext-storage-write-fail-silent.md) | ✅ | ✅ | ext-storage-write-fail-silent |
| [BUG-6229](bugs/BUG-6229-review-before-anki.md) | ✅ | ✅ | 已使用 Fushi 复习的配对设备仍被询问新卡去向 |
| [BUG-6228](bugs/BUG-6228-itest-debug-open-popup-never-mounts-android.md) | ✅ | ✅ | itest-debug-open-popup-never-mounts-android |
| [BUG-6227](bugs/BUG-6227-android-popup-webview-input-ime-stolen-by-flutter-field.md) | ✅ | ✅ | android-popup-webview-input-ime-stolen-by-flutter-field |
| [BUG-6226](bugs/BUG-6226-popup-find-lemma-front-result-only.md) | ✅ | ✅ | popup-find-lemma-front-result-only |
| [BUG-6225](bugs/BUG-6225-popup-find-webview-focus-non-windows.md) | ✅ | ✅ | popup-find-webview-focus-non-windows |
| [BUG-6224](bugs/BUG-6224-continuous-window-axis.md) | ✅ | ✅ | 连续阅读跨视口长文本用错末边计数轴 |
| [BUG-6223](bugs/BUG-6223-music-mpv-event-pump-self-deadlock.md) | ✅ | ✅ | 音乐自动切歌后 mpv 事件泵自锁、播放永久静默卡死 |
| [BUG-6222](bugs/BUG-6222-gen4-cycle-owner.md) | ✅ | ✅ | 复习历史环导致同一条日志被重复投影后误删 |
| [BUG-6221](bugs/BUG-6221-srs-external-front.md) | ✅ | ✅ | 外部查词打开复习笔记时主窗口留在后台 |
| [BUG-6220](bugs/BUG-6220-gal-animation-tier.md) | ✅ | ✅ | 游戏制卡动图忽略清晰度档 |
| [BUG-6219](bugs/BUG-6219-webui-bare-switch-unclickable.md) | ✅ | ✅ | webui-bare-switch-unclickable |
| [BUG-6218](bugs/BUG-6218-server-lock-test-jit-compile-in-test-budget.md) | ✅ | ✅ | server-lock-test-jit-compile-in-test-budget |
| [BUG-6217](bugs/BUG-6217-headword-supersede-test-assumes-engine-idle.md) | ✅ | ✅ | headword-supersede-test-assumes-engine-idle |
| [BUG-6216](bugs/BUG-6216-music-materializer-stale-eviction-deletes-newest.md) | ✅ | ✅ | music-materializer-stale-eviction-deletes-newest |
| [BUG-6215](bugs/BUG-6215-en-aux-prefix-strips-to-pronoun.md) | ✅ | ✅ | en-aux-prefix-strips-to-pronoun |
| [BUG-6214](bugs/BUG-6214-en-negative-contraction-phrase-head.md) | ✅ | ✅ | 英语否定缩约当短语首词查不到短语词条（wasn't around ↛ be around） |
| [BUG-6213](bugs/BUG-6213-reader-latin-punct-cjk-fullwidth.md) | ✅ | ✅ | reader-latin-punct-cjk-fullwidth |
| [BUG-6212](bugs/BUG-6212-srt-unnumbered-lines.md) | ✅ | ✅ | SRT 缺少序号时单行正文被丢弃 |
| [BUG-6211](bugs/BUG-6211-decisions-sig-blind-spot.md) | 🚧 | 🚧 | decisions-sig-blind-spot |
| [BUG-6210](bugs/BUG-6210-lapis-setup-superseded-empty-failure.md) | ✅ | ✅ | 刷新或切换应用顶掉在途的建 Lapis 后弹出空原因的失败提示 |
| [BUG-6209](bugs/BUG-6209-anki-empty-note-type-first-fields-null.md) | ✅ | ✅ | kuma3 空笔记类型刷新离线已制卡缓存报查询失败 |
| [BUG-6208](bugs/BUG-6208-anki-direct-card-move-silent-fail.md) | ✅ | ✅ | 并行版加卡后移卡到目标牌组失败被静默吞掉 |
| [BUG-6207](bugs/BUG-6207-anki-direct-checksum-html-nfc.md) | ✅ | ✅ | 并行版查重校验和未剥 HTML / 未做 NFC，带 HTML 或分解形假名的词查不出重复 |
| [BUG-6206](bugs/BUG-6206-epub-href-decoding.md) | ✅ | ✅ | EPUB 书内链接和目录跳到不同锚点，错误转义可中断解析 |
| [BUG-6205](bugs/BUG-6205-anki-half-created-note-type-stuck.md) | ✅ | ✅ | 笔记类型模板写入失败后重试报已存在、卡片模板为空 |
| [BUG-6204](bugs/BUG-6204-en-scan-collapsible-newline-stop.md) | ✅ | ✅ | 取词前向扫描把 HTML 里会折成空格的源码换行当终点，跨行短语 / 断词查不到 |
| [BUG-6203](bugs/BUG-6203-anki-permission-callback-cancel-misread.md) | ✅ | ✅ | 权限回调被取消（空数组）时误判为永久拒绝 |
| [BUG-6202](bugs/BUG-6202-en-lookup-soft-hyphen-line-break.md) | ✅ | ✅ | 英文查词：软连字符、行末连字符断词、空白串让整词 / 短语查不到 |
| [BUG-6201](bugs/BUG-6201-anki-parallel-bare-note-model-uri.md) | ✅ | ✅ | 并行版 / kuma3 读写笔记字段与笔记类型时落到官方主包 provider |
| [BUG-6200](bugs/BUG-6200-manga-ocr-nodes-pile-up-pageturn-slow.md) | ✅ | ✅ | 漫画整卷 OCR 跑着时翻页越来越慢、退出重进才恢复 |
| [BUG-6199](bugs/BUG-6199-en-dict-redirect-ignores-rules.md) | ✅ | ✅ | 跟随词典重定向时无视去变形规则与词条 rules（wty 英语查词噪声） |
| [BUG-6198](bugs/BUG-6198-anki-aux-process-stale-target.md) | ✅ | ✅ | 辅助进程在切换「Anki 应用」后仍读旧选择 |
| [BUG-6197](bugs/BUG-6197-android-rar-manga-import-needs-external-7zip.md) | ✅ | ✅ | Android / iOS 导入 RAR、CBR 必然失败：RAR 只交外部 7-Zip 命令行，移动端没有 |
| [BUG-6196](bugs/BUG-6196-remote-collection-add-to-library.md) | ✅ | ✅ | 视频合集详情页：剧集只在媒体服务器上（未入库）时没有「加入媒体库」，只有入库后的「移出媒体库」 |
| [BUG-6195](bugs/BUG-6195-reader-small-wheel-deltas.md) | ✅ | ✅ | 连续滚动时触控板首拍微移被误判为跨章 |
| [BUG-6194](bugs/BUG-6194-tcy-edge-after-style-change.md) | 🚧 | 🚧 | 竖排纵中横换样式后贴边（反馈 yL-0SNp6Da，未复现） |
| [BUG-6193](bugs/BUG-6193-floating-lyric-lookup-no-pause.md) | ✅ | ✅ | 悬浮字幕下查词不触发查词时暂停 |
| [BUG-6192](bugs/BUG-6192-vtt-character-references.md) | ✅ | ✅ | WebVTT 字幕把字符引用直接显示为源码 |
| [BUG-6191](bugs/BUG-6191-subtitle-text-direction.md) | ✅ | ✅ | 切换为阿拉伯语界面后英文视频字幕顺序颠倒 |
| [BUG-6190](bugs/BUG-6190-anidb-login-test-missing-api-key-hint.md) | ✅ | ✅ | anidb-login-test-missing-api-key-hint |
| [BUG-6189](bugs/BUG-6189-reader-xhtml-standards.md) | ✅ | ✅ | XHTML 章节当 text/html 下发后不进标准模式（缺 DOCTYPE 或带 Transitional 声明） |
| [BUG-6188](bugs/BUG-6188-vtt-keyword-cue-id.md) | ✅ | ✅ | WebVTT 把标识符以块关键字开头的字幕整条丢弃 |
| [BUG-6187](bugs/BUG-6187-settings-custom-rows-cli-gaps.md) | 🚧 | ✅ | settings-custom-rows-cli-gaps |
| [BUG-6186](bugs/BUG-6186-web-browser-extension-mine-no-media.md) | ✅ | ✅ | app 内浏览器里浏览器扩展查词制卡没有媒体 |
| [BUG-6185](bugs/BUG-6185-reader-illustration-paragraph.md) | ✅ | ✅ | 阅读器大图包装元素使段落在重新解析时断开 |
| [BUG-6184](bugs/BUG-6184-unity-tmp-ruby-lookup.md) | ✅ | ✅ | Unity TMP 含振假名的台词无法高亮与点击查词 |
| [BUG-6183](bugs/BUG-6183-gal-lookup-client-recovery.md) | 🚧 | ✅ | 初次绑定时游戏客户区不可用，恢复窗口后内嵌查词仍挂起 |
| [BUG-6182](bugs/BUG-6182-unity-lookup-hover-feedback.md) | ✅ | ✅ | Unity 内嵌查词已能点击但悬停无高亮 |
| [BUG-6181](bugs/BUG-6181-unity-il2cpp-player-instance-id.md) | ✅ | ✅ | Unity 6 IL2CPP 缺少 m_InstanceID 时无法在游戏内点词 |
| [BUG-6180](bugs/BUG-6180-system-tts-fallback-fixed-filename.md) | ✅ | ✅ | system-tts-fallback-fixed-filename |
| [BUG-6179](bugs/BUG-6179-tts-fallback-subtitle-needs-tts-services.md) | ✅ | ✅ | 设置「兜底声音」副标题要等 TtsServices 建好才显示生效值，全新安装英语查词下看不到「系统语音」 |
| [BUG-6178](bugs/BUG-6178-en-irregular-form-regular-strip.md) | ✅ | ✅ | 已登记为不规则形的词又被同类规则后缀剥一遍（hasn't → ha、best → b） |
| [BUG-6177](bugs/BUG-6177-windows-speech-worker-stderr-decode.md) | ✅ | ✅ | Windows 系统语音工作进程 stderr 按 UTF-8 严格解码，中文系统上成未处理异步错误 |
| [BUG-6176](bugs/BUG-6176-windows-speech-worker-concurrent-write.md) | ✅ | ✅ | Windows 系统语音工作进程并发请求时 write 撞上 flush 的 bound 状态，两个请求一起失败 |
| [BUG-6175](bugs/BUG-6175-en-redirect-inflection-after-deinflect.md) | ✅ | ✅ | 变形还原后又跟随带屈折标签的词典重定向，成了两层屈折（seeded → see） |
| [BUG-6174](bugs/BUG-6174-lookup-tie-order-unstable.md) | ✅ | ✅ | 比较器打平的结果先后不确定，随别的结果增减而互换 |
| [BUG-6173](bugs/BUG-6173-en-inflection-stacking.md) | ✅ | ✅ | 英语屈折规则能对同一个词叠用（singing → s[ing,ing]） |
| [BUG-6172](bugs/BUG-6172-en-redirect-dangling-target.md) | ✅ | ✅ | 跟随词典重定向时不核对目标在本词典里能否落地（better → we'll） |
| [BUG-6171](bugs/BUG-6171-en-interposed-object-overmatch.md) | ✅ | ✅ | 英语短语动词「宾语插入」不设边界，大量误配（was hauled up → be up） |
| [BUG-6170](bugs/BUG-6170-reader-floating-lyric-fallback-latin-word-start.md) | ✅ | ✅ | 阅读器悬浮歌词点词回落路由从被点字母起查英文词 |
| [BUG-6169](bugs/BUG-6169-en-contraction-tail-word-start.md) | ✅ | ✅ | 点英文缩合形撇号后半截（don’t 的 t / it’s 的 s）从后半截起查 |
| [BUG-6168](bugs/BUG-6168-live-book-upload-index.md) | ✅ | ✅ | 互联上传书籍时同一同步键下书名与正文可能来自不同记录 |
| [BUG-6167](bugs/BUG-6167-yomitan-classify-written-records.md) | ✅ | ✅ | Yomitan 空分卷导致词频、音标词典被误判成词条或汉字词典 |
| [BUG-6166](bugs/BUG-6166-music-lrc-timed-text.md) | ✅ | ✅ | 时间戳后的方括号歌词被误当作 LRC 元数据 |
| [BUG-6165](bugs/BUG-6165-audio-template-empty-reading.md) | ✅ | ✅ | 音频源模板空读音拼成空串（与 Yomitan 不一致） |
| [BUG-6164](bugs/BUG-6164-subdl-tier-network-and-language-page.md) | ✅ | ✅ | subdl-tier-network-and-language-page |
| [BUG-6163](bugs/BUG-6163-fushi-api-web-cors.md) | ✅ | ✅ | fushi-api-web-cors |
| [BUG-6162](bugs/BUG-6162-popup-audio-url-cache-stale.md) | ✅ | ✅ | popup-audio-url-cache-stale |
| [BUG-6161](bugs/BUG-6161-analyzer-plugin-scope-whole-workspace.md) | ✅ | ✅ | 点名文件的 `dart analyze` 被 analyzer 插件放大成分析整个工作区 |
| [BUG-6160](bugs/BUG-6160-fushi-api-nokey-csrf-simple-requests.md) | ✅ | ✅ | fushi-api-nokey-csrf-simple-requests |
| [BUG-6159](bugs/BUG-6159-native-guard-inherited-module-path.md) | 🚧 | 🚧 | Python 拉起 Windows PowerShell 继承不兼容模块后找不到 Get-FileHash |
| [BUG-6158](bugs/BUG-6158-ffmpeg-progress-wall-clock-assertion.md) | 🚧 | 🚧 | 持续上报进度的模拟抽取偶发耗时断言失败 |
| [BUG-6157](bugs/BUG-6157-hosted-linux-native-scratch-mapping.md) | 🚧 | 🚧 | Linux 短命 isolate 退出后，NativeScratch 的旧地址仍有映射 |
| [BUG-6156](bugs/BUG-6156-heavy-explicit-booking.md) | ✅ | ✅ | heavy 的显式内存上限被分析历史记账覆盖 |
| [BUG-6155](bugs/BUG-6155-dist-exit-line-framing.md) | ✅ | ✅ | worker 末行无换行时退出报告粘连，丢失内存超限记录 |
| [BUG-6154](bugs/BUG-6154-sched-analyze-sibling-caps.md) | ✅ | ✅ | 新路径分析反复派到同包多数路径已超内存上限的节点 |
| [BUG-6153](bugs/BUG-6153-srs-late-field-alias-cache.md) | ✅ | ✅ | SRS 跨设备字段定义迟到后，已收笔记的排序字段仍为空 |
| [BUG-6152](bugs/BUG-6152-windows-dist-runner-exit-255.md) | 🚧 | 🚧 | Windows 本机测试进程提前退出导致 32 个套件无有效结果 |
| [BUG-6151](bugs/BUG-6151-local-gate-github-transport.md) | 🚧 | 🚧 | 本机门把 GitHub 连接中断判成测试失败或直接异常退出 |
| [BUG-6150](bugs/BUG-6150-macos-pods-spec-dns.md) | 🚧 | 🚧 | macOS 构建在 CocoaPods 拉取 ZIPFoundation 规格时解析域名失败 |
| [BUG-6149](bugs/BUG-6149-stat-fact-anchor-enum-lint.md) | 🚧 | 🚧 | 统计事实读取 lint 把字幕锚点表枚举当成直接查询 |
| [BUG-6148](bugs/BUG-6148-ci-windows-runner-unzip-missing.md) | ✅ | ✅ | ci-windows-runner-unzip-missing |
| [BUG-6147](bugs/BUG-6147-srs-alias-note-type-def-full-rebuild.md) | ✅ | ✅ | srs-alias-note-type-def-full-rebuild |
| [BUG-6146](bugs/BUG-6146-srs-edits-key-filter-builds-whole-note.md) | ✅ | ✅ | srs-edits-key-filter-builds-whole-note |
| [BUG-6145](bugs/BUG-6145-srs-note-type-edit-recomputes-every-note.md) | ✅ | ✅ | srs-note-type-edit-recomputes-every-note |
| [BUG-6144](bugs/BUG-6144-reader-native-selection-scroll.md) | ✅ | ✅ | 小说连续滚动取消桌面原生复制选区 |
| [BUG-6143](bugs/BUG-6143-audiobook-invert-skip-swaps-arrows.md) | ✅ | ✅ | Invert bottom-bar skip buttons swaps the arrow icons, not just the actions (#4543) |
| [BUG-6142](bugs/BUG-6142-web-browser-gestureless-popups-open-tabs.md) | ✅ | ✅ | app 内浏览器：没有手势的 `window.open` 照开新标签；「阻止」弹窗在 iOS / macOS / Windows / Linux 上反而把当前页换走 |
| [BUG-6141](bugs/BUG-6141-lnreader-plugin-navigates-past-fetch-guard.md) | ✅ | ✅ | LNReader 插件经表单提交 / 顶层导航绕过取数桥的本机地址拦截 |
| [BUG-6140](bugs/BUG-6140-reader-epub-launches-external-without-gesture.md) | ✅ | ✅ | EPUB 正文不经真实点按就拉起外部浏览器 / 拨号：`<meta refresh>`、`location=`、`a.click()`、直接 `callHandler('onInternalLink', …)` |
| [BUG-6139](bugs/BUG-6139-win-webview-is-main-frame-always-true.md) | ✅ | ✅ | Windows WebView：shouldInterceptRequest 的每个请求都自称主框架，逐请求广告拦截空转 |
| [BUG-6138](bugs/BUG-6138-popup-headword-descender-clipped.md) | ✅ | ✅ | 查词弹窗英文词头下行部被裁 |
| [BUG-6137](bugs/BUG-6137-audiobook-clip-export-missing-furigana.md) | ✅ | ✅ | 有声书导出片段视频缺振假名 |
| [BUG-6136](bugs/BUG-6136-mdx-sandbox-script-resource-base.md) | ✅ | ✅ | MDX 沙箱里的词典脚本没有资源基址：物書堂转换版查词占位壳跑不起来，卡片全空 |
| [BUG-6135](bugs/BUG-6135-srs-dup-suggest-same-device-senses.md) | ✅ | ✅ | 同步冲突页把同一设备上按义项拆开的同词笔记当成重复建议合并 |
| [BUG-6134](bugs/BUG-6134-dict-vertical-inline-script.md) | ✅ | ✅ | 竖排判据被 body 内联脚本稀释：短竖排词条（大辞林）仍挤成矮带 |
| [BUG-6133](bugs/BUG-6133-dict-empty-record-flip.md) | ✅ | ✅ | MDX 空记录收起后来回翻转 / 脚本晚填内容无法恢复显示 |
| [BUG-6132](bugs/BUG-6132-sandbox-iframe-dict-media.md) | ✅ | ✅ | Windows 查词：带脚本词条的沙箱 iframe 里词典图片 / 样式表全部加载失败 |
| [BUG-6131](bugs/BUG-6131-rar5-empty-symlink-unsafe-entry.md) | ✅ | ✅ | RAR5 归档解压校验把 7-Zip 输出的空 Symbolic Link 字段误判为 unsafeEntry |
| [BUG-6130](bugs/BUG-6130-ci-pr5155-regressions.md) | ✅ | ✅ | PR 5155 的 CI 在工具准备、守卫和并发读写处失败 |
| [BUG-6129](bugs/BUG-6129-v97-tombstone-rename-later-columns.md) | ✅ | ✅ | v97 修复漂移墓碑时按最新结构拷贝，读取旧库没有的 auto_pruned 导致升级失败 |
| [BUG-6128](bugs/BUG-6128-remote-mining-redials-offline-routes.md) | ✅ | ✅ | 远端制卡选路已探明离线后又串行重拨，阻塞本机暂存 |
| [BUG-6127](bugs/BUG-6127-android-webview-teardown-renderer-gone.md) | ✅ | ✅ | Android WebView 销毁期间遗漏 renderer 死亡接管 |
| [BUG-6126](bugs/BUG-6126-video-studio-highlight-preroll.md) | ✅ | ✅ | 字幕工作台点击跳句时高亮上一行 |
| [BUG-6125](bugs/BUG-6125-feedback-account-refresh-isolation.md) | ✅ | ✅ | 账户切换与本地请求失败导致跨设备反馈列表刷新丢失 |
| [BUG-6124](bugs/BUG-6124-feedback-split-header.md) | ✅ | ✅ | 反馈双栏详情置顶把列表页头展开，遮盖已滚动的工单文字 |
| [BUG-6123](bugs/BUG-6123-android-screen-ocr-frame-flow.md) | ✅ | ✅ | Android 截屏识字空回调丢帧及识别期间重入 |
| [BUG-6122](bugs/BUG-6122-android-system-ball-visible-inactive.md) | ✅ | ✅ | Android 可见但未获焦时应用外球进入应用内 |
| [BUG-6121](bugs/BUG-6121-remote-shelf-delete-reentry.md) | ✅ | ✅ | 书架远端书删除确认后可重复进入删除流程 |
| [BUG-6120](bugs/BUG-6120-reader-xhtml-standards-mode.md) | ✅ | ✅ | 未声明 doctype 的 XHTML 章节进入混杂模式 |
| [BUG-6119](bugs/BUG-6119-subdl-pack-first-episode.md) | ✅ | ✅ | SubDL 整季包同时标有首集时漏掉后续集字幕 |
| [BUG-6118](bugs/BUG-6118-playlist-scan-per-file-failure.md) | ✅ | ✅ | 视频清单不可读会中断后续清单和光盘导入 |
| [BUG-6117](bugs/BUG-6117-reader-illustration-phrasing-wrapper.md) | ✅ | ✅ | 段落内的大图被包进非法 div |
| [BUG-6116](bugs/BUG-6116-lnreader-stale-storage-after-clear.md) | ✅ | ✅ | 小说源清除数据后旧请求重新写入插件存储 |
| [BUG-6115](bugs/BUG-6115-playlist-scan-colliding-episode-basenames.md) | ✅ | ✅ | 视频清单重扫漏掉跨目录的同名集或解绑错误 |
| [BUG-6113](bugs/BUG-6113-online-source-query-page-state.md) | ✅ | ✅ | 在线源翻页混入未提交查询且首页失败后重试跳页 |
| [BUG-6111](bugs/BUG-6111-popup-menu-ink-overflow.md) | ✅ | ✅ | 圆角菜单首末行悬停高亮溢出轮廓 |
| [BUG-6110](bugs/BUG-6110-update-reresolve-version-drift.md) | ✅ | ✅ | 更新包 404 重选后回执与安装交接仍使用旧版本号 |
| [BUG-6109](bugs/BUG-6109-profile-popup-stale-snapshot.md) | ✅ | ✅ | 跨进程切换配置后查词弹窗销毁时串写快照 |
| [BUG-6108](bugs/BUG-6108-video-episode-route-ownership.md) | ✅ | ✅ | 本地连播错误替换弹窗路由 |
| [BUG-6107](bugs/BUG-6107-srs-held-decision-idempotence.md) | ✅ | ✅ | 冲突中心已处理的删除再次裁决报错并中断余项 |
| [BUG-6106](bugs/BUG-6106-reader-lyrics-bookmark-study-offset.md) | ✅ | ✅ | 歌词模式书签及收藏回跳会播放前一句 |
| [BUG-6105](bugs/BUG-6105-manga-chapter-webtoon-resume.md) | ✅ | ✅ | 章节式条漫续读丢失页内滚动偏移 |
| [BUG-6104](bugs/BUG-6104-audiobook-rapid-cue-navigation.md) | ✅ | ✅ | 歌词模式快速跳句复用旧句号，反向滚动先前冲再折返 |
| [BUG-6103](bugs/BUG-6103-reader-char-jump-precision.md) | ✅ | ✅ | EPUB 按字数跳转丢失段内落点，末尾 1% 跳到章末 |
| [BUG-6101](bugs/BUG-6101-stat-session-sheet-stale-ids.md) | ✅ | ✅ | 全部会话弹层连续编辑会重复新增游戏字数段 |
| [BUG-6100](bugs/BUG-6100-update-cancel-before-install.md) | ✅ | ✅ | 校验已缓存的更新包或清理下载目录时取消，仍可能启动安装 |
| [BUG-6099](bugs/BUG-6099-startup-preflight-retry.md) | ✅ | ✅ | 启动重试跳过前置装配并可能重复开库 |
| [BUG-6098](bugs/BUG-6098-combo-display-values.md) | ✅ | ✅ | CLI 组合与作品结果缺少生效值 |
| [BUG-6096](bugs/BUG-6096-stat-session-chars-rebucket.md) | ✅ | ✅ | 会话只改字数会按当前日界重算历史统计日 |
| [BUG-6095](bugs/BUG-6095-startup-present-watchdog-disarm.md) | ✅ | ✅ | Windows 首帧尚未光栅化时过早撤销看门狗 |
| [BUG-6094](bugs/BUG-6094-torrent-pause-during-enqueue.md) | ✅ | ✅ | 投递在途时暂停未停后端 |
| [BUG-6093](bugs/BUG-6093-video-episode-route-intent.md) | ✅ | ✅ | 本地合集换页丢失起播意图 |
| [BUG-6092](bugs/BUG-6092-combo-video-context.md) | ✅ | ✅ | CLI 视频作品查询和拆分误用 EPUB 配置 |
| [BUG-6091](bugs/BUG-6091-backup-import-resource-catalog.md) | ✅ | ✅ | 覆盖导入取消字体或发音库仍覆盖本机登记 |
| [BUG-6090](bugs/BUG-6090-anki-sync-replay-field-identity.md) | ✅ | ✅ | Anki 整库下载后重放本机卡片，字段重排会导致内容错位 |
| [BUG-6089](bugs/BUG-6089-browser-stale-close-others.md) | ✅ | ✅ | 网页关掉菜单目标时「关闭其他」误关所有标签 |
| [BUG-6088](bugs/BUG-6088-srs-review-undo-commit.md) | ✅ | ✅ | 远程复习撤销断网后重试误撤更早的操作 |
| [BUG-6087](bugs/BUG-6087-srs-review-media-menu.md) | ✅ | ✅ | 复习卡面原生右键菜单缩放失效，封面和视频无法直接查看及复制 |
| [BUG-6086](bugs/BUG-6086-dict-import-title-path.md) | ✅ | ✅ | 词典标题前导空白导致多套目录无法查词 |
| [BUG-6085](bugs/BUG-6085-leaderboard-partial-split.md) | ✅ | ✅ | 排行榜同一作品补发失败后长期漏算读完和时长 |
| [BUG-6084](bugs/BUG-6084-browser-popup-reclaim.md) | ✅ | ✅ | 浏览器弹出页被回收后切回空白 |
| [BUG-6083](bugs/BUG-6083-dict-import-atomic-replace.md) | ✅ | ✅ | 词典覆盖更新失败时旧本和设置丢失 |
| [BUG-6082](bugs/BUG-6082-leaderboard-reset-over-budget.md) | ✅ | ✅ | 排行榜大书架重置超过每日限额，换机接管无法推进 |
| [BUG-6081](bugs/BUG-6081-video-organize-cleanup-rollback.md) | ✅ | ✅ | 视频整理提交后旧目录清理失败误触磁盘回滚 |
| [BUG-6080](bugs/BUG-6080-manga-stale-chapter-completion.md) | ✅ | ✅ | 漫画末页防抖跨章后可能误写整本读完 |
| [BUG-6079](bugs/BUG-6079-profile-switch-atomic.md) | ✅ | ✅ | 切换配置中断后激活 ID 与实时设置错配 |
| [BUG-6078](bugs/BUG-6078-torrent-unowned-job-delete.md) | ✅ | ✅ | 删除未接管的选择性任务会移除后端原种子 |
| [BUG-6077](bugs/BUG-6077-ai-web-bookmark-undo-identity.md) | ✅ | ✅ | AI 撤销书签删除误判原有同址书签，父目录重建后旧引用失效 |
| [BUG-6076](bugs/BUG-6076-video-playlist-delete-cue-clear.md) | ✅ | ✅ | 合集删除当前字幕后重开仍显示已删台词 |
| [BUG-6075](bugs/BUG-6075-video-shared-subtitle-ownership.md) | ✅ | ✅ | 删除或整理视频版本会带走其他版本共用的外挂字幕 |
| [BUG-6073](bugs/BUG-6073-music-m3u8-comment-path.md) | ✅ | ✅ | 歌单导出漏掉以井号开头的相对路径 |
| [BUG-6071](bugs/BUG-6071-audiobook-cue-preview-boundary.md) | ✅ | ✅ | 有声书单句试听跨轨或播完后没有回到原位 |
| [BUG-6069](bugs/BUG-6069-video-subtitle-import-filename-collision.md) | ✅ | ✅ | 不同视频同名字幕导入覆盖受管副本 |
| [BUG-6068](bugs/BUG-6068-late-cloud-deletion.md) | ✅ | ✅ | 离线设备晚发布的删除被其它资产的复核时间永久压制 |
| [BUG-6067](bugs/BUG-6067-backup-main-srs-swap-recovery.md) | ✅ | ✅ | 覆盖导入主库尚未替换时重启会误换复习库 |
| [BUG-6066](bugs/BUG-6066-ai-profile-undo-loses-manual-edits.md) | ✅ | ✅ | AI 撤销配置写入时删除或覆盖用户随后保存的内容 |
| [BUG-6065](bugs/BUG-6065-audiobook-cue-target-duration.md) | ✅ | ✅ | 有声书跨轨跳句和试听被旧轨时长截断 |
| [BUG-6064](bugs/BUG-6064-music-scan-incomplete-tree.md) | ✅ | ✅ | 音乐库重扫误删读取失败目录的曲目 |
| [BUG-6063](bugs/BUG-6063-interconnect-delete-replay.md) | ✅ | ✅ | 互联删除部分失败后重放会误删重新导入的同键资产 |
| [BUG-6062](bugs/BUG-6062-srs-reset-undo-receipt.md) | ✅ | ✅ | 复习页重置后撤销可能撤掉另一设备的评分 |
| [BUG-6061](bugs/BUG-6061-anki-sync-media-after-logout.md) | ✅ | ✅ | Anki 媒体未传完仍显示同步成功，退出可能丢掉待传附件 |
| [BUG-6060](bugs/BUG-6060-db-swap-handover-recover-pending-restore-unlocked.md) | ✅ | ✅ | 换库交接遗留：recoverPendingRestore 在启动期不在换库锁内，崩溃窗口只被回滚日志挡住 |
| [BUG-6059](bugs/BUG-6059-file-db-fixtures-default-fsync.md) | 🚧 | 🚧 | 仍有大批测试用默认 fsync 的文件库夹具，慢节点上超时 |
| [BUG-6058](bugs/BUG-6058-agent-compact-history-drops-last-turn-thinking.md) | 🚧 | 🚧 | 疑似：compactAgentHistory 剥掉工具循环最后一条 assistant 消息的思考块 |
| [BUG-6057](bugs/BUG-6057-git-registration-scan-test-timeout-not-root-fix.md) | 🚧 | 🚧 | git 登记面扫描测试靠把超时提到 3 分钟，没有把扫描做便宜 |
| [BUG-6056](bugs/BUG-6056-real-async-wait-guard-constant-and-misalign-skip-packages.md) | 🚧 | 🚧 | real_async_wait_ratchet_guard 的「恒值判据」与「等待 / 断言错位」三项只扫 fushi/test |
| [BUG-6055](bugs/BUG-6055-real-async-wait-guard-misses-delayed-pump-in-runasync.md) | ✅ | ✅ | real_async_wait_ratchet_guard 漏掉 runAsync 里的 Future.delayed + tester.pump() |
| [BUG-6054](bugs/BUG-6054-dist-node-overload-heavy-suite-timeouts.md) | 🚧 | 🚧 | dist-node-overload-heavy-suite-timeouts |
| [BUG-6053](bugs/BUG-6053-abbreviation-period-lookup.md) | ✅ | ✅ | 缩写（Ph.D. / U.S. / e.g. / Calif.）查不到：句尾缩写点被当句号剥掉，MDX 不认 StripKey |
| [BUG-6052](bugs/BUG-6052-fushi-rwkv-test-models-missing-on-linux-worker.md) | 🚧 | 🚧 | fushi-rwkv-test-models-missing-on-linux-worker |
| [BUG-6051](bugs/BUG-6051-dict-wide-idle-primary-scroll.md) | ✅ | ✅ | 桌面宽屏词典页空态两个滚动视图共用 tab 主滚动控制器，Scrollbar 报多 ScrollPosition |
| [BUG-6050](bugs/BUG-6050-test-wallclock-poll-budget.md) | ✅ | ✅ | 测试里「轮数 / 墙钟预算封顶」的等待在慢节点伪红（packages/*/test 未受守卫）；IrodoriBatchWorker dispose 后仍发布状态 |
| [BUG-6049](bugs/BUG-6049-local-gate-reuses-never-ran-suites-as-pass.md) | 🚧 | 🚧 | local-gate-reuses-never-ran-suites-as-pass |
| [BUG-6048](bugs/BUG-6048-music-continue-hero-pinned.md) | ✅ | ✅ | 音乐曲库各分区的「继续收听」钉在列表上方，不随内容滚动 |
| [BUG-6047](bugs/BUG-6047-music-mv-backdrop-pauses-on-focus-loss.md) | ✅ | ✅ | 音乐歌词页的 MV 视频背景只在窗口有焦点时显示，切到别的窗口就消失 |
| [BUG-6046](bugs/BUG-6046-dict-empty-records.md) | ✅ | ✅ | 同一 headword 下无可见内容的 MDX 记录（只有 script/link 的占位）在查词卡片里画成空的「1.」 |
| [BUG-6045](bugs/BUG-6045-dict-sandbox-vertical-strip.md) | ✅ | ✅ | 竖排 MDX 释义在查词卡片里挤成一条横向滚动带（沙箱 frame 按内容高度自锁） |
| [BUG-6044](bugs/BUG-6044-mdx-duplicate-key-records.md) | ✅ | ✅ | MDX 同名多条记录：@@@LINK 只取目标首条、样式表只扫前 50 条，物書堂转换版查词出空壳且全书无样式 |
| [BUG-6043](bugs/BUG-6043-ai-agent-opens-at-first-message.md) | ✅ | ✅ | ai-agent-opens-at-first-message |
| [BUG-6042](bugs/BUG-6042-boox-ghost-touch-single-finger-gate.md) | ✅ | ✅ | boox-ghost-touch-single-finger-gate |
| [BUG-6041](bugs/BUG-6041-video-load-failed-text-under-floating-ball.md) | ✅ | ✅ | video-load-failed-text-under-floating-ball |
| [BUG-6040](bugs/BUG-6040-legacy-download-backend-unconfigured-white-screen.md) | ✅ | ✅ | legacy-download-backend-unconfigured-white-screen |
| [BUG-6039](bugs/BUG-6039-feedback-pending-attachments-never-auto-retried.md) | ✅ | ✅ | feedback-pending-attachments-never-auto-retried |
| [BUG-6038](bugs/BUG-6038-widget-profile-stat-window.md) | ✅ | ✅ | 钉在非激活配置上的桌面小组件按激活配置的周起始日 / 统计日界算 |
| [BUG-6037](bugs/BUG-6037-srtbook-rebuild-anchor-drift.md) | ✅ | ✅ | srtbook-rebuild-anchor-drift |
| [BUG-6036](bugs/BUG-6036-popup-ui-text-dictionary-font.md) | ✅ | ✅ | 查词弹窗里的界面文案（「未找到搜索结果」等）用了词典字体而不是软件界面字体 |
| [BUG-6035](bugs/BUG-6035-novel-illustration-pages-blank-skip.md) | ✅ | ✅ | novel-illustration-pages-blank-skip |
| [BUG-6034](bugs/BUG-6034-device-capability-prefs-synced.md) | ✅ | ✅ | 取决于本机引擎 / 硬件的偏好随 Profile、设置同步、备份带到别的设备 |
| [BUG-6033](bugs/BUG-6033-lyrics-follow-pill-lookup.md) | ✅ | ✅ | lyrics-follow-pill-lookup |
| [BUG-6032](bugs/BUG-6032-win32-native-window-menu.md) | ✅ | ✅ | Windows 主窗口会弹出 Win32 原生窗口菜单（还原 / 移动 / 大小 / 最小化 / 最大化 / 关闭） |
| [BUG-6031](bugs/BUG-6031-sched-remote-booking-past-room-waits-forever.md) | ✅ | ✅ | 调度器按 key 的实测预约远端批次，超过节点 room 时空节点也放不下，作业按「等内存」无限排队 |
| [BUG-6030](bugs/BUG-6030-dist-batch-aborted-run-unstarted-suites-red.md) | ✅ | ✅ | dist 批次里某个 flutter test 进程中途退出（255、无 done），没开跑的 suite 被门记成 never started 新红 |
| [BUG-6029](bugs/BUG-6029-dist-worker-locked-native-asset-never-started.md) | ✅ | ✅ | dist worker 构建目录里的 native asset 被占用时每批 0 条就判 FAILED，门把整批记成新红 |
| [BUG-6028](bugs/BUG-6028-ci-secret-guard-times-out-on-large-range.md) | ✅ | ✅ | History guard 的 no-tracked-secrets 在大范围（集成分支）上撞 10 分钟上限 |
| [BUG-6027](bugs/BUG-6027-windows-ci-appsmoke-exit-255.md) | 🚧 | ✅ | Windows CI appSmoke 恒以 255 退出（develop 既有） |
| [BUG-6026](bugs/BUG-6026-screen-ocr-frame-recycle-race.md) | — | — | 截屏识字定格帧跨线程回收，选取层 onDraw 画到已回收位图 SIGABRT |
| [BUG-6025](bugs/BUG-6025-desktop-fullscreen-exit-not-owned.md) | ✅ | ✅ | 视频页退出时把用户自己开的窗口全屏也退掉（Windows / Linux / 网页视频同类） |
| [BUG-6024](bugs/BUG-6024-android-mihon-injekt-protobuf.md) | ✅ | ✅ | android-mihon-injekt-protobuf |
| [BUG-6023](bugs/BUG-6023-dict-css-color-scheme-follows-system.md) | ✅ | ✅ | dict-css-color-scheme-follows-system |
| [BUG-6022](bugs/BUG-6022-device-role-prefs-synced.md) | ✅ | ✅ | device-role-prefs-synced |
| [BUG-6021](bugs/BUG-6021-mine-to-server-synced-to-host.md) | ✅ | ✅ | mine-to-server-synced-to-host |
| [BUG-6020](bugs/BUG-6020-audiobook-relocate-reorders-by-name.md) | ✅ | ✅ | 重新定位音频按文件名重排，顺序不是名字序的书整本错位 |
| [BUG-6019](bugs/BUG-6019-audiobook-missing-file-shifts-cues.md) | ✅ | ✅ | 多文件有声书中间缺一个文件，后面每个文件的字幕都挂到别的音频上 |
| [BUG-6018](bugs/BUG-6018-audiobook-intake-file-order.md) | ✅ | ✅ | 同一批音频从不同入口进来播放顺序不同（拖放不排序、下载与素材按 code-unit 排） |
| [BUG-6017](bugs/BUG-6017-subtitle-book-chapters-ignore-file-boundaries.md) | ✅ | ✅ | Subtitle-only multi-file audiobook: generated chapters ignore audio-file boundaries and the 10-minute cap mixes file-local times |
| [BUG-6016](bugs/BUG-6016-audiobook-m4b-export-copy-mismatch.md) | ✅ | ✅ | M4B 导出把位深 / 档次不同的音频判成可直接拷贝，写出解不了码的文件 |
| [BUG-6015](bugs/BUG-6015-tts-backfill-sections-from-last-job.md) | ✅ | ✅ | 补回未配音句按队列里最近一个任务的章重做，不按补回句所在的章 |
| [BUG-6014](bugs/BUG-6014-tts-studio-reuse-positional.md) | ✅ | ✅ | 有声书制作台沿用已入库的章按任务内位置找，换了选章就一章也沿用不上 |
| [BUG-6013](bugs/BUG-6013-srs-bulk-note-materialization.md) | ✅ | ✅ | 浏览器全选一万多条笔记删除 / 改标签 / 批量改字段（及导出、导入、AnkiConnect 批量动作）整批物化笔记，内存涨到几 GB |
| [BUG-6012](bugs/BUG-6012-book-banner-two-stores.md) | ✅ | ✅ | 获取的 MangaBaka 横幅只在合集页显示，书详情页与首页卡片看不到 |
| [BUG-6011](bugs/BUG-6011-windows-separator-video-cover-tests-red.md) | ✅ | ✅ | Windows 本机跑：视频本地文件 / 合集封面卡 / 合集 hero 三个测试按分隔符断言恒红（develop 既有） |
| [BUG-6010](bugs/BUG-6010-context-menu-guard-reach-holes.md) | ✅ | ✅ | 右键菜单统一守卫的两处漏报口 + 一处同类锚点仍在调用点换算 |
| [BUG-6009](bugs/BUG-6009-align-audio-ignores-external-track.md) | ✅ | ✅ | 在线源自动对轴与波形截音频不认外挂音轨 |
| [BUG-6008](bugs/BUG-6008-mining-external-audio-relay.md) | ✅ | ✅ | 在线源外挂音轨制卡不经中继导致 required audio missing |
| [BUG-6007](bugs/BUG-6007-windows-locked-dir-sharing-violation.md) | ✅ | ✅ | Windows 上锁住的进程会话目录让拷入/改名报 errno 32（互联主机读 v4/meta.json 失败） |
| [BUG-6006](bugs/BUG-6006-audiobook-work-profile-device-local-prefs.md) | ✅ | ✅ | audiobook-work-profile-device-local-prefs |
| [BUG-6005](bugs/BUG-6005-manga-tap-turn-then-menu.md) | 🚧 | 🚧 | 安卓平板漫画左右翻页：第一次点按翻页，之后点按只弹菜单 |
| [BUG-6004](bugs/BUG-6004-dist-prepare-ssh0-without-exit-line-read-as-success.md) | 🚧 | 🚧 | dist prepare 发了 nonce 却没收到退出行时，ssh 的 0 仍被当成「准备成功」 |
| [BUG-6003](bugs/BUG-6003-popup-sandbox-host-theme.md) | ✅ | ✅ | popup-sandbox-host-theme |
| [BUG-6002](bugs/BUG-6002-floating-ball-sentence-edit-audio-exclusive.md) | 🚧 | 🚧 | 应用外查词「改句子」与「改句子音频」互斥；PC 改句子弹出后台 Fushi 窗口 |
| [BUG-6001](bugs/BUG-6001-floating-ball-clipboard-lookup-first-word-only.md) | ✅ | ✅ | 悬浮球剪贴板查词只查到首词（整段文字走了下标 0 的分词路径） |
| [BUG-6000](bugs/BUG-6000-stacked-pr-no-ci-shutter.md) | ✅ | ✅ | 叠在别的 PR 分支上的 PR 不跑 CI 快门，schema 快照这类守卫漏到合并时才红 |
| [BUG-5999](bugs/BUG-5999-srs-browse-rwkv-recall-per-query.md) | ✅ | ✅ | srs-browse-rwkv-recall-per-query |
| [BUG-5998](bugs/BUG-5998-context-menu-cross-file-callback-audit.md) | ✅ | ✅ | 右键回调跨文件传入的条目菜单仍可能弹居中面板 |
| [BUG-5997](bugs/BUG-5997-fushicard-apple-tone-tint-dropped.md) | ✅ | ✅ | Apple 设计下 FushiCard 的配色变体（tone）不画淡染底，所有带色调的卡都是灰底 |
| [BUG-5996](bugs/BUG-5996-dist-worker-watch-red-on-wight-win.md) | 🚧 | 🚧 | dist_worker_watch_test 只在 wight-win 上红 5 条（Killed 作业通知写进 stderr、HUP 后 141、孤儿判不出） |
| [BUG-5995](bugs/BUG-5995-download-error-missing-host.md) | ✅ | ✅ | 模型 / 引擎下载失败的提示与日志不写失败的地址 |
| [BUG-5994](bugs/BUG-5994-windows-tls-missing-local-roots.md) | ✅ | ✅ | Windows 缺本机根证书时 app 内下载握手失败（浏览器正常） |
| [BUG-5993](bugs/BUG-5993-dist-mem-watch-kill-read-as-test-red.md) | ✅ | ✅ | dist 内存看门狗杀掉的 flutter test 以 0 退出、超限报告丢失，被当成测试红 |
| [BUG-5992](bugs/BUG-5992-engine-interconnect-surface-stdout-pipe-closed.md) | 🚧 | 🚧 | fushi_engine interconnect_host_surface_test 在 Windows 本机偶发红：shelf 往已关闭的 stdout 管道写错误日志 |
| [BUG-5991](bugs/BUG-5991-worker-windows-dup-case-no-proxy-msbuild.md) | ✅ | ✅ | worker-windows-dup-case-no-proxy-msbuild |
| [BUG-5990](bugs/BUG-5990-profile-switch-resets-device-channels.md) | ✅ | ✅ | 切 Profile 把本机同步 / 互联开关剪回默认 |
| [BUG-5988](bugs/BUG-5988-dist-flutter-tool-harness-crash-no-done.md) | 🚧 | 🚧 | dist 批次的 flutter test 进程中途崩溃，没有 done 事件，整批记红 |
| [BUG-5987](bugs/BUG-5987-dist-lost-batch-strands-platform-only-units.md) | 🚧 | 🚧 | 批次在唯一能跑某平台的节点上断线后，这些 unit 被永久排除、作业以「没跑」结束 |
| [BUG-5986](bugs/BUG-5986-sched-warm-commit-double-read.md) | ✅ | ✅ | 调度器放置轮次两次读槽记录、中途被别的调度器改掉后空断言崩溃 |
| [BUG-5985](bugs/BUG-5985-guard-scan-whole-tree-timeout.md) | ✅ | ✅ | 全仓扫描型源码守卫在慢节点贴着 30 秒超时 |
| [BUG-5984](bugs/BUG-5984-local-gate-concurrent-runs.md) | ✅ | ✅ | local_gate 同一 head 能并发跑两轮，互删 worktree、状态被改回 pending |
| [BUG-5983](bugs/BUG-5983-dist-rerun-cut-stream-red.md) | ✅ | ✅ | dist-rerun-cut-stream-red |
| [BUG-5982](bugs/BUG-5982-dist-scratch-tmpfs-quota.md) | ✅ | ✅ | dist-scratch-tmpfs-quota |
| [BUG-5981](bugs/BUG-5981-migrator-test-host-join-drive-path.md) | ✅ | ✅ | data_root_migrator_test 用宿主 p.join 拼盘符路径，Linux 上与根外规范形对不上 |
| [BUG-5980](bugs/BUG-5980-sched-slot-reused-before-remote-end.md) | ✅ | ✅ | sched-slot-reused-before-remote-end |
| [BUG-5979](bugs/BUG-5979-local-gate-preexisting-red-deadlock.md) | 🚧 | ✅ | local_gate 合并门被 develop 既有红死锁、head 一变全项重跑 |
| [BUG-5978](bugs/BUG-5978-sched-mem-refusal-fit-forgotten-after-run.md) | ✅ | ✅ | 调度器：内存拒收后算出的「能放下几个单元」在缩小的批次跑成后就被丢掉，下一批又按原尺寸发出去再被拒 |
| [BUG-5977](bugs/BUG-5977-sched-stats-memory-refusal-counted-busy.md) | ✅ | ✅ | `heavy.dart --stats`：worker 的内存拒收被算成「busy (slot held by another run, never ran)」 |
| [BUG-5976](bugs/BUG-5976-sched-local-dist-batch-books-ceiling.md) | ✅ | ✅ | 调度器：本机的 dist_test 批次一律按测试上限 12288 MB 记账，实测峰值中位只有 1–5 GB |
| [BUG-5975](bugs/BUG-5975-sched-node-quarantine-infra-streak.md) | ✅ | ✅ | 调度器：一个节点连续 infra 失败照样接批次（wight-win 7 天 207 批 205 批 infra） |
| [BUG-5974](bugs/BUG-5974-dist-ssh-255-silent-exit.md) | 🚧 | ✅ | dist-ssh-255-silent-exit |
| [BUG-5973](bugs/BUG-5973-dist-mac-scratch-session-deleted.md) | ✅ | ✅ | dist-mac-scratch-session-deleted |
| [BUG-5972](bugs/BUG-5972-overlay-mine-test-prefs-unloaded-stale-probe-guard.md) | ✅ | ✅ | 覆盖窗制卡用例夹具没装载偏好 + 卡还在判据守卫查旧写法（mine_failure_exactly_once 既有红） |
| [BUG-5971](bugs/BUG-5971-dist-linux-batch-tmp-on-checkout-disk.md) | ✅ | ✅ | dist-linux-batch-tmp-on-checkout-disk |
| [BUG-5970](bugs/BUG-5970-develop-gate-test-reds.md) | ✅ | ✅ | develop 门既有红：首页海报路径断言、节流墙钟断言、library_map POSIX 路径 |
| [BUG-5969](bugs/BUG-5969-sched-mem-refusal-node-wide-rest.md) | ✅ | ✅ | 调度器：一个作业的批次被 worker 内存拒收，整个节点对本机所有调度器的所有作业都歇着 |
| [BUG-5968](bugs/BUG-5968-popup-keyboard-shortcuts-dead-in-app.md) | ✅ | ✅ | popup-keyboard-shortcuts-dead-in-app |
| [BUG-5967](bugs/BUG-5967-picker-copy-no-feedback.md) | ✅ | ✅ | 安卓选大文件后页面几十秒毫无反应：选择器在把文件复制进缓存，没有任何提示 |
| [BUG-5966](bugs/BUG-5966-reader-position-unchanged-save.md) | ✅ | ✅ | 原样再存同一阅读位置照样换新 updatedAt：小说阅读器开书不读就关也会盖掉别的设备的进度 |
| [BUG-5965](bugs/BUG-5965-itest-apple-shell-wait-for-home.md) | ✅ | ✅ | Windows 集成测试：Apple 设计冷启动等不到首页，测试失败后进程不退出、吃满内存 |
| [BUG-5964](bugs/BUG-5964-linux-card-page-media-custom-scheme.md) | ✅ | ✅ | Linux：WebView 卡面里页面自己的 `<audio>` / `<video>` 指向卡面媒体时放不出来 |
| [BUG-5963](bugs/BUG-5963-windows-webview-new-window-decline.md) | ✅ | ✅ | WebView 不开新窗口时没有正确的应答：Windows 上页面脚本卡死，其余平台把地址载进打开方 |
| [BUG-5962](bugs/BUG-5962-srs-card-handlers-callable-without-gesture.md) | ✅ | ✅ | 卡面敏感 handler 可被卡片模板脚本直接 `callHandler`，页内的手势 / isTrusted 门控形同虚设 |
| [BUG-5961](bugs/BUG-5961-linux-unwind-interposition.md) | ✅ | ✅ | Linux：引擎库导出半套 _Unwind_*，插件里的 C++ 异常一律 std::terminate（缺 /dev/input 时启动即崩） |
| [BUG-5960](bugs/BUG-5960-windows-create-window-deferral-leak.md) | ✅ | ✅ | Windows：`onCreateWindow` 答「已处理」却不建窗时，NewWindowRequested 的 deferral 永不完成、窗口表项泄漏 |
| [BUG-5959](bugs/BUG-5959-inappwebview-callhandler-leaks-to-page-hooks.md) | ✅ | ✅ | flutter_inappwebview 的 `callHandler` 在调用时查页面可改的全局：同 realm 脚本能偷到 handler 名 / 参数 / 桥锁令牌 |
| [BUG-5958](bugs/BUG-5958-srs-export-template-media-hash-names.md) | ✅ | ✅ | 导出到 Anki 的模板 / CSS 媒体是哈希名：Anki「检查媒体」把它们列成未使用，删了牌组就坏；CSS 里只剩哈希名的文件根本不进包 |
| [BUG-5957](bugs/BUG-5957-audiobook-cue-split-silent-failure.md) | ✅ | ✅ | Multi-file audiobook subtitle sync breaks silently when a file length cannot be read |
| [BUG-5956](bugs/BUG-5956-srs-card-media-no-range.md) | ✅ | ✅ | 卡面媒体不支持 Range / 206：卡片里的音视频拖不动进度条，长视频整份读进内存 |
| [BUG-5955](bugs/BUG-5955-audiobook-delete-leaves-paired-srt-row.md) | ✅ | ✅ | 删掉有声书后，书架上那本书一直停在有声书卡（配对 srt_books 行没删） |
| [BUG-5954](bugs/BUG-5954-srs-card-window-open-unhandled.md) | ✅ | ✅ | 卡面没有处理 `window.open`：各平台行为不一，Windows 上卡面被整页带走 |
| [BUG-5953](bugs/BUG-5953-srs-card-links-open-without-gesture.md) | ✅ | ✅ | 卡面里模板脚本合成的 `a.click()` 不经用户操作就打开外链 / 跳来源 / 查词 |
| [BUG-5952](bugs/BUG-5952-srs-card-key-bridge-synthetic-events.md) | ✅ | ✅ | 卡面键盘桥 / 手势脚本把页面脚本合成的事件当成用户输入（可替用户评分、撤销） |
| [BUG-5951](bugs/BUG-5951-srs-card-remote-audio-ssrf.md) | ✅ | ✅ | 卡面远程音频代取可被卡片模板脚本拿来请求本机 / 局域网（SSRF） |
| [BUG-5950](bugs/BUG-5950-srs-card-runtime-media-unresolvable.md) | ✅ | ✅ | 卡片脚本运行时拼出的媒体文件名（_ 开头的模板素材）解析不到：卡面无 base URL，导入又把文件改成哈希名且不留原名 |
| [BUG-5949](bugs/BUG-5949-srs-card-media-rewrite-breaks-script.md) | ✅ | ✅ | 导入模板的卡片脚本被媒体改写弄坏：CSS url() 改写不分语境，把 JS 的 glyphUrl( 改成字符串，整段脚本语法错误 |
| [BUG-5948](bugs/BUG-5948-book-finished-mark-not-synced.md) | ✅ | ✅ | 书的读完标记不跨设备同步：桌面标了读完，手机只拿到阅读位置 |
| [BUG-5947](bugs/BUG-5947-glookup-log-sync-write-blocks-platform-thread.md) | ✅ | ✅ | 查词卡关闭时日志同步写文件，阻塞平台线程并延迟查词恢复 |
| [BUG-5946](bugs/BUG-5946-word-audio-tts-ignores-entry-dictionary-language.md) | ✅ | ✅ | 单词音频 TTS 兜底（系统语音）不认词条出自的词典：中日词典都装着时中文词按日语念 |
| [BUG-5945](bugs/BUG-5945-word-audio-tts-reads-romanized-reading.md) | ✅ | ✅ | 单词音频 TTS 兜底念读音栏的转写：中文词条念拼音（qiǎng）而不是汉字（搶） |
| [BUG-5944](bugs/BUG-5944-lookup-audio-button-hidden-with-tts-fallback.md) | ✅ | ✅ | 音频源全关、只选了 TTS 兜底声音时，查词 ♪ 按钮不渲染、自动朗读不响 |
| [BUG-5943](bugs/BUG-5943-srs-imported-note-type-no-word-field.md) | ✅ | ✅ | srs-imported-note-type-no-word-field |
| [BUG-5942](bugs/BUG-5942-alias-gate-per-op-query.md) | ✅ | ✅ | 批量写入时别名闸对同一个实体的每条修改各查一次索引「出现过没有」：换笔记类型一条笔记二十几次 |
| [BUG-5941](bugs/BUG-5941-retype-apply-slow.md) | ✅ | ✅ | 「更改笔记类型」执行一万多条笔记要两分多钟：内核换类型段每条笔记把整条笔记的修改行按类拼好几遍、逐键整份重解析 |
| [BUG-5940](bugs/BUG-5940-change-note-type-oom.md) | ✅ | ✅ | 浏览器全选一万多条笔记「更改笔记类型」：每改一次映射内存再涨一截，涨到 8.7 GB 后闪退 |
| [BUG-5939](bugs/BUG-5939-windows-webview-texture-half-pixel.md) | ✅ | ✅ | Windows 分数 DPI 下 WebView 纹理原点落在半像素，弹窗偶发发糊错位 |
| [BUG-5938](bugs/BUG-5938-manga-fit-request-loop.md) | ✅ | ✅ | 漫画阅读器在 0×0 视口解析文档，所有页原图 + 降采样图一齐请求，黑屏并撑爆 Java 堆 |
| [BUG-5937](bugs/BUG-5937-srs-browse-rwkv-due-today.md) | ✅ | ✅ | 浏览页把 RWKV 牌组的复习卡全显示成「今天到期」，复习页却一张不出 |
| [BUG-5936](bugs/BUG-5936-dict-sandbox-dark-canvas-blank-swap.md) | ✅ | ✅ | 深色主题下带脚本的词典词条换入沙箱后白底、换入时整块空白 |
| [BUG-5935](bugs/BUG-5935-remote-dual-subtitle-lag.md) | ✅ | ✅ | remote-dual-subtitle-lag |
| [BUG-5934](bugs/BUG-5934-video-pause-on-lookup-ignored.md) | ✅ | ✅ | 视频查词不遵守「查词时暂停」：开关关着也照停 |
| [BUG-5933](bugs/BUG-5933-musicbrainz-recording-labels.md) | ✅ | ✅ | MusicBrainz 录音详情请求因 labels 返回 HTTP 400 |
| [BUG-5932](bugs/BUG-5932-android-native-build-hidden-libclang.md) | ✅ | ✅ | Windows 出 Android 包：fushi_music 缺 libclang，Gradle 只报一句笼统的「要 Rust + cargo-ndk + NDK」 |
| [BUG-5931](bugs/BUG-5931-srs-deleted-card-alias-rebuild.md) | ✅ | ✅ | 导入已删除 Anki 卡的 revlog：挂靠卡 ID 验不上别名，那一段每次收尾整表重算 |
| [BUG-5930](bugs/BUG-5930-srs-remapped-log-alias-rebuild.md) | ✅ | ✅ | 带学习进度导入他人 profile 的 fushi-ext 包：重映射日志验不上别名，每批整表重算，导入变成 O(N²) |
| [BUG-5929](bugs/BUG-5929-srs-write-settle-caches-per-read.md) | ✅ | ✅ | Anki import rebuilds the SRS cache tables for every read inside a write batch |
| [BUG-5928](bugs/BUG-5928-ankidroid-parallel-build-deck-ignored.md) | ✅ | ✅ | ankidroid-parallel-build-deck-ignored |
| [BUG-5927](bugs/BUG-5927-apkg-media-hash-ui-isolate.md) | ✅ | ✅ | Anki import inflates and SHA-1 hashes every media file on the UI isolate |
| [BUG-5926](bugs/BUG-5926-apkg-import-progress-weights.md) | ✅ | ✅ | Anki import progress bar uses fixed 5/45/50 shares, crawls after 50% on note-heavy packages |
| [BUG-5925](bugs/BUG-5925-apkg-fushi-ext-whole-heap.md) | ✅ | ✅ | Anki import decodes the whole fushi-ext into the UI isolate heap even when scheduling is off |
| [BUG-5924](bugs/BUG-5924-video-page-server-series-art.md) | ✅ | ✅ | 视频页里不在本机库的媒体服务器剧没有背景图 / 艺术字 |
| [BUG-5923](bugs/BUG-5923-continue-skips-marked-watched.md) | ✅ | ✅ | 「继续看」落在已标看完的集上（锚点看完只取 +1，不跳过之后已看的集） |
| [BUG-5922](bugs/BUG-5922-masthead-title-descender-clip.md) | ✅ | ✅ | 二级页页头大字页名下伸部被裁掉（「Page background」的 g） |
| [BUG-5921](bugs/BUG-5921-home-server-continue-art.md) | ✅ | ✅ | 首页「继续」里的服务器条目没有背景图 / 艺术字 |
| [BUG-5920](bugs/BUG-5920-srs-browse-edit-tab-backdrop.md) | ✅ | ✅ | 复习浏览页检查器「编辑」页签的字段直接压在自定义背景图上，字看不清 |
| [BUG-5919](bugs/BUG-5919-worker-controls-leak-into-suites-kill-real-batch.md) | ✅ | ✅ | worker 控制变量漏进被测 suite：跑 worker 脚本的测试在真 worker 上打掉所在批次 |
| [BUG-5918](bugs/BUG-5918-local-gate-step-job-crashes-dist-clients.md) | ✅ | 🚧 | local_gate 经 StepProcesses 起 dist_test 客户端：analyze 与 tests 客户端运行中崩溃 |
| [BUG-5917](bugs/BUG-5917-local-gate-tests-stall-on-macos-only-suite.md) | ✅ | ✅ | local_gate 的 tests 项卡在只能 macOS 跑的 onnx 守卫（self-mac 内存不够、wight-mac 不可达） |
| [BUG-5916](bugs/BUG-5916-settings-flatten-and-media-quality-guard-red.md) | ✅ | ✅ | develop 既有红：settings_flatten_anki_profile_test 4 条与 mining_media_quality_guard_test 5 条 |
| [BUG-5915](bugs/BUG-5915-settings-card-media-search-ratchet-red.md) | ✅ | ✅ | develop 红：settings_single_declaration_ratchet 的 Card media 手工搜索登记 19→22 |
| [BUG-5914](bugs/BUG-5914-heavy-dart-test-outside-repo-crash.md) | 🚧 | 🚧 | heavy-dart-test-outside-repo-crash |
| [BUG-5913](bugs/BUG-5913-widget-test-pending-file-writes-teardown.md) | ✅ | ✅ | 反馈页 / 排行榜 widget 测试偶发 tearDown 删临时目录 errno 32（落盘写到一半就收尾） |
| [BUG-5912](bugs/BUG-5912-overlay-image-scheme-content-type.md) | 🚧 | 🚧 | 三端桌面查词浮窗的 image:// 媒体一律按 application/octet-stream 下发，SVG 外字 / 声调图不显示 |
| [BUG-5911](bugs/BUG-5911-game-cover-writer-deletes-managed-files.md) | ✅ | ✅ | 换游戏封面的写口绕过账本直接删受管封面文件，新图写失败时指针指着已删的文件 |
| [BUG-5910](bugs/BUG-5910-engine-rss-assert-process-wide.md) | ✅ | ✅ | 引擎测试用整个测试进程的 maxRss / currentRss 断言单次操作的峰值内存，并发伪红、早有高峰时假绿 |
| [BUG-5909](bugs/BUG-5909-libwebrtc-zero-byte-zip-cached.md) | 🚧 | 🚧 | 下载失败留下的 0 字节 / 半截 libwebrtc zip 被下次构建当成已下载 |
| [BUG-5908](bugs/BUG-5908-combo-merge-absorbed-ops-unpublished.md) | ✅ | ✅ | 合并进共享复习库后，被并入独立库的操作不发布到共享库的位置，没有独立库的设备收不到、此后的修改被扣住 |
| [BUG-5907](bugs/BUG-5907-sdk-patch-bat-lf-flutter-hang.md) | ✅ | ✅ | SDK 补丁脚本把启动脚本写成 LF，worker 上 flutter --version 永久死循环 |
| [BUG-5906](bugs/BUG-5906-ext-action-popup-i18n-race.md) | ✅ | ✅ | ext-action-popup-i18n-race |
| [BUG-5905](bugs/BUG-5905-server-ext-popup-theme.md) | ✅ | ✅ | 连无头服务端时浏览器扩展查词弹窗没有主题 / 尺寸盒 / 语言（窄、非 M3E 配色、按钮换行），popup-size 405 |
| [BUG-5904](bugs/BUG-5904-en-deinflect-spelling-overgenerates.md) | ✅ | ✅ | 英语还原在无词性词典上造出违反拼写规则的假原形（used→us、bigger→bigg/bigge） |
| [BUG-5903](bugs/BUG-5903-en-transform-names-untranslated.md) | ✅ | ✅ | 查词弹窗的英语变形标签不跟界面语言翻译 |
| [BUG-5902](bugs/BUG-5902-ext-youtube-lazy-track-false-fail.md) | ✅ | ✅ | 浏览器扩展 YouTube 字幕已加载成功却弹「字幕轨 英语 加载失败」 |
| [BUG-5901](bugs/BUG-5901-popup-svg-badge-invisible.md) | ✅ | ✅ | popup-svg-badge-invisible |
| [BUG-5900](bugs/BUG-5900-private-torrent-tracker-injection.md) | ✅ | ✅ | private-torrent-tracker-injection |
| [BUG-5899](bugs/BUG-5899-mobile-ankiconnect-api-key-not-verified.md) | ✅ | ✅ | 移动端 AnkiConnect 强制要求 API key，却从不问插件要不要、对不对 |
| [BUG-5898](bugs/BUG-5898-manga-display-soft.md) | ✅ | ✅ | 漫画页图比别的阅读器糊（缩放核 + 取整档 + WebView 二次插值） |
| [BUG-5897](bugs/BUG-5897-music-wheel-scroll-hover-storm.md) | ✅ | ✅ | 音乐页滚轮滚动掉帧：播放条每个位置采样整条重建、内嵌封面两段式建与原图取色、滚动中的悬停反馈 |
| [BUG-5896](bugs/BUG-5896-youtube-music-cover-letterbox.md) | ✅ | ✅ | youtube-music-cover-letterbox |
| [BUG-5895](bugs/BUG-5895-web-video-f11-webview-focus.md) | ✅ | ✅ | 网页档播放页 WebView 持焦时 F11 无反应 |
| [BUG-5894](bugs/BUG-5894-video-web-parentdata-conflict.md) | ✅ | ✅ | video-web-parentdata-conflict |
| [BUG-5893](bugs/BUG-5893-web-video-builtin-white.md) | ✅ | ✅ | web-video-builtin-white |
| [BUG-5892](bugs/BUG-5892-glass-toggle-tile-dialog-fills-height.md) | ✅ | ✅ | glass-toggle-tile-dialog-fills-height |
| [BUG-5891](bugs/BUG-5891-chrome-elevated-de-elevate-relaunch.md) | ✅ | ✅ | 提权 shell 下真 Chrome 测试秒退：Chrome 降权自重启，spawn 的进程 exit 0 |
| [BUG-5890](bugs/BUG-5890-video-network-volume-background-reads.md) | ✅ | ✅ | video-network-volume-background-reads |
| [BUG-5889](bugs/BUG-5889-collection-ghost-duplicate.md) | ✅ | ✅ | 书架「管理合集」比书架多出同名重复合集（用户合集 + 规则 playlist 永不收敛） |
| [BUG-5888](bugs/BUG-5888-win-fullscreen-state-animation.md) | ✅ | ✅ | win-fullscreen-state-animation |
| [BUG-5887](bugs/BUG-5887-video-subtitle-panel-open-full-page-rebuild.md) | ✅ | ✅ | 点开视频字幕侧栏，滑入动画卡住大半秒：字幕源枚举两次整页重建 |
| [BUG-5886](bugs/BUG-5886-srs-card-script-media-rewrite.md) | ✅ | ✅ | 卡面媒体改写把模板 <script> 里的 src= / url( / [sound:] 也改了，模板脚本语法错误不执行 |
| [BUG-5885](bugs/BUG-5885-gamepad-bt-reconnect-gameinput-wedged.md) | ✅ | ✅ | Windows 蓝牙手柄自动关机再开后快捷键全失效，重启 Fushi 也不恢复 |
| [BUG-5884](bugs/BUG-5884-play-while-dl-admit-state.md) | ✅ | ✅ | play-while-dl-admit-state |
| [BUG-5883](bugs/BUG-5883-early-import-lost-torrent-readd.md) | 🚧 | 🚧 | early-import-lost-torrent-readd |
| [BUG-5882](bugs/BUG-5882-inbox-batch-sidecar-orphans.md) | ✅ | ✅ | inbox-batch-sidecar-orphans |
| [BUG-5881](bugs/BUG-5881-srs-deleted-note-field-conflict-stuck.md) | ✅ | ✅ | 带字段冲突的已删笔记点「确认删除」消不掉 |
| [BUG-5880](bugs/BUG-5880-srs-conflict-pending-title-dash.md) | ✅ | ✅ | 冲突中心待裁决笔记标题显示「—」 |
| [BUG-5879](bugs/BUG-5879-server-srs-proto1-main-tables-hidden.md) | 🚧 | 🚧 | server-srs-proto1-main-tables-hidden |
| [BUG-5878](bugs/BUG-5878-video-path-lookup-no-index.md) | ✅ | ✅ | 视频按路径查行没有索引，根外路径按原样存、写法不唯一 |
| [BUG-5877](bugs/BUG-5877-heavy-tool-starved-in-own-job-ceiling.md) | ✅ | ✅ | heavy-tool-starved-in-own-job-ceiling |
| [BUG-5876](bugs/BUG-5876-source-guard-literal-slice-anchors.md) | 🚧 | ✅ | 源码守卫按字面量 indexOf / 相邻成员切片钉旧文件位置，拆一次红一片 |
| [BUG-5875](bugs/BUG-5875-surface-scope-form-probe-skin-branch.md) | ✅ | ✅ | surface-scope-form-probe-skin-branch |
| [BUG-5874](bugs/BUG-5874-reader-panel-kit-duplicate.md) | ✅ | ✅ | reader-panel-kit-duplicate |
| [BUG-5873](bugs/BUG-5873-download-jobs-identity-full-scan.md) | ✅ | ✅ | download-jobs-identity-full-scan |
| [BUG-5872](bugs/BUG-5872-app-model-local-audio-owned-slot.md) | ✅ | ✅ | app-model-local-audio-owned-slot |
| [BUG-5871](bugs/BUG-5871-skin-ratchet-misses-ctor-param-and-trait-set.md) | ✅ | ✅ | skin-ratchet-misses-ctor-param-and-trait-set |
| [BUG-5870](bugs/BUG-5870-app-icon-probe-sync-notify-in-build.md) | ✅ | ✅ | 应用图标网格 initState 在 Windows 上同步改全局 appIconCustomSupported，构建期触发 ListenableBuilder 重建（settings_schema_coverage 本机红） |
| [BUG-5869](bugs/BUG-5869-app-icon-probe-notifies-during-build.md) | ✅ | ✅ | app-icon-probe-notifies-during-build |
| [BUG-5868](bugs/BUG-5868-o2-video-page-skin-branches.md) | ✅ | ✅ | o2-video-page-skin-branches |
| [BUG-5867](bugs/BUG-5867-skin-contract-bool-escape.md) | ✅ | ✅ | skin-contract-bool-escape |
| [BUG-5866](bugs/BUG-5866-skin-ratchet-misses-contract-enum-compare.md) | ✅ | ✅ | skin-ratchet-misses-contract-enum-compare |
| [BUG-5865](bugs/BUG-5865-db-close-yields-before-seal.md) | ✅ | ✅ | db-close-yields-before-seal |
| [BUG-5864](bugs/BUG-5864-download-op-delete-files-not-deleted.md) | ✅ | ✅ | download-op-delete-files-not-deleted |
| [BUG-5863](bugs/BUG-5863-step-processes-posix-grace-test-red-on-mac-worker.md) | 🚧 | 🚧 | step-processes-posix-grace-test-red-on-mac-worker |
| [BUG-5862](bugs/BUG-5862-local-analyze-job-ceiling-crash.md) | ✅ | ✅ | local-analyze-job-ceiling-crash |
| [BUG-5861](bugs/BUG-5861-subtitle-source-shape-own-codec.md) | ✅ | ✅ | subtitle-source-shape-own-codec |
| [BUG-5858](bugs/BUG-5858-drift-zone-key-root-registry.md) | 🚧 | 🚧 | drift-zone-key-root-registry |
| [BUG-5857](bugs/BUG-5857-server-root-path-raw-update-bypasses-root-registry.md) | ✅ | ✅ | server-root-path-raw-update-bypasses-root-registry |
| [BUG-5856](bugs/BUG-5856-dist-worker-prepare-python-missing.md) | ✅ | ✅ | dist-worker-prepare-python-missing |
| [BUG-5855](bugs/BUG-5855-test-wait-wrong-condition-inventory.md) | ✅ | ✅ | 测试等待的条件与紧随断言读的状态错位、testWidgets 里调 untilReal* 挂死 |
| [BUG-5854](bugs/BUG-5854-download-ops-guard-backend-unavailable.md) | ✅ | ✅ | download-ops-guard-backend-unavailable |
| [BUG-5853](bugs/BUG-5853-widget-test-db-close-hangs-on-drift-opening-lock-in-dead-fakeasync.md) | ✅ | ✅ | widget-test-db-close-hangs-on-drift-opening-lock-in-dead-fakeasync |
| [BUG-5852](bugs/BUG-5852-reader-test-harness-hand-listed-engine-modules.md) | 🚧 | ✅ | 阅读器 JS 测试夹具各自手写引擎模块装配表，与 install.js 脱节（selection.js 委托判据后整批红） |
| [BUG-5851](bugs/BUG-5851-overlay-mine-sentence-bridge-never-reaches-repo.md) | ✅ | ✅ | overlay-mine-sentence-bridge-never-reaches-repo |
| [BUG-5850](bugs/BUG-5850-galgame-scrape-dialog-use-does-not-close.md) | ✅ | ✅ | galgame-scrape-dialog-use-does-not-close |
| [BUG-5849](bugs/BUG-5849-beforeopen-long-lived-subscriptions-trapped-in-drift-open-zone.md) | ✅ | ✅ | beforeopen-long-lived-subscriptions-trapped-in-drift-open-zone |
| [BUG-5848](bugs/BUG-5848-root-registry-snapshot-read-after-close.md) | ✅ | ✅ | 偏好快照替换后 RootRegistry 的 unawaited 重读与关库竞争 |
| [BUG-5847](bugs/BUG-5847-stored-path-join-mixed-separators-windows-forward-slash-root.md) | ✅ | ✅ | stored-path-join-mixed-separators-windows-forward-slash-root |
| [BUG-5846](bugs/BUG-5846-develop-tip-ci-test-reds-outside-batch3.md) | ✅ | ✅ | develop-tip-ci-test-reds-outside-batch3 |
| [BUG-5845](bugs/BUG-5845-home-dashboard-continue-logo-tile-test-timeout.md) | ✅ | ✅ | home-dashboard-continue-logo-tile-test-timeout |
| [BUG-5844](bugs/BUG-5844-develop-source-guards-drifted-stale-anchors.md) | ✅ | ✅ | develop-source-guards-drifted-stale-anchors |
| [BUG-5843](bugs/BUG-5843-video-remote-default-subtitle-catch-narrowed-to-exception.md) | ✅ | ✅ | video-remote-default-subtitle-catch-narrowed-to-exception |
| [BUG-5842](bugs/BUG-5842-video-page-stale-remote-episode-failure-test-hangs.md) | ✅ | ✅ | video-page-stale-remote-episode-failure-test-hangs |
| [BUG-5841](bugs/BUG-5841-backup-merge-manga-chapter-states-no-landing-broadcast.md) | ✅ | ✅ | backup-merge-manga-chapter-states-no-landing-broadcast |
| [BUG-5840](bugs/BUG-5840-subtitle-selection-two-typed-codecs.md) | ✅ | ✅ | subtitle-selection-two-typed-codecs |
| [BUG-5839](bugs/BUG-5839-h7-video-page-backend-branching-step2.md) | ✅ | ✅ | h7-video-page-backend-branching-step2 |
| [BUG-5838](bugs/BUG-5838-develop-reader-guard-reds.md) | ✅ | ✅ | develop-reader-guard-reds |
| [BUG-5837](bugs/BUG-5837-server-audiobook-prune-test-persist-dir.md) | ✅ | ✅ | 服务端有声书对账用例仍按「对账直接删持久目录」断言（managed-ledger 合入后红） |
| [BUG-5836](bugs/BUG-5836-sched-old-slot-no-take-lock.md) | 🚧 | 🚧 | 过渡期：代数 ≤30 的调度器发旧版 worker_slot.sh，不认接管者锁 take.lock |
| [BUG-5835](bugs/BUG-5835-regex-ledger-evidence-full-source.md) | 🚧 | 🚧 | 正则账本证据核验只核一条来源，能被同行拼接 / 同名调用绕过 |
| [BUG-5834](bugs/BUG-5834-srs-empty-legacy-main-tables-block-open.md) | ✅ | ✅ | srs-empty-legacy-main-tables-block-open |
| [BUG-5833](bugs/BUG-5833-git-entry-env-regex-dart-source.md) | 🚧 | 🚧 | git_entry_env_test 用正则抠 Dart 源码 40 处 |
| [BUG-5832](bugs/BUG-5832-engine-video-tests-red-on-windows.md) | ✅ | ✅ | fushi_engine 两条视频用例只在 Windows 上红（integration/batch3 基线即红） |
| [BUG-5831](bugs/BUG-5831-sched-remote-lock-held-idle.md) | ✅ | ✅ | 跨机器：批与批之间远端槽锁仍被本机守护进程持着，别的机器只能 busy |
| [BUG-5830](bugs/BUG-5830-playlist-entry-position-dead-field.md) | ✅ | ✅ | 播放列表条目的逐集 positionMs 是没有写入方的死字段，video_position_restore 集成测试按它断言必红 |
| [BUG-5829](bugs/BUG-5829-server-book-prune-test-keeper.md) | ✅ | ✅ | server-book-prune-test-keeper |
| [BUG-5828](bugs/BUG-5828-v183-pending-segment-gate-test-premise-gone.md) | ✅ | ✅ | v183-pending-segment-gate-test-premise-gone |
| [BUG-5827](bugs/BUG-5827-audiobook-card-studio-unreachable.md) | ✅ | ✅ | audiobook-card-studio-unreachable |
| [BUG-5826](bugs/BUG-5826-git-program-literal-to-non-launch-callee.md) | 🚧 | 🚧 | git 登记面守卫：`'git'` 程序字面量交给非起进程的调用、shell 数组展开在命令位置，两处仍按「当场交给 git」放行 |
| [BUG-5825](bugs/BUG-5825-audiobook-persist-dir-second-deleter.md) | ✅ | ✅ | audiobook-persist-dir-second-deleter |
| [BUG-5824](bugs/BUG-5824-remote-graphic-subtitle-temp-handjoin.md) | ✅ | ✅ | remote-graphic-subtitle-temp-handjoin |
| [BUG-5823](bugs/BUG-5823-ci-linux-server-smoke-dict-ls-indented-json.md) | ✅ | ✅ | ci-linux-server-smoke-dict-ls-indented-json |
| [BUG-5822](bugs/BUG-5822-native-always-rule4-instance-member-blind-spot.md) | 🚧 | ✅ | native-always-rule4-instance-member-blind-spot |
| [BUG-5821](bugs/BUG-5821-b3-remote-graphic-subtitle-temp-name-guard.md) | ✅ | ✅ | integration/batch3 守卫红：video_fushi/subtitle.part.dart 的远端图形字幕临时文件名在 tempDirectory 下手拼 |
| [BUG-5820](bugs/BUG-5820-b3-server-host-context-scratch-root-unregistered.md) | ✅ | ✅ | integration/batch3 守卫红：fushi_server 的 server_database_host_context.dart 直接取 scratchRootDirectory 未登记 |
| [BUG-5819](bugs/BUG-5819-b3-integration-stale-guards.md) | 🚧 | 🚧 | b3-integration-stale-guards |
| [BUG-5818](bugs/BUG-5818-storage-usage-ledger-bytes.md) | ✅ | ✅ | storage-usage-ledger-bytes |
| [BUG-5817](bugs/BUG-5817-channel-unsupported-error-escapes-boundary.md) | ✅ | ✅ | channel-unsupported-error-escapes-boundary |
| [BUG-5816](bugs/BUG-5816-native-load-rethrow-boundaries-narrow.md) | 🚧 | 🚧 | native-load-rethrow-boundaries-narrow |
| [BUG-5815](bugs/BUG-5815-git-list-default-param-and-list-program-launch.md) | 🚧 | 🚧 | git 登记面守卫：形参默认值里以 git 打头的表、程序取自列表变量的起进程，两处仍看不见 |
| [BUG-5814](bugs/BUG-5814-isolate-root-registry-transitive.md) | ✅ | ✅ | 后台 isolate 里根注册表没登记：路径列换算在 `Isolate.run` / `compute` 闭包里抛 StateError |
| [BUG-5813](bugs/BUG-5813-native-always-rule4-cross-package-exits.md) | ✅ | ✅ | native-always-rule4-cross-package-exits |
| [BUG-5812](bugs/BUG-5812-stored-path-string-model-roundtrip.md) | ✅ | ✅ | app 领域模型以字符串路径整行写回，本机解析不了的逻辑路径会被抹掉 |
| [BUG-5811](bugs/BUG-5811-develop-regex-capture-ledger-bypassed.md) | 🚧 | 🚧 | develop-regex-capture-ledger-bypassed |
| [BUG-5810](bugs/BUG-5810-native-always-guard-regex-captures-over-ledger.md) | ✅ | ✅ | native-always-guard-regex-captures-over-ledger |
| [BUG-5809](bugs/BUG-5809-worker-loopback-through-proxy.md) | ✅ | ✅ | worker 环境带代理时 flutter_tester 连回 127.0.0.1 也走代理，测试文件全部加载失败（errno 1225） |
| [BUG-5808](bugs/BUG-5808-ps1-utf8-bom-ansi-codepage.md) | ✅ | ✅ | ps1-utf8-bom-ansi-codepage |
| [BUG-5807](bugs/BUG-5807-overwrite-import-migrates-blob-with-live-context.md) | ✅ | ✅ | 覆盖导入用本机开库上下文迁移包内库（源设备根表丢失） |
| [BUG-5806](bugs/BUG-5806-music-path-key-stale-after-root-move.md) | ✅ | ✅ | music_tracks.path_key 按「解析后的本机路径」落库，根一挪就过期 |
| [BUG-5805](bugs/BUG-5805-windows-patched-pub-junction-untrusted.md) | ✅ | ✅ | Windows 上补丁包与工具目录不得依赖 junction 遍历（RedirectionGuard，errno 448） |
| [BUG-5804](bugs/BUG-5804-reader-audiobook-anchor-seek-test-missing-study-offset.md) | 🚧 | 🚧 | reader-audiobook-anchor-seek-test-missing-study-offset |
| [BUG-5803](bugs/BUG-5803-dist-macos-only-batch-admission-livelock.md) | 🚧 | 🚧 | dist-macos-only-batch-admission-livelock |
| [BUG-5802](bugs/BUG-5802-git-wrapper-scan-lexer-limits.md) | 🚧 | 🚧 | git 登记面守卫的包装扫描是语言无关的近似词法，几处边界会放过包装名的出现 |
| [BUG-5801](bugs/BUG-5801-v183-s01-partial-schema-migration-tests.md) | ✅ | ✅ | v85 迁移测试按局部 v84 形状建库，走到 v183 S01 时 ALTER media_sources 报 no such table |
| [BUG-5800](bugs/BUG-5800-app-icon-custom-support-notify-during-build.md) | ✅ | ✅ | app-icon-custom-support-notify-during-build |
| [BUG-5799](bugs/BUG-5799-nativefn-lookup-closure-unsendable.md) | 🚧 | 🚧 | nativefn-lookup-closure-unsendable |
| [BUG-5798](bugs/BUG-5798-wait-constant-predicate.md) | ✅ | ✅ | 测试等待交给恒值判据：() => false 必然超时、() => true 退回按轮数猜 |
| [BUG-5797](bugs/BUG-5797-mac-worker-peak-underreported.md) | ✅ | ✅ | 远端 worker 的内存峰值在 macOS 上缺报 / 严重少报，短作业报出几 MB 的假峰值 |
| [BUG-5796](bugs/BUG-5796-heavy-cache-green-on-changed-tree.md) | ✅ | ✅ | heavy 的绿结果缓存会把运行中被改 / 被删的树记成绿 |
| [BUG-5795](bugs/BUG-5795-migration-v182-counts-test-premigrates.md) | 🚧 | 🚧 | v182 计数校验用例预迁包内库，onSourceMigrated 的真实 v182→v183 路径未端到端验 |
| [BUG-5794](bugs/BUG-5794-seek-lint-const-duration-reading.md) | ✅ | ✅ | fushi_seek_landing_guess 不把常量 Duration 的读数认作常量 |
| [BUG-5793](bugs/BUG-5793-v183-s01-ddl-breaks-minimal-ladder-fixtures.md) | ✅ | ✅ | v183-s01-ddl-breaks-minimal-ladder-fixtures |
| [BUG-5792](bugs/BUG-5792-unbounded-sql-in-lists.md) | ✅ | ✅ | unbounded-sql-in-lists |
| [BUG-5791](bugs/BUG-5791-remote-analyze-red-verdict-lost.md) | ✅ | ✅ | 远端跑的 analyze 有 issue 时，结论行「N issues found.」传不回来 |
| [BUG-5790](bugs/BUG-5790-old-ladder-migration-tests-cannot-cross-v183.md) | ✅ | ✅ | old-ladder-migration-tests-cannot-cross-v183 |
| [BUG-5789](bugs/BUG-5789-hook-block-downgraded-by-old-ref-setup.md) | ✅ | ✅ | 停在 BUG-5749 修复前提交上的 worktree 跑 setup，会把全机共用的 git 钩子块降级回不清 GIT_DIR 的旧版 |
| [BUG-5788](bugs/BUG-5788-e5-enrichment-handlers-stored-path.md) | ✅ | ✅ | e5-enrichment-handlers-stored-path |
| [BUG-5787](bugs/BUG-5787-analyze-split-part-many-roots.md) | ✅ | ✅ | 拆分 analyze 的一份带几十条路径：每条路径各编一遍 fushi_lints 插件、各开一个分析驱动，空等二十多分钟后撞 16 GB 上限 |
| [BUG-5786](bugs/BUG-5786-secret-files-tracked.md) | ✅ | ✅ | 烘进包的密钥真值经 skip-worktree 被提交进 develop |
| [BUG-5785](bugs/BUG-5785-b3-e3-video-scan-listall.md) | ✅ | ✅ | E3 视频扫描仍整表 listAll 两次（同名去重 / 搬家识别、指纹补算），成员表按来源替代不了 |
| [BUG-5784](bugs/BUG-5784-b3-e3-audiobook-member-uid.md) | 🚧 | 🚧 | E3 有声书来源成员 media_uid 仍是正文 epub uid，待 I1 落地换成 audiobook_id |
| [BUG-5783](bugs/BUG-5783-injected-script-guard-dataflow-edges.md) | 🚧 | 🚧 | injected-script-guard-dataflow-edges |
| [BUG-5782](bugs/BUG-5782-b3-i1-audiobook-identity-remaining-dual-lookups.md) | ✅ | ✅ | b3-i1-audiobook-identity-remaining-dual-lookups |
| [BUG-5781](bugs/BUG-5781-video-playback-settings-duplicated-in-video-books.md) | ✅ | ✅ | video-playback-settings-duplicated-in-video-books |
| [BUG-5780](bugs/BUG-5780-f5b-state-tables-lost-cross-device-sync.md) | ✅ | ✅ | f5b-state-tables-lost-cross-device-sync |
| [BUG-5779](bugs/BUG-5779-torrent-dht-aggregate-test-depends-on-bootstrap-dns.md) | 🚧 | 🚧 | torrent-dht-aggregate-test-depends-on-bootstrap-dns |
| [BUG-5778](bugs/BUG-5778-fushi-database-subclass-overrides.md) | 🚧 | 🚧 | fushi-database-subclass-overrides |
| [BUG-5777](bugs/BUG-5777-analyze-junction-stale-lint-plugin.md) | ✅ | ✅ | 经 analyze junction 跑的 analyze 可能用别的提交编出的 fushi_lints 插件，lint 结论错 |
| [BUG-5776](bugs/BUG-5776-ffi-error-label-detached-from-lookup.md) | ✅ | ✅ | FFI 报错标签与实际调用的绑定函数分开写，能错配成另一个真实符号 |
| [BUG-5775](bugs/BUG-5775-home-video-uid-refresh-tests-red.md) | 🚧 | 🚧 | home-video-uid-refresh-tests-red |
| [BUG-5774](bugs/BUG-5774-ffi-label-not-exported-native-jobs-red.md) | ✅ | ✅ | FFI 报错标签与期望符号集脱节，develop 上全线原生作业变红 |
| [BUG-5773](bugs/BUG-5773-rule4-catch-via-helper.md) | ✅ | ✅ | native_always 守卫规则 4 看不见经本仓库函数转一手罩住加载入口的兜底 catch |
| [BUG-5772](bugs/BUG-5772-host-test-libs-hash-labels-not-real-exports.md) | ✅ | ✅ | host-test-libs：fushi_compute 校验把哈希绑定的报错标签当成缺失导出（ffc_hash_file / ffc_hash_update） |
| [BUG-5771](bugs/BUG-5771-path-containment-duplicated-outside-book-guard.md) | 🚧 | 🚧 | 守卫范围外仍有多份手写路径包含判定（_isInside / _within / isWithinOrEqual…） |
| [BUG-5770](bugs/BUG-5770-dist-worker-flutter-cache-growth.md) | ✅ | ✅ | dist worker 上 Flutter 的按配置构建缓存只增不减，吃掉十几 GB |
| [BUG-5769](bugs/BUG-5769-wight-mac-worker-low-disk.md) | 🚧 | 🚧 | wight-mac dist worker 空闲磁盘不足，节点长期不健康 |
| [BUG-5768](bugs/BUG-5768-fushi-database-not-final.md) | ✅ | ✅ | fushi-database-not-final |
| [BUG-5767](bugs/BUG-5767-real-wait-return-exit-budget.md) | 🚧 | ✅ | 测试里以 `return` 跳出（或墙钟出口写在循环体里）的预算封顶真实时钟等待，存量 36 个文件 39 处 |
| [BUG-5766](bugs/BUG-5766-regex-capture-dart-source-ledger.md) | 🚧 | ✅ | 源码守卫拿正则捕获 Dart 源码原文（非抠值档）存量 136 个测试文件 244 处 |
| [BUG-5765](bugs/BUG-5765-lints-dynamic-calls-invisible.md) | ✅ | ✅ | lints-dynamic-calls-invisible |
| [BUG-5764](bugs/BUG-5764-source-guard-indexof-body-slices.md) | 🚧 | 🚧 | 源码守卫在原文上 `indexOf` 截方法体再 `contains`，注释掉要求的那一行照样绿 |
| [BUG-5763](bugs/BUG-5763-heavy-dart-test-server-local-pub-flutter-sdk.md) | 🚧 | 🚧 | heavy-dart-test-server-local-pub-flutter-sdk |
| [BUG-5762](bugs/BUG-5762-pref-key-scanner-regex-decls.md) | ✅ | ✅ | 偏好键守卫的 DynamicPrefKeyScanner 仍用正则从 Dart 源码取 String 声明的初值 / 箭头体 |
| [BUG-5761](bugs/BUG-5761-bug-index-concurrent-reindex-windows.md) | 🚧 | 🚧 | 并行 bug.dart new 在 Windows 上偶发读不到 docs/BUGS.md（writeIndex 与另一进程的改名覆盖交错） |
| [BUG-5760](bugs/BUG-5760-non-dart-regex-body-guards.md) | 🚧 | 🚧 | 非 Dart 语料（C++/TS/JS/Rust/Java/pbxproj/CSS）的源码守卫仍用正则从原文抓块体 / 常量初值 |
| [BUG-5759](bugs/BUG-5759-test-fixed-round-real-drains.md) | 🚧 | 🚧 | test/ 下约 100 处按固定轮数排空真实异步再断言（无条件封顶的 drain） |
| [BUG-5758](bugs/BUG-5758-host-repair-legacy-rows-revoked.md) | ✅ | ✅ | host-repair-legacy-rows-revoked |
| [BUG-5757](bugs/BUG-5757-ffi-verify-abi-error-label-literals.md) | ✅ | ✅ | fushi_compute verify_abi.sh 把 NativeCalls 错误标签字面量当成要导出的符号，host-test-libs / server 恒红 |
| [BUG-5756](bugs/BUG-5756-pdf-companion-lookup-no-pause.md) | 🚧 | 🚧 | PDF 阅读器有声书伴读不接「查词时暂停」 |
| [BUG-5755](bugs/BUG-5755-remote-disc-playback-prefs.md) | ✅ | ✅ | 远端光盘起播不读按条目记的音量 / 倍速；各起播入口各抄一段页面偏好读取、各漏一块 |
| [BUG-5754](bugs/BUG-5754-app-icon-custom-support-notifies-during-build.md) | ✅ | ✅ | app-icon-custom-support-notifies-during-build |
| [BUG-5753](bugs/BUG-5753-popup-host-state-key-kind-guard.md) | 🚧 | 🚧 | popup-host-state-key-kind-guard |
| [BUG-5752](bugs/BUG-5752-update-feed-indexes-missing-on-fresh-install.md) | ✅ | ✅ | 新装库没有 `update_feed_entries` 的两条索引，只有从 v102 之前升级上来的库才有 |
| [BUG-5751](bugs/BUG-5751-heavy-analyze-junction-stale-lint-plugin.md) | 🚧 | 🚧 | 本机 analyze 用的 lint 插件 AOT 不随 `packages/fushi_lints` 源码内容重编（经槽位 junction 时还会用到别的 checkout 编的） |
| [BUG-5750](bugs/BUG-5750-reader-body-walkers-bypass-non-body-rule.md) | ✅ | ✅ | 阅读器正文里还有几条文本遍历绕开「哪些文本算正文」的唯一判据：有声书句子标注把 <style> 包进 span、VN 屏内搜索高亮拼进注音 |
| [BUG-5749](bugs/BUG-5749-git-hook-flutter-launcher-corrupts-sdk.md) | ✅ | ✅ | worktree 里 checkout / merge 触发的 git 钩子经 Flutter 启动脚本起 Dart，把共用 SDK 的版本缓存写坏 |
| [BUG-5748](bugs/BUG-5748-boundary-repo-callback-closures.md) | ✅ | ✅ | 边界规则不派生交给本仓库函数、在调用处同步执行的闭包 |
| [BUG-5747](bugs/BUG-5747-host-keyed-stale-writer.md) | ✅ | ✅ | 按 host 记账的写入方拿着旧键整份写回，抹掉归并结果并留下永久孤儿键 |
| [BUG-5746](bugs/BUG-5746-sched-remote-no-measured-peaks.md) | ✅ | ✅ | 远端批次不回报内存峰值、无上限：analyze 在 16 GB Linux 上被 OOM 杀而非按实测记账 |
| [BUG-5745](bugs/BUG-5745-windows-ssh-untrusted-junction.md) | ✅ | ✅ | wight-win 准备 pub get 报不受信任的装入点（errno 448），节点被反复派活 |
| [BUG-5744](bugs/BUG-5744-worker-orphan-test-process.md) | ✅ | ✅ | dist worker 作业子进程不在自己的进程组：结束/取消后留下父进程为 init 的 flutter_tester |
| [BUG-5743](bugs/BUG-5743-server-peer-lease-backend-flip.md) | 🚧 | 🚧 | 服务端借给已配对设备的引擎按启动时落点取后端：auto 落点在重启间翻转后，旧租约所在后端上的远程任务够不着 |
| [BUG-5742](bugs/BUG-5742-reader-coordinates-shift-where-body-has-script-or-style-text.md) | ✅ | ✅ | 「从不渲染的元素（script / style 等）不算正文」收成唯一判据：body 里带这类文字的章节，存量坐标一次性偏移 |
| [BUG-5741](bugs/BUG-5741-sched-remote-no-memory-budget.md) | ✅ | ✅ | dist 远端节点无内存预算：self-linux 上全量 flutter analyze 被 OOM killer 杀（exit 247） |
| [BUG-5740](bugs/BUG-5740-pref-key-forwarder-scan-gap.md) | 🚧 | 🚧 | 偏好键守卫看不见带键形参的转发包装与 containsKey 的字面量键 |
| [BUG-5739](bugs/BUG-5739-reader-dom-coordinates-shift-where-rtc-has-direct-text.md) | 🚧 | 🚧 | 「rtc 不算正文」是一次性口径变更：含 rtc 直接文字的章节里，存量 DOM 坐标会偏移 |
| [BUG-5738](bugs/BUG-5738-galgame-session-duration-cross-reset-split.md) | 🚧 | 🚧 | 跨重置整点的一局游玩时长整局落在结束日、字数按段分两天 |
| [BUG-5737](bugs/BUG-5737-sched-legacy-analyze-compat.md) | ✅ | ✅ | 调度器代数 11 analyze 旧格式兼容层（SchedAnalyzeWork.legacy）待清理 |
| [BUG-5736](bugs/BUG-5736-chapter-char-count-caliber-differs-from-text-map.md) | 🚧 | 🚧 | 章字数 / 目录锚点（章节纯文本口径）与映射表学习单位在跨节点拉丁词处不同 |
| [BUG-5735](bugs/BUG-5735-reader-progress-landing-broadcast-before-outer-commit.md) | 🚧 | 🚧 | 进度仓的落地广播在调用方的外层事务提交前就发出 |
| [BUG-5734](bugs/BUG-5734-valid-regexps-extended-pictographic.md) | 🚧 | 🚧 | fushi_server dictionary_host.dart 的 \p{Extended_Pictographic} 被 valid_regexps 误报 |
| [BUG-5733](bugs/BUG-5733-reader-coordinate-types-stop-at-module-boundaries.md) | 🚧 | 🚧 | 阅读器坐标类型止于页面边界：fragment、选区、歌词位置仍是裸 int |
| [BUG-5732](bugs/BUG-5732-cli-paths-resolved-on-cli-host.md) | 🚧 | 🚧 | cli-paths-resolved-on-cli-host |
| [BUG-5731](bugs/BUG-5731-download-identity-vs-ready-rule.md) | ✅ | ✅ | app 新任务落点身份按精确后端算、就绪判据按投递规则算：选内置但运行库缺失且配了 qB 时两者不一致 |
| [BUG-5730](bugs/BUG-5730-path-rebase-guard-unscanned-table-files.md) | 🚧 | 🚧 | 路径覆盖守卫只扫 tables.dart，另外 7 个表定义文件的路径列从未登记 |
| [BUG-5729](bugs/BUG-5729-manga-continue-reading-unawaited-chapter-error.md) | ✅ | ✅ | 漫画阅读器 fire-and-forget 的选章 / 换章入口漏接错误，章被移出章表时冒未处理异步错误 |
| [BUG-5728](bugs/BUG-5728-open-recovery-ladder-runs-on-migration-time-ioerr.md) | 🚧 | ✅ | 迁移里抛的 IOERR 被当成侧车残留：恢复阶梯在另一个进程正升级的活库上跑 checkpoint + journal_mode=DELETE（可删侧车） |
| [BUG-5727](bugs/BUG-5727-v183-typed-open-refusals-stay-wrapped-in-drift-remote.md) | 🚧 | ✅ | v183 的类型化开库拒绝（正在升级 / 段未实现 / 快照写不下 / 校验失败）到调用方手里仍包在 DriftRemoteException 里，按类型分派接不住 |
| [BUG-5726](bugs/BUG-5726-v183-snapshot-staging-race-between-processes.md) | 🚧 | ✅ | 两个进程同时升级到 v183 时，升级前快照的暂存件被互相删除 / 改名，出现未分类失败或残缺快照 |
| [BUG-5725](bugs/BUG-5725-source-review-mining-draft-device-undetermined.md) | 🚧 | 🚧 | source-review-mining-draft-device-undetermined |
| [BUG-5724](bugs/BUG-5724-typed-throw-receivers-missed.md) | ✅ | ✅ | 抛出点改成类型化异常后，靠 on StateError 接它的接收方静默漏接 |
| [BUG-5723](bugs/BUG-5723-manga-chapter-probe-marks-mihon-in-use.md) | ✅ | ✅ | manga-chapter-probe-marks-mihon-in-use |
| [BUG-5722](bugs/BUG-5722-sync-raw-stamp-compare-remaining.md) | 🚧 | 🚧 | 同步 / DAO 的 LWW 落地处仍有裸比较时间戳的实例，且没有机制阻止再写出来 |
| [BUG-5721](bugs/BUG-5721-backup-merge-progress-not-via-kernel.md) | 🚧 | ✅ | 备份合并的进度类与学习事实段仍是与同步内核并行的一份 SQL |
| [BUG-5720](bugs/BUG-5720-srs-interconnect-binding-not-adopted-on-hostid.md) | ✅ | ✅ | 老 host 学到 hostId 后复习库互联绑定 / 位置键成孤儿 |
| [BUG-5719](bugs/BUG-5719-audiobook-revisions-not-adopted-on-hostid.md) | ✅ | ✅ | 老 host 学到 hostId 后有声书版本记录成孤儿 |
| [BUG-5718](bugs/BUG-5718-hidden-remote-books-not-adopted-on-hostid.md) | ✅ | ✅ | 老 host 学到 hostId 后「仅从本机移除」的远端书重新出现 |
| [BUG-5717](bugs/BUG-5717-legacy-srs-tables-created-for-pre-v117-libraries.md) | 🚧 | 🚧 | v117 之前的库升级时被凭空建出协议 1 的 SRS 表，SRS 存储随即被「先用旧版本搬迁」挡住 |
| [BUG-5716](bugs/BUG-5716-audiobook-delay-poison-stamp.md) | ✅ | 🚧 | 有声书调轴延迟在线同步的推/拉判定裸比较时间戳，毒戳会每轮推送 |
| [BUG-5715](bugs/BUG-5715-sync-empty-collection-pruned.md) | ✅ | ✅ | 合集同步内核表达不了空合集：新建未放内容的合集不会同步到对端 |
| [BUG-5714](bugs/BUG-5714-cross-host-download-job-ops-triplicated.md) | ✅ | ✅ | 下载任务 / 宿主任务能力在 app ctl、服务端 admin、互联 host 各写一份 |
| [BUG-5713](bugs/BUG-5713-mihon-uninstall-clear-data-host-store.md) | ✅ | ✅ | mihon-uninstall-clear-data-host-store |
| [BUG-5712](bugs/BUG-5712-rust-fullwidth-ascii-shift-cross-crate-copies.md) | 🚧 | ✅ | rust-fullwidth-ascii-shift-cross-crate-copies |
| [BUG-5711](bugs/BUG-5711-boundary-runtime-error-stock.md) | ✅ | ✅ | fushi_boundary_failures_are_exceptions 账本存量逐批清零（457 → 0，已全量重盘确认） |
| [BUG-5710](bugs/BUG-5710-implicit-downcast-invisible-to-boundary-guard.md) | 🚧 | 🚧 | 收窄边界守卫看不见没写 as 的隐式下转型（需 strict-casts） |
| [BUG-5709](bugs/BUG-5709-motion-style-objects-ungated.md) | 🚧 | 🚧 | 样式对象（AnimationStyle / ButtonStyle）携带的动画时长没有统一门控，减弱动态效果下菜单 / 弹层 / 按钮状态补间照样播放 |
| [BUG-5708](bugs/BUG-5708-srt-path-heal-only-on-shelf.md) | 🚧 | 🚧 | srt-path-heal-only-on-shelf |
| [BUG-5707](bugs/BUG-5707-remote-music-scan-refetch-unchanged-cue.md) | 🚧 | 🚧 | remote-music-scan-refetch-unchanged-cue |
| [BUG-5706](bugs/BUG-5706-image-chapter-pause-test-wallclock-flake.md) | 🚧 | 🚧 | image-chapter-pause-test-wallclock-flake |
| [BUG-5705](bugs/BUG-5705-srt-listall-read-path-writes.md) | ✅ | ✅ | srt-listall-read-path-writes |
| [BUG-5704](bugs/BUG-5704-server-video-library-maintenance-missing.md) | 🚧 | 🚧 | server-video-library-maintenance-missing |
| [BUG-5703](bugs/BUG-5703-video-library-maintenance-ui-isolate.md) | 🚧 | 🚧 | video-library-maintenance-ui-isolate |
| [BUG-5702](bugs/BUG-5702-video-remote-positions-prefix-scan.md) | 🚧 | 🚧 | video-remote-positions-prefix-scan |
| [BUG-5701](bugs/BUG-5701-video-library-page-derived-map-subscriptions.md) | 🚧 | 🚧 | video-library-page-derived-map-subscriptions |
| [BUG-5700](bugs/BUG-5700-galgame-session-datekey-ignores-reset-hour.md) | ✅ | ✅ | galgame-session-datekey-ignores-reset-hour |
| [BUG-5699](bugs/BUG-5699-galgame-home-kpi-counts-hidden-games.md) | ✅ | ✅ | galgame-home-kpi-counts-hidden-games |
| [BUG-5698](bugs/BUG-5698-cloud-tags-legacy-carriers.md) | 🚧 | 🚧 | 云通道标签三份载体双写双读，旧载体待退役 |
| [BUG-5697](bugs/BUG-5697-sync-kind-register-shape-column.md) | 🚧 | 🚧 | 同步种类描述表没有标注进度类种类的寄存器形态 |
| [BUG-5696](bugs/BUG-5696-model-downloads-outside-model-asset-manager.md) | 🚧 | ✅ | model-downloads-outside-model-asset-manager |
| [BUG-5695](bugs/BUG-5695-popup-host-os-focus-not-reclaimed.md) | 🚧 | 🚧 | 非持焦的查词弹窗宿主页关掉弹窗后，OS 键盘焦点可能留在已隐藏的 WebView |
| [BUG-5694](bugs/BUG-5694-online-source-layer-ops-twin-branches.md) | 🚧 | 🚧 | online-source-layer-ops-twin-branches |
| [BUG-5693](bugs/BUG-5693-pdf-to-manga-orchestration-app-only.md) | 🚧 | 🚧 | pdf-to-manga-orchestration-app-only |
| [BUG-5692](bugs/BUG-5692-torrent-retention-per-tick-full-rederive.md) | ✅ | ✅ | torrent-retention-per-tick-full-rederive |
| [BUG-5691](bugs/BUG-5691-video-recency-profile-bypass.md) | ✅ | ✅ | video-recency-profile-bypass |
| [BUG-5690](bugs/BUG-5690-host-manifest-object-path-dual-track.md) | 🚧 | 🚧 | host-manifest-object-path-dual-track |
| [BUG-5689](bugs/BUG-5689-subtitle-slot-controller-pairs.md) | 🚧 | 🚧 | 字幕主/副两槽的挂载链按「槽 × 后端」成对复制（SubtitleSlotController 未落地） |
| [BUG-5688](bugs/BUG-5688-migration-tests-partial-fixture-guards.md) | 🚧 | 🚧 | 迁移测试手搭局部表，生产迁移台阶反过来为夹具写存在性守卫（v182 的 9 个 _tableExists） |
| [BUG-5687](bugs/BUG-5687-fushi-db-read-pool-unmeasured.md) | 🚧 | 🚧 | fushi.db 只有一条连接，长读（统计聚合、库管家扫描）与 UI 短读、写事务同一条队列排队；读池接不接待实测 |
| [BUG-5686](bugs/BUG-5686-audiobook-image-dwell-into-coordinator.md) | ✅ | ✅ | audiobook-image-dwell-into-coordinator |
| [BUG-5685](bugs/BUG-5685-previous-exit-log-platform-split.md) | 🚧 | 🚧 | previous-exit-log-platform-split |
| [BUG-5684](bugs/BUG-5684-ai-protocol-cli-literal-copies.md) | 🚧 | 🚧 | ai-protocol-cli-literal-copies |
| [BUG-5683](bugs/BUG-5683-server-model-downloads-not-on-model-asset-manager.md) | 🚧 | 🚧 | server-model-downloads-not-on-model-asset-manager |
| [BUG-5682](bugs/BUG-5682-tts-local-installers-not-on-model-asset-manager.md) | 🚧 | 🚧 | tts-local-installers-not-on-model-asset-manager |
| [BUG-5681](bugs/BUG-5681-ffi-core-adoption-remaining.md) | 🚧 | 🚧 | ffi-core-adoption-remaining |
| [BUG-5680](bugs/BUG-5680-fsrs-store-error-kind-at-origin.md) | 🚧 | 🚧 | fsrs-store-error-kind-at-origin |
| [BUG-5679](bugs/BUG-5679-online-source-session-detail-chapters.md) | 🚧 | 🚧 | OnlineSourceSession 未收编详情 / 章节取数与错误归一（ops getWork/addWork/downloadWork 仍按 kind switch，错误仍由各调用方各自归一） |
| [BUG-5678](bugs/BUG-5678-web-browser-page-shell-split.md) | 🚧 | 🚧 | fushi_web_browser_page.dart 3000 行外壳未拆分，actionsChanged / 地址栏焦点仍整壳重建 |
| [BUG-5677](bugs/BUG-5677-mihon-sidecar-per-extension-unload.md) | 🚧 | 🚧 | Mihon 侧车卸载单个扩展仍要整体重启侧车（架构 M3 sidecar-session-state 第②步未做） |
| [BUG-5676](bugs/BUG-5676-legacy-plan-progress-own-poll.md) | ✅ | ✅ | legacy-plan-progress-own-poll |
| [BUG-5675](bugs/BUG-5675-torrent-detail-dialog-own-poll.md) | 🚧 | 🚧 | torrent-detail-dialog-own-poll |
| [BUG-5674](bugs/BUG-5674-sha256-hex-validators-scattered.md) | ✅ | ✅ | sha256-hex-validators-scattered |
| [BUG-5673](bugs/BUG-5673-update-race-not-in-engine-ledger.md) | ✅ | ✅ | update-race-not-in-engine-ledger |
| [BUG-5672](bugs/BUG-5672-manga-js-bridge-untyped.md) | 🚧 | 🚧 | manga-js-bridge-untyped |
| [BUG-5671](bugs/BUG-5671-manga-page-bytes-through-plugin-channel.md) | ✅ | ✅ | manga-page-bytes-through-plugin-channel |
| [BUG-5670](bugs/BUG-5670-dead-platform-channels-no-native.md) | ✅ | ✅ | dead-platform-channels-no-native |
| [BUG-5669](bugs/BUG-5669-platform-channel-method-contract-remaining.md) | 🚧 | 🚧 | platform-channel-method-contract-remaining |
| [BUG-5668](bugs/BUG-5668-manga-ocr-system-rerun-keeps-stale-cache.md) | ✅ | ✅ | 系统 OCR「重新识别」不清旧逐页缓存，中途取消后重开书旧页被当成本轮成果恢复 |
| [BUG-5667](bugs/BUG-5667-app-onnx-plugin-backend-not-ffi.md) | ✅ | ✅ | app 的 ONNX 推理仍走带补丁栈的 MethodChannel 插件，与服务端的 dart:ffi 后端两套并存 |
| [BUG-5666](bugs/BUG-5666-mining-cardsink-split.md) | 🚧 | 🚧 | mining-cardsink-split |
| [BUG-5665](bugs/BUG-5665-native-surface-pointer-focus-handoff-unverified.md) | 🚧 | 🚧 | 原生表面指针手势后的焦点交还仍靠页面逐个 cause 触发，宿主层统一交还未经 Windows 真机核实 |
| [BUG-5664](bugs/BUG-5664-settings-body-pages-dual-declaration.md) | 🚧 | ✅ | settings-body-pages-dual-declaration |
| [BUG-5663](bugs/BUG-5663-updates-banner-ignores-reduced-motion.md) | ✅ | ✅ | 系统开了「减弱动态效果」，首页更新横幅等 23 处动画照样播放 |
| [BUG-5662](bugs/BUG-5662-manga-global-shortcut-shadow-undetected.md) | ✅ | ✅ | 漫画页解析 global 层快捷键，冲突检测却看不见：改键与全局命令撞键时设置页不报冲突 |
| [BUG-5661](bugs/BUG-5661-reader-guard-legacy-engine-path-alias.md) | ✅ | ✅ | 阅读器源码守卫仍按已搬走的 Dart 路径读引擎 JS |
| [BUG-5660](bugs/BUG-5660-audiobook-kind-app-surface.md) | ✅ | ✅ | audiobook-kind-app-surface |
| [BUG-5659](bugs/BUG-5659-drag-playlist-ext-duplicate.md) | ✅ | ✅ | drag-playlist-ext-duplicate |
| [BUG-5658](bugs/BUG-5658-prune-fallback-enumeration-fork.md) | ✅ | ✅ | prune-fallback-enumeration-fork |
| [BUG-5657](bugs/BUG-5657-narrowed-boundary-runtime-errors.md) | ✅ | ✅ | 收窄成 on Exception 的错误边界下游仍有以 Error 抛出的运行期失败 |
| [BUG-5656](bugs/BUG-5656-reader-restore-watchdog-fallback.md) | 🚧 | 🚧 | 恢复看门狗 8s 仍是 JS 永不回报时的兜底，缺「引擎活着却不回执」的根因信号 |
| [BUG-5655](bugs/BUG-5655-reader-position-db-writers-not-unified.md) | ✅ | ✅ | reader_positions 的 DB 层写者（同步 / 互联 / Kavita / 重置 / 导入）各写各的，没有单一进度仓 |
| [BUG-5654](bugs/BUG-5654-reader-settle-window-needs-reanchor-seq.md) | 🚧 | 🚧 | 阅读器 settle 时间窗仍是 250ms 时钟判据，待 G3 信封带 reanchorSeq 后改为序号判据 |
| [BUG-5653](bugs/BUG-5653-video-move-identity-only-in-app-scanner.md) | ✅ | ✅ | 视频搬家身份只在 app 来源扫描一个入口上认，其余入库路径照样另建 X 2 |
| [BUG-5652](bugs/BUG-5652-popup-node-harness-families-outside-pages.md) | 🚧 | 🚧 | test/pages 之外的 popup.js node 测试各自另建 vm 宿主 |
| [BUG-5651](bugs/BUG-5651-atomic-write-rename-denied-by-metadata-probe.md) | ✅ | ✅ | Windows 上原子写的替换撞上目标的元数据探测（existsSync / stat）以「拒绝访问」失败 |
| [BUG-5650](bugs/BUG-5650-curl-preview-audio-reveal-overlap.md) | ✅ | ✅ | 卷页翻页时纸下面露出的是同一页（与上一页叠在一起），有声书播放中出现 |
| [BUG-5649](bugs/BUG-5649-drift-background-isolate-unclosed-leak.md) | 🚧 | 🚧 | drift-background-isolate-unclosed-leak |
| [BUG-5648](bugs/BUG-5648-sched-compat-layer-cleanup.md) | 🚧 | 🚧 | 调度器过渡兼容层（旧 heavy.dart 文件锁）待清理 |
| [BUG-5647](bugs/BUG-5647-disc-member-uid-reuse-bleeds-collections.md) | ✅ | ✅ | 原盘标题 uid 只按文件名派生，删盘后被别的作品复用，旧合集成员串到新盘上 |
| [BUG-5646](bugs/BUG-5646-cli-json-render-not-unified.md) | ✅ | ✅ | CLI --json 结果渲染格式未收成一份 |
| [BUG-5645](bugs/BUG-5645-source-menu-global-busy.md) | ✅ | ✅ | 来源页任一来源扫描时所有来源的移除 / 重命名 / 隐私全部置灰 |
| [BUG-5644](bugs/BUG-5644-shortcut-scope-absent-falls-back-to-defaults.md) | ✅ | ✅ | 快捷键注册表宿主（ShortcutBindingScope）缺席时回落平台默认 / 硬绑键：宿主缺席的问法兼作测试 seam |
| [BUG-5643](bugs/BUG-5643-isolate-envelopes-torrent-aacs.md) | ✅ | ✅ | 内嵌 torrent worker 仍手写错误信封（失败只剩文本），没走 fushi_isolate_reply |
| [BUG-5642](bugs/BUG-5642-web-video-poll-deadline-loops.md) | ✅ | ✅ | 网页播放页等站点状态用「截止时刻 + 定时轮询」：切音轨等 3 秒、制卡导航等 30 秒 |
| [BUG-5641](bugs/BUG-5641-audiobook-two-hold-sets-one-player.md) | 🚧 | 🚧 | 有声书主播放器被两套 PlaybackHoldSet 各自按住：插图停留到点续播会顶掉查词弹窗的暂停 |
| [BUG-5640](bugs/BUG-5640-isolate-error-envelopes-hand-rolled.md) | ✅ | ✅ | 其余 worker isolate 各自手写错误信封（丢类型 / 按标签重建 / 重复实现），没走共享的 fushi_isolate_reply |
| [BUG-5639](bugs/BUG-5639-dist-plan-platform-text-pin.md) | 🚧 | 🚧 | dist 排布器按源码文本判平台：用例文件里出现一次 `Platform.isWindows` 就整个钉到 Windows，逐用例的 `testOn:` 不看 |
| [BUG-5638](bugs/BUG-5638-ui-dbready-gates-as-test-seams.md) | 🚧 | 🚧 | 页面 / 任务区里的 `isDatabaseReady` 门兼作测试 seam（生产代码里的测试退回） |
| [BUG-5637](bugs/BUG-5637-dictrepo-ready-load-state.md) | ✅ | ✅ | 词典仓库「就绪了没有」是没标记的第二个装载状态来源，读成值给默认值 |
| [BUG-5636](bugs/BUG-5636-lookup-hide-capture-hang.md) | 🚧 | ✅ | 游戏制卡抓帧无上限且查词卡隐藏阻塞平台线程 |
| [BUG-5635](bugs/BUG-5635-mobile-native-prebuilt-staleness.md) | 🚧 | 🚧 | mobile-native-prebuilt-staleness |
| [BUG-5634](bugs/BUG-5634-server-data-lock-file-unlink.md) | ✅ | ✅ | fushi_server 数据目录锁绑在锁文件上：POSIX 下锁文件被删后第二个进程能同时打开同一个数据库 |
| [BUG-5633](bugs/BUG-5633-native-load-failure-swallowed-via-local-future-helper.md) | ✅ | ✅ | 原生库加载失败经本文件 Future 转手函数（AppModel.lookup 等）流进兜底 catch 被吞 |
| [BUG-5632](bugs/BUG-5632-galhook-prefs-before-start.md) | 🚧 | 🚧 | galgame 台词浮窗控制器未启动时偏好读写退回默认值 / 静默丢弃 |
| [BUG-5631](bugs/BUG-5631-wavy-seekbar-landing-guess.md) | 🚧 | 🚧 | 共用进度条 FushiWavySeekBar 松手后按位置差 / 时间寿命猜 seek 落地 |
| [BUG-5630](bugs/BUG-5630-audiobook-seek-tracker-migration.md) | ✅ | ✅ | 有声书显式 seek 仍按位置猜落地，未收编进 SeekTracker |
| [BUG-5629](bugs/BUG-5629-music-plugin-ops-listed-without-runtime.md) | ✅ | ✅ | 音乐插件操作在无插件运行时的构建上进了 AI 可用操作清单 |
| [BUG-5628](bugs/BUG-5628-torrent-local-seeder-metadata-stall.md) | ✅ | ✅ | 本地 rig 拿不到元数据：做种端 UDP 被挪走后，重复 connect_peer 撤销 uTP→TCP 回退 |
| [BUG-5627](bugs/BUG-5627-ios-umbrella-check-sigpipe-guard-gap.md) | ✅ | ✅ | iOS 伞形库检查 SIGPIPE 假红（BUG-2804 同一机制重演）：pipefail + `\| grep -q` 守卫只扫 workflow |
| [BUG-5626](bugs/BUG-5626-torrent-upload-gate-swallowed-requests-stall.md) | ✅ | ✅ | 单种子停上传闸静默吞请求：截停期间被 unchoke 的连接，解除后下载卡满一分钟 |
| [BUG-5625](bugs/BUG-5625-linux-home-screen-freeze.md) | ✅ | ✅ | Linux 版启动即卡死（Flutter 3.50.0 Wayland 子表面死锁，上游 3.50.2 已修） |
| [BUG-5624](bugs/BUG-5624-flatpak-portal-hotkeys-ping-access-denied.md) | ✅ | ✅ | Flatpak 版应用外快捷键永远绑不上：GlobalShortcuts portal 的屏障调用 Peer.Ping 被沙箱总线拒（AccessDenied） |
| [BUG-5623](bugs/BUG-5623-global-lookup-popup-design-layer-missing.md) | ✅ | ✅ | global-lookup-popup-design-layer-missing |
| [BUG-5622](bugs/BUG-5622-fsrs-cancel-test-races-fast-optimizer.md) | ✅ | ✅ | ffi_fsrs_engine_test 的跨 isolate 取消用例在快机器上红：优化在取消前就跑完 |
| [BUG-5621](bugs/BUG-5621-suite-inline-media-probe-masks-async-io.md) | ✅ | ✅ | 套件级媒体路径探测默认把 host 的异步判存在换成同步 existsSync，网络盘零同步 IO 测试在 flutter test 下红 |
| [BUG-5620](bugs/BUG-5620-atomic-write-lock-file-deleted-while-opening.md) | ✅ | ✅ | Windows 上原子写的锁文件正被别的进程删掉时，写入与读取以「拒绝访问」失败 |
| [BUG-5619](bugs/BUG-5619-music-visualizer-raster-jank.md) | ✅ | ✅ | music-visualizer-raster-jank |
| [BUG-5618](bugs/BUG-5618-credential-shape-drops-content-keys.md) | ✅ | ✅ | 标识里带 secret / token / password 的书，听书进度与改名不进备份 |
| [BUG-5617](bugs/BUG-5617-srs-review-replay-row-hides-card.md) | ✅ | ✅ | SRS 复习页原生卡面在整条底栏上沿裁切，重播键那一行把释义挡成一大条空白 |
| [BUG-5616](bugs/BUG-5616-op-invoker-required-spread-param.md) | ✅ | ✅ | AI / ops-call 调 video.subtitle.glossary.set 必定 400（必填的 spread 参数永远判缺失） |
| [BUG-5615](bugs/BUG-5615-drift-dev-version-pin-mismatch.md) | ✅ | ✅ | drift_dev 没和钉住的 drift 成对钉版，普通 codegen 生成的 database.g.dart 编不过 |
| [BUG-5614](bugs/BUG-5614-sync-dimension-swallows-cancel-and-auth.md) | ✅ | ✅ | 同步编排各维度把取消与凭据失效吞成维度错误，整轮照常跑完 |
| [BUG-5613](bugs/BUG-5613-storage-page-deletes-manual-covers.md) | ✅ | ✅ | storage-page-deletes-manual-covers |
| [BUG-5612](bugs/BUG-5612-backup-merge-reader-positions-poison-stamp.md) | ✅ | ✅ | 备份合并的 LWW 没有毒戳防护：备份里的未来时间戳永久压住本机真实进度 |
| [BUG-5611](bugs/BUG-5611-music-scrape-http-cache-bypassed.md) | ✅ | ✅ | music-scrape-http-cache-bypassed |
| [BUG-5610](bugs/BUG-5610-audiobook-delay-write-not-atomic.md) | ✅ | ✅ | audiobook-delay-write-not-atomic |
| [BUG-5609](bugs/BUG-5609-texthooker-fold-lines-profile-switch.md) | ✅ | ✅ | texthooker-fold-lines-profile-switch |
| [BUG-5608](bugs/BUG-5608-library-missing-content-reimport-skipped.md) | ✅ | ✅ | 书文件丢了之后重新导入恢复不了：同名判重复只认原来源 |
| [BUG-5607](bugs/BUG-5607-torrent-dht-test-default-timeout.md) | ✅ | ✅ | torrent-dht-test-default-timeout |
| [BUG-5606](bugs/BUG-5606-host-isolate-offload.md) | ✅ | ✅ | 电脑当互联 host，iPhone 连过来同步时电脑界面一卡一卡 |
| [BUG-5605](bugs/BUG-5605-video-network-mount-sync-stat-freeze.md) | ✅ | ✅ | video-network-mount-sync-stat-freeze |
| [BUG-5604](bugs/BUG-5604-initstate-failed-mount-orphan-resources.md) | ✅ | ✅ | State 的 initState 半途抛错后，已挂上的订阅 / 监听 / Timer 成孤儿（全页面通用） |
| [BUG-5603](bugs/BUG-5603-interconnect-client-sync-too-often.md) | ✅ | ✅ | 互联 client 同步过频：切模块 / 每分钟 / 退后台都对 host 跑一轮，电脑 host 持续卡 |
| [BUG-5602](bugs/BUG-5602-video-page-failed-mount-orphan-ref-read.md) | ✅ | ✅ | 视频库页 initState 半途抛错后，后台自动刮削在停用的元素上读 ref |
| [BUG-5601](bugs/BUG-5601-media-server-series-ghost-collections.md) | ✅ | ✅ | media-server-series-ghost-collections |
| [BUG-5600](bugs/BUG-5600-jellyfin-show-in-library-hides-cloud-videos.md) | ✅ | ✅ | 开了 Jellyfin「显示在视频库」后云盘远端视频全部消失 |
| [BUG-5599](bugs/BUG-5599-srs-donation-set-before-mounted.md) | ✅ | ✅ | srs-donation-set-before-mounted |
| [BUG-5598](bugs/BUG-5598-apple-popup-native-material-default-tint.md) | 🚧 | 🚧 | apple-popup-native-material-default-tint |
| [BUG-5597](bugs/BUG-5597-tts-srs-modules-in-max-import-cycle.md) | 🚧 | 🚧 | tts-srs-modules-in-max-import-cycle |
| [BUG-5596](bugs/BUG-5596-video-volume-popover-thumb-offset.md) | ✅ | ✅ | video-volume-popover-thumb-offset |
| [BUG-5595](bugs/BUG-5595-startup-collection-items-full-scan.md) | ✅ | ✅ | 启动后切模块掉帧：合集成员表被反复整表读进 UI isolate |
| [BUG-5594](bugs/BUG-5594-rwkv-int4-long-card-divergence.md) | ✅ | ✅ | RWKV 小模型 int4 卡片 / 笔记状态在超长复习历史上指数发散，之后该卡预测卡死 |
| [BUG-5593](bugs/BUG-5593-tts-studio-voice-picker-no-add.md) | ✅ | ✅ | tts-studio-voice-picker-no-add |
| [BUG-5592](bugs/BUG-5592-music-nav-peek-nsfw-cover-not-blurred.md) | ✅ | ✅ | 侧栏音乐速览卡不模糊 NSFW 专辑封面 |
| [BUG-5591](bugs/BUG-5591-music-shuffle-always-first.md) | ✅ | ✅ | music-shuffle-always-first |
| [BUG-5590](bugs/BUG-5590-srs-donation-status-device-local-mirror.md) | ✅ | ✅ | srs-donation-status-device-local-mirror |
| [BUG-5589](bugs/BUG-5589-music-mv-auto-match-stalls.md) | ✅ | ✅ | 本地 MV 自动匹配停在几首整片音轨上，CD 曲目一首没对过 |
| [BUG-5588](bugs/BUG-5588-notarize-poll-network-blip-drops-submission.md) | ✅ | ✅ | notarize-poll-network-blip-drops-submission |
| [BUG-5587](bugs/BUG-5587-landscape-phone-detail-hero.md) | ✅ | ✅ | 横屏手机：详情页背景带占七成高度，标题与主按钮被挤出首屏 |
| [BUG-5586](bugs/BUG-5586-landscape-phone-chrome.md) | ✅ | ✅ | 横屏手机：外壳按宽取档给了桌面页头 / 展开侧栏，快捷键页工具区挤没列表 |
| [BUG-5585](bugs/BUG-5585-android-migrate-case-collision.md) | ✅ | ✅ | Android 书库移到外部：只差大小写的文件在目标上互相覆盖，校验照过、删源后永久丢失 |
| [BUG-5584](bugs/BUG-5584-feedback-link-push-commits-truncated.md) | ✅ | ✅ | feedback-link-push-commits-truncated |
| [BUG-5583](bugs/BUG-5583-idle-page-continuous-frames.md) | 🚧 | ✅ | 页面静止时仍以接近屏幕刷新率持续出帧（视频库页 / 视频合集页） |
| [BUG-5582](bugs/BUG-5582-route-transition-covered-page-full-replay.md) | ✅ | ✅ | 打开 / 返回二级页（视频合集等）转场掉帧：被盖住的那一页每帧整页重放绘制 |
| [BUG-5581](bugs/BUG-5581-import-cycle-626-donation-subtitle-fill.md) | 🚧 | 🚧 | import-cycle-626-donation-subtitle-fill |
| [BUG-5580](bugs/BUG-5580-manga-epub-raster-spine.md) | ✅ | ✅ | spine 直接引用位图的漫画 EPUB 打不开、导不进（no readable chapters） |
| [BUG-5579](bugs/BUG-5579-debug-manifest-release-page-404.md) | ✅ | ✅ | 调试通道「打开发布页」落到 404：清单发布页按版本印记拼，包其实挂在滚动 release 上 |
| [BUG-5578](bugs/BUG-5578-mdx-v1-key-info-terminator-drift.md) | ✅ | ✅ | MDict 1.2 版 .mdx 导入一律报 `record block info overflow` |
| [BUG-5576](bugs/BUG-5576-flutter-logs-wipes-android-files-root.md) | ✅ | ✅ | flutter_logs 每 3 天冷启动整树删 Android 外部 files 根（外部书库、词典、有声书全没） |
| [BUG-5572](bugs/BUG-5572-srs-kernel-bulk-reads-slow.md) | ✅ | ✅ | SRS 内核批量读慢：笔记 / 实体视图 / 卡历史每条约 3 ms |
| [BUG-5571](bugs/BUG-5571-diag-log-trim-on-every-append-freezes-ui.md) | ✅ | ✅ | diag-log-trim-on-every-append-freezes-ui |
| [BUG-5570](bugs/BUG-5570-library-partial-content-loss-undetected.md) | ✅ | ✅ | 书库内容部分丢失（哨兵还在）启动期毫无告警 |
| [BUG-5569](bugs/BUG-5569-scan-skips-missing-managed-content.md) | ✅ | ✅ | 来源扫描遇到已入库的书不检查受管内容，丢失的解包书目录与有声书音频字幕永远不会从原件重建 |
| [BUG-5568](bugs/BUG-5568-windows-hang-dump-dart-frames-unsymbolizable.md) | ✅ | ✅ | windows-hang-dump-dart-frames-unsymbolizable |
| [BUG-5567](bugs/BUG-5567-overlay-pre-mine-sentence-edit.md) | ✅ | ✅ | overlay-pre-mine-sentence-edit |
| [BUG-5566](bugs/BUG-5566-srs-donation-page-slow-load.md) | 🚧 | ✅ | srs-donation-page-slow-load |
| [BUG-5565](bugs/BUG-5565-bluray-menu-click-after-title-return.md) | 🚧 | 🚧 | 远端蓝光原盘：播完 NCOP 回到「映像特典」子菜单后点 NCED 没反应（Android） |
| [BUG-5564](bugs/BUG-5564-video-extras-ova-sibling-ambiguous.md) | ✅ | ✅ | 发布目录里正片旁并排 OVA 时，SPs 特典（NCOP / NCED / Menu）一个都不挂到正片作品下 |
| [BUG-5563](bugs/BUG-5563-website-linux-download-missing.md) | ✅ | ✅ | 官网下载页没有 Linux，文档仍写「Linux 只能从源码构建」 |
| [BUG-5562](bugs/BUG-5562-dict-missing-files-no-host-restore.md) | ✅ | ✅ | 词典文件丢了之后从互联 host 拉不回来：同步与「下载到本机」只看元数据判「已装」，还会把空目录打成包推出去 |
| [BUG-5561](bugs/BUG-5561-srs-review-dismiss-dict-shortcut.md) | ✅ | ✅ | 复习时「关闭词典」快捷键无效：复习页查词弹窗只认写死的 Esc，「返回上一级」开着弹窗直接退出复习 |
| [BUG-5560](bugs/BUG-5560-dev-console-image-viewer-no-close.md) | ✅ | ✅ | 反馈处理台看截图没有关闭键、列表只有「下一页」 |
| [BUG-5559](bugs/BUG-5559-macos-pair-link-not-routed.md) | ✅ | ✅ | macOS 原生侧没放行 fushi://pair，配对链接到不了 Dart |
| [BUG-5558](bugs/BUG-5558-srs4-migration-stats-owner-diagnostics.md) | ✅ | ✅ | 复习库升级对拍不过（统计归属两侧不同）：报告缺定位根因的诊断，出错时连报告都没有 |
| [BUG-5557](bugs/BUG-5557-srs-donation-preview-ui-isolate-anr.md) | ✅ | ✅ | 安卓牌组页 ANR：复习历史捐赠页的预览在 UI isolate 上整库读笔记修改记录 / 血统 / 日志 |
| [BUG-5556](bugs/BUG-5556-desktop-gamepad-global-commands.md) | ✅ | ✅ | 桌面手柄绑定的全屏 / AI 助手等 global 动作按了没反应 |
| [BUG-5555](bugs/BUG-5555-webtoon-trackpad-native-wheel-animation.md) | ✅ | ✅ | Windows 触控板滑条漫不跟手（慢、滑不动、偶尔反向），鼠标滚轮正常 |
| [BUG-5554](bugs/BUG-5554-ocr-frame-pick-main-window-stays-front.md) | ✅ | ✅ | ocr-frame-pick-main-window-stays-front |
| [BUG-5553](bugs/BUG-5553-review-finished-wake.md) | ✅ | ✅ | 复习做完后几十秒到期的卡不自己出来：完成页只在库变化时重查 |
| [BUG-5552](bugs/BUG-5552-sync-peer-unreachable-mid-run-raw-errors.md) | ✅ | ✅ | sync-peer-unreachable-mid-run-raw-errors |
| [BUG-5551](bugs/BUG-5551-srs-import-media-pseudo-conflict.md) | ✅ | ✅ | srs-import-media-pseudo-conflict |
| [BUG-5550](bugs/BUG-5550-gal-tts-loopback-slice-not-voice-evidence.md) | ✅ | ✅ | galgame 自动朗读「仅无原声的句子」在系统 loopback 会话里一句都不读 |
| [BUG-5549](bugs/BUG-5549-leaderboard-deeplink.md) | ✅ | ✅ | leaderboard-deeplink |
| [BUG-5548](bugs/BUG-5548-apple-sidebar-scope-rebuilds-hidden-library-pages.md) | ✅ | ✅ | Apple 宽窗侧栏外壳切 tab 后紧跟一帧：所有访问过的保活库页（含藏起的）整页重建 |
| [BUG-5547](bugs/BUG-5547-srs-rules7-full-rebuild-killed-loop.md) | ✅ | ✅ | 升级到缓存口径 7 后复习一直在加载：开库整层重建几分钟、切后台被杀就回滚重来 |
| [BUG-5546](bugs/BUG-5546-curator-auto-retries-ai-failures.md) | ✅ | ✅ | AI 库管家默认开、书架每次重载就跑一趟，额度用完还逐个单元问 AI、下一趟再问一遍 |
| [BUG-5545](bugs/BUG-5545-curator-orphan-video-works.md) | ✅ | ✅ | 库管家每趟报 `libraryCurate.works.relations` 外键失败：视频作品 / 刮削快照的 owner 视频已不在库里 |
| [BUG-5544](bugs/BUG-5544-masthead-tabs-hittest.md) | ✅ | ✅ | 页头大字收缩后嵌套标签行 / 工具行点不动 |
| [BUG-5543](bugs/BUG-5543-web-video-subtitles.md) | ✅ | ✅ | web-video-subtitles |
| [BUG-5542](bugs/BUG-5542-popup-srs-mining-read-only.md) | ✅ | ✅ | Android 应用外查词卡（:popup）制卡到 Fushi 复习报 SrsCoreReadOnlyException |
| [BUG-5541](bugs/BUG-5541-popup-favorite-unwired.md) | ✅ | ✅ | Android 应用外查词卡（:popup）点 ☆ 收藏没反应 |
| [BUG-5540](bugs/BUG-5540-music-tags-ext-hint.md) | ✅ | ✅ | music-tags-ext-hint |
| [BUG-5539](bugs/BUG-5539-v182-collection-side-orphans-not-purged.md) | 🚧 | 🚧 | v182-collection-side-orphans-not-purged |
| [BUG-5538](bugs/BUG-5538-curator-ai-blocked-no-auto-recovery.md) | ✅ | ✅ | curator-ai-blocked-no-auto-recovery |
| [BUG-5537](bugs/BUG-5537-i18n-merge-driver-corrupts-flutter-sdk.md) | ✅ | ✅ | i18n-merge-driver-corrupts-flutter-sdk |
| [BUG-5536](bugs/BUG-5536-storage-scan-ui-freeze.md) | ✅ | ✅ | 打开 设置 › 存储 扫描期间整窗冻结（有声书逐文件音频路径在 UI isolate 上 O(n²) 去嵌套） |
| [BUG-5535](bugs/BUG-5535-masthead-icons-title-misaligned.md) | ✅ | ✅ | 页头大字顶栏的返回键、动作图标和页名上下没对齐（二级页收缩后返回键高出一截，库页动作组和页名错开） |
| [BUG-5534](bugs/BUG-5534-feedback-video-diag-missing.md) | ✅ | ✅ | 反馈附带的日志里没有视频性能诊断（上屏 / 丢帧 / 帧耗时） |
| [BUG-5533](bugs/BUG-5533-subtitle-fill-incomplete-download-stalls.md) | 🚧 | 🚧 | 整库补字幕遇到没下完的视频，每集卡到 5 分钟停滞超时才失败 |
| [BUG-5532](bugs/BUG-5532-danmaku-clock-resnap-stutter.md) | ✅ | ✅ | danmaku-clock-resnap-stutter |
| [BUG-5531](bugs/BUG-5531-srs-export-filtered-review-ease-zero.md) | ✅ | ✅ | srs-export-filtered-review-ease-zero |
| [BUG-5530](bugs/BUG-5530-video-move-rebind-keeps-old-source.md) | ✅ | ✅ | 扫描搬家改指不改归属源、不迁路径关联列 |
| [BUG-5529](bugs/BUG-5529-windows-update-launcher-locks-bundled-crt.md) | ✅ | ✅ | Windows 应用内更新卡在「Update did not finish」：msvcp140.dll 被 update launcher 占着换不掉 |
| [BUG-5528](bugs/BUG-5528-bd-subtitle-version-merge.md) | 🚧 | 🚧 | 原盘下载字幕版本对不上时只能整份换 ASR 稿：缺 TV 版 / BD 版逐句合并 |
| [BUG-5527](bugs/BUG-5527-work-network-duplicate-nodes-floating-labels.md) | ✅ | ✅ | 关系网：单视频合集与其唯一那集画成两个重复节点、建议边标签飘离连线、标题截断分不清前後編 |
| [BUG-5526](bugs/BUG-5526-srs-link-retired-root-writer.md) | ✅ | ✅ | 平板复习同步永远不采用电脑的集合：集合目录里退役旧根的写入者被当成成员，关联判成「已关联」 |
| [BUG-5525](bugs/BUG-5525-rwkv-cold-start-full-replay.md) | ✅ | ✅ | RWKV 冷启动逐卡重放全部历史，复习页首开等十几二十秒 |
| [BUG-5524](bugs/BUG-5524-home-apple-collapsed-title-covered.md) | ✅ | ✅ | home-apple-collapsed-title-covered |
| [BUG-5523](bugs/BUG-5523-srs-apple-status-bar-seam.md) | ✅ | ✅ | srs-apple-status-bar-seam |
| [BUG-5522](bugs/BUG-5522-mdx-dict-script-click-looks-up.md) | ✅ | ✅ | MDX 词典自带的词性切换 / 页内跳转点了只会查词 |
| [BUG-5521](bugs/BUG-5521-windows-maximized-startup-teal-flash.md) | ✅ | ✅ | Windows：上次最大化关掉，下次启动先显示几秒青绿色空窗 |
| [BUG-5520](bugs/BUG-5520-sftp-dead-transport-hang.md) | ✅ | ✅ | SSH 传输断开后 SFTP 请求永远挂起：同步卡死、「本地 vs 远端」对比弹窗一直转圈 |
| [BUG-5519](bugs/BUG-5519-pair-schemeless-https-timeout.md) | ✅ | ✅ | 互联手动添加不带 scheme 的地址配对 TLS host 报「对端没在时限内应答」 |
| [BUG-5518](bugs/BUG-5518-ai-review-removal-blocks-readd.md) | ✅ | ✅ | AI 管库拆散 / 挪走的集，用户再「加入媒体库」也归不回合集 |
| [BUG-5517](bugs/BUG-5517-srs-field-ai-no-language-for-new-text.md) | ✅ | ✅ | Card field AI: prompt never says which language new example text is written in |
| [BUG-5516](bugs/BUG-5516-srs-field-ai-sample-loses-target-markup.md) | ✅ | ✅ | Card field AI: field contents lose the target-word bold, gain spaces at tags, and mix furigana readings into the text |
| [BUG-5515](bugs/BUG-5515-windows-installer-tmp-unsigned-smart-app-control.md) | ✅ | ✅ | Windows 安装器在开着「智能应用控制」的机器上报 4551 拒绝启动（Inno 解出的 .tmp 安装程序没签名） |
| [BUG-5514](bugs/BUG-5514-book-fan-covers-clipped-in-tall-block.md) | ✅ | ✅ | book-fan-covers-clipped-in-tall-block |
| [BUG-5513](bugs/BUG-5513-media-link-removal-no-undo.md) | ✅ | ✅ | media-link-removal-no-undo |
| [BUG-5512](bugs/BUG-5512-remote-collection-members-lack-info.md) | ✅ | ✅ | remote-collection-members-lack-info |
| [BUG-5511](bugs/BUG-5511-hero-backdrop-band-collapses-on-rotate.md) | ✅ | ✅ | hero-backdrop-band-collapses-on-rotate |
| [BUG-5510](bugs/BUG-5510-sync-sweep-audiobook-pull-untracked.md) | ✅ | ✅ | 同步 sweep 补拉有声书不进下载任务表、不与手动任务互斥 |
| [BUG-5509](bugs/BUG-5509-interconnect-remote-sidecar-audio-missing.md) | ✅ | ✅ | 互联远端播放 host 的本地视频拿不到外挂音轨 |
| [BUG-5508](bugs/BUG-5508-android-ort-java-heap-oom.md) | ✅ | ✅ | Android 跑 OCR / ASR 时 Java 堆 OOM 连环闪退 |
| [BUG-5507](bugs/BUG-5507-anime-subtitle-cross-site-403.md) | ✅ | ✅ | anime-subtitle-cross-site-403 |
| [BUG-5506](bugs/BUG-5506-video-autopause-skip-pulled-back.md) | ✅ | ✅ | video-autopause-skip-pulled-back |
| [BUG-5505](bugs/BUG-5505-android-preview-audio-steals-focus.md) | ✅ | ✅ | android-preview-audio-steals-focus |
| [BUG-5504](bugs/BUG-5504-music-player-embedded-cover.md) | ✅ | ✅ | music-player-embedded-cover |
| [BUG-5503](bugs/BUG-5503-mine-overwrite-toast-empty-deck-name.md) | ✅ | ✅ | 覆盖已有卡片后提示「卡片已覆盖到『』」，牌组名为空 |
| [BUG-5502](bugs/BUG-5502-srs-conflict-badge-misses-duplicate-groups.md) | ✅ | ✅ | 复习页「同步冲突」角标不数可能重复的笔记组，只有重复组时角标为 0、进去却有冲突 |
| [BUG-5501](bugs/BUG-5501-web-video-no-resume-position.md) | ✅ | ✅ | PC 上 YouTube 不登录就记不住观看进度（网页档只写进度不读） |
| [BUG-5500](bugs/BUG-5500-web-video-youtube-chat-replay-missing.md) | ✅ | ✅ | PC 上 YouTube 直播回放不出「聊天回放」按钮（网页档从不探测） |
| [BUG-5499](bugs/BUG-5499-exit-verdict-ignores-pid-time.md) | ✅ | ✅ | 退出判定不看 pid / 时间，存活进程的厂商告警转储压过真死因 |
| [BUG-5498](bugs/BUG-5498-crash-summary-platform-evidence-truncated.md) | ✅ | ✅ | 崩溃报告正文里会话标记的内存采样挤掉平台证据 |
| [BUG-5497](bugs/BUG-5497-mac-ips-exception-reason-dropped.md) | ✅ | ✅ | macOS .ips 摘要丢掉 ObjC 异常原因与抛出处的栈 |
| [BUG-5496](bugs/BUG-5496-gal-thread-memory-restore-no-retry-after-select-failure.md) | ✅ | ✅ | Galgame 记忆的文本线程一次选择失败后本会话不再恢复 |
| [BUG-5495](bugs/BUG-5495-manga-window-ready-waits-page-images.md) | ✅ | ✅ | 漫画窗口文档就绪要等首屏页图取完，Android 上翻页被导航锁挡住 |
| [BUG-5494](bugs/BUG-5494-android-screen-ocr-dart-engine-no-block.md) | ✅ | ✅ | Android 应用外截屏识字走本机模型 / Google Lens 时查词不跨 OCR 折行 |
| [BUG-5493](bugs/BUG-5493-devconsole-sample-file-404.md) | ✅ | ✅ | 网页处理台样本文件下载 404 |
| [BUG-5492](bugs/BUG-5492-android-external-library-wiped.md) | ✅ | ✅ | Android 外部书库被整树删掉，书与词典全没了 |
| [BUG-5491](bugs/BUG-5491-rwkv-armv7-portable-fma-slow.md) | 🚧 | 🚧 | armeabi-v7a 与无 FMA 的老 x86 上 RWKV 回放走软件 FMA，比向量路径慢约 4–5 倍 |
| [BUG-5490](bugs/BUG-5490-data-location-diag-not-retained.md) | ✅ | ✅ | 数据位置诊断只在内存且被普通诊断挤掉 |
| [BUG-5489](bugs/BUG-5489-dict-files-missing-silent.md) | ✅ | ✅ | 词典文件缺失时界面静默只显示无释义 |
| [BUG-5488](bugs/BUG-5488-rwkv-cross-platform-nondeterminism.md) | ✅ | ✅ | RWKV 同一复习日志在电脑与手机上回放出的 R 不同，到期数差一张（73 vs 72） |
| [BUG-5487](bugs/BUG-5487-music-plugin-switch-cover-pixi-slow.md) | ✅ | ✅ | music-plugin-switch-cover-pixi-slow |
| [BUG-5486](bugs/BUG-5486-engine-long-word-exceeds-scan-length.md) | 🚧 | 🚧 | 超过扫描长度的英文单词查不到（characteristically 等） |
| [BUG-5485](bugs/BUG-5485-ext-scan-window-truncates-long-words.md) | ✅ | ✅ | 浏览器扩展取词上限 12 截断长英文词，procrastination 不出弹窗 |
| [BUG-5484](bugs/BUG-5484-surface-pro-34-first-frame-never.md) | 🚧 | 🚧 | Surface Pro 7+（Intel Iris Xe）上 3.4 启动卡在首帧之前：Dart 等一个永不完成的 Future（根因待新取证） |
| [BUG-5483](bugs/BUG-5483-windows-startup-hidden-zombie.md) | ✅ | ✅ | Windows 升级 3.4 后进程常驻后台、主窗永远不显示，再点图标无反应 |
| [BUG-5482](bugs/BUG-5482-srs-rwkv-startup-due-fallback.md) | ✅ | ✅ | srs-rwkv-startup-due-fallback |
| [BUG-5481](bugs/BUG-5481-subdeck-steps-not-inherited.md) | ✅ | ✅ | Anki 导入的子牌组带着旧步长，父牌组改 RWKV 后按 Again 仍进重学 |
| [BUG-5480](bugs/BUG-5480-organizer-contradicts-server-series.md) | ✅ | ✅ | AI 整理把媒体服务器同一部剧的集从自己的合集移空、又塞进另一部剧的合集 |
| [BUG-5479](bugs/BUG-5479-video-header-double-refresh.md) | ✅ | ✅ | 视频库页头点「刷新」后并排出现两颗刷新钮 |
| [BUG-5478](bugs/BUG-5478-ai-history-under-masthead.md) | ✅ | ✅ | AI 操作记录页首个会话头与前几行被页头大字盖住 |
| [BUG-5477](bugs/BUG-5477-media-server-library-metadata-missing.md) | ✅ | ✅ | 从媒体服务器加入媒体库的剧没有资料：库里合集详情页只有封面与「资料待补」，看过的集也显示未看 |
| [BUG-5476](bugs/BUG-5476-srs-gen4-migration-event-order.md) | ✅ | ✅ | 复习库升级后 Anki 复习副本选取改变到期日、间隔与统计，导致核对撤回 |
| [BUG-5475](bugs/BUG-5475-local-player-sidecar-audio-not-loaded.md) | ✅ | ✅ | 本机播放器不加载本地视频旁的外挂音轨 |
| [BUG-5474](bugs/BUG-5474-download-organizer-strands-sidecars.md) | ✅ | ✅ | 下载整理只搬视频，发布自带的外挂字幕/外挂音轨留在原地 |
| [BUG-5473](bugs/BUG-5473-mangabaka-scrape-drops-description.md) | ✅ | ✅ | MangaBaka book scrape drops the description, year, rating and genres |
| [BUG-5472](bugs/BUG-5472-cupertino-scroll-edge-status-bar-seam.md) | ✅ | ✅ | cupertino-scroll-edge-status-bar-seam |
| [BUG-5471](bugs/BUG-5471-cupertino-header-actions-hidden-not-overflow.md) | ✅ | ✅ | cupertino-header-actions-hidden-not-overflow |
| [BUG-5470](bugs/BUG-5470-srs-browse-inspector-field-ai-missing.md) | ✅ | ✅ | 浏览页检查器的字段编辑器没有字段 AI 键 |
| [BUG-5469](bugs/BUG-5469-tts-cast-reasoning-output-limit.md) | ✅ | ✅ | tts-cast-reasoning-output-limit |
| [BUG-5468](bugs/BUG-5468-ai-reasoning-effort-unsupported-model.md) | ✅ | ✅ | ai-reasoning-effort-unsupported-model |
| [BUG-5467](bugs/BUG-5467-tts-cast-local-model-timeout.md) | ✅ | ✅ | tts-cast-local-model-timeout |
| [BUG-5466](bugs/BUG-5466-tts-cast-unclosed-json-array.md) | ✅ | ✅ | tts-cast-unclosed-json-array |
| [BUG-5465](bugs/BUG-5465-video-subtitle-autoload-hardcoded-ja.md) | ✅ | ✅ | 视频打开时自动挑字幕写死日语：sidecar 只认日语后缀，内封轨不看语言取第一条文本轨，繁 / 简中文不分 |
| [BUG-5464](bugs/BUG-5464-video-subtitle-episode-inherit.md) | ✅ | ✅ | 合集里上一集选的字幕（内封轨 / sidecar / 关闭）下一集不继承，每集都得重选 |
| [BUG-5463](bugs/BUG-5463-same-work-remote-collection-empty.md) | ✅ | ✅ | 「同一作品」打开只在 Jellyfin 上有集的动画合集显示「合集为空」 |
| [BUG-5462](bugs/BUG-5462-deleted-collection-links-dangling.md) | ✅ | ✅ | 删掉的视频合集在作品图谱里留下「不在库中」的死连接 |
| [BUG-5461](bugs/BUG-5461-organize-undo-collection-identity.md) | ✅ | ✅ | 撤销整理器移空 / 合并掉的合集后，合集换了新 id，挂在旧 id 上的作品图谱连接、标签、刮削资料全丢 |
| [BUG-5460](bugs/BUG-5460-sync-missing-book-content.md) | ✅ | ✅ | 书目还在而正文丢失时同步无法补回原书 |
| [BUG-5459](bugs/BUG-5459-srs-upgrade-anki-destination-unconfirmed.md) | 🚧 | 🚧 | 更新后网页制卡写到 Anki，制卡去向疑似改变 |
| [BUG-5458](bugs/BUG-5458-srs-sync-already-bound-collection-candidate.md) | ✅ | ✅ | 复习同步冲突把本机其他资料库已绑定的集合列为可采用 |
| [BUG-5457](bugs/BUG-5457-media-link-dangling-collection.md) | ✅ | ✅ | 删合集 / 游戏后「同一作品」留下标题是一串 id 的未入库死卡，灰卡背后还垫着一块灰板 |
| [BUG-5456](bugs/BUG-5456-android-migrate-target-content-conflict.md) | ✅ | ✅ | Android 移动书库：目标里同路径不同内容的文件被当成中断残留整树删掉 |
| [BUG-5455](bugs/BUG-5455-opensubtitles-moviehash-negative-http400.md) | ✅ | ✅ | 字幕面板「字幕搜索失败（HTTP 400）」：OpenSubtitles movie hash 拼出负号，日志里没有任何线索 |
| [BUG-5454](bugs/BUG-5454-stats-overview-srs-not-migrated.md) | ✅ | ✅ | stats-overview-srs-not-migrated |
| [BUG-5453](bugs/BUG-5453-tracking-backoff-overflow-hot-loop.md) | ✅ | ✅ | tracking-backoff-overflow-hot-loop |
| [BUG-5452](bugs/BUG-5452-music-mv-release-extras-unreachable.md) | ✅ | ✅ | 本地 MV 自动匹配找不到同一发布里被整理走的 NCOP/NCED/PV |
| [BUG-5451](bugs/BUG-5451-download-release-audio-not-in-music.md) | ✅ | ✅ | 下载入库的发布里随附的 CD/OST 进不了音乐库 |
| [BUG-5450](bugs/BUG-5450-android-library-layout-anchor-lost.md) | ✅ | ✅ | Android 书库对账只探当前配置的内部根，布局 / 容器锚点被冲掉后永不自愈 |
| [BUG-5449](bugs/BUG-5449-background-writers-seal-and-interrupt.md) | ✅ | ✅ | background-writers-seal-and-interrupt |
| [BUG-5448](bugs/BUG-5448-lumiere-font-switch-jank.md) | ✅ | ✅ | 绘光切字体卡顿、自定义字体加载完不重画 |
| [BUG-5447](bugs/BUG-5447-lumiere-glyph-atlas-blurry.md) | ✅ | ✅ | 绘光大字发虚 |
| [BUG-5446](bugs/BUG-5446-hanabi-visualizer-gpu-cost.md) | ✅ | ✅ | 花火歌词动画 GPU 占用超高 |
| [BUG-5445](bugs/BUG-5445-media-server-add-row-dead-when-services-off.md) | ✅ | ✅ | 媒体服务器列表「去设置添加服务器」在线服务模块关着时点了没反应 |
| [BUG-5444](bugs/BUG-5444-home-edit-jiggle-semantics-saturates-ui.md) | ✅ | ✅ | Cupertino 首页编辑态主线程被占满（「一进编辑首页就卡死」） |
| [BUG-5424](bugs/BUG-5424-lyrics-illustration-viewer-right-click.md) | ✅ | ✅ | lyrics-illustration-viewer-right-click |
| [BUG-5423](bugs/BUG-5423-combo-srs-library-import-cycle.md) | ✅ | ✅ | combo-srs-library-import-cycle |
| [BUG-5422](bugs/BUG-5422-video-cover-backfill-watch-in-initstate.md) | ✅ | ✅ | video-cover-backfill-watch-in-initstate |
| [BUG-5421](bugs/BUG-5421-web-video-page-screenshot-noop.md) | 🚧 | 🚧 | 内置网页播放器页（WebVideoFushiPage）按 S / Shift+S 截图、识别画面文字静默无反应 |
| [BUG-5420](bugs/BUG-5420-web-video-page-arrow-seek-noop.md) | ✅ | ✅ | 网页视频露出站点控件后 Flutter 持焦时左右键快退快进没反应 |
| [BUG-5419](bugs/BUG-5419-web-video-builtin-no-subtitle-generate.md) | ✅ | ✅ | Windows 上 YouTube 默认的内置网页播放器页没有「生成字幕」入口，在线视频转录不了 |
| [BUG-5418](bugs/BUG-5418-video-one-shot-import-extras-unbound.md) | ✅ | ✅ | 「导入文件夹（仅此一次）」导入的发布组目录，SPs / Menus 特典在系列墙上各自成卡 |
| [BUG-5417](bugs/BUG-5417-web-video-screenshot-shortcut-noop.md) | ✅ | ✅ | 网页档（YouTube 等站点视频）按 S 截图 / PageUp·PageDown 换章没反应 |
| [BUG-5416](bugs/BUG-5416-seamless-promote-anchor-lost-skips-chapter.md) | ✅ | ✅ | 连续模式无缝衔接：章节交界慢拖时一下跳过整章（晋升时视口锚点落在被移除的宿主上，不补偿） |
| [BUG-5414](bugs/BUG-5414-browser-page-fullscreen-caption-buttons.md) | ✅ | ✅ | browser-page-fullscreen-caption-buttons |
| [BUG-5413](bugs/BUG-5413-android-engine-destroy-native-callback-abort.md) | ✅ | ✅ | Android 引擎被销毁、进程留在后台时，原生线程回调已删的 NativeCallable，VM abort 整个进程 |
| [BUG-5412](bugs/BUG-5412-media-server-nested-root-backdrop.md) | ✅ | ✅ | 视频库「媒体服务器」分区：Apple 设计下白底遮住壁纸，Material 下缩放闪动 |
| [BUG-5411](bugs/BUG-5411-youtube-chat-replay-probe-isolate-capture.md) | ✅ | ✅ | youtube-chat-replay-probe-isolate-capture |
| [BUG-5410](bugs/BUG-5410-dict-manager-profile-subtitle-capsule.md) | ✅ | ✅ | dict-manager-profile-subtitle-capsule |
| [BUG-5409](bugs/BUG-5409-deck-settings-masthead-two-pane-flicker.md) | ✅ | ✅ | 牌组设置页宽窗滚动时页头在大字和小字之间来回切换 |
| [BUG-5408](bugs/BUG-5408-lyrics-illustration-undecodable-image.md) | ✅ | ✅ | 歌词模式插图把文件头认不出的图（加扰 PNG / SVG）当插图，大图浏览显示坏图 |
| [BUG-5406](bugs/BUG-5406-backdrop-image-text-frost.md) | ✅ | ✅ | backdrop-image-text-frost |
| [BUG-5405](bugs/BUG-5405-gal-overlay-background-mine-failure-invisible.md) | ✅ | ✅ | gal 查词卡后台写卡失败在全屏游戏里看不到，再点 ✓ 一直说「还在写入」 |
| [BUG-5404](bugs/BUG-5404-gal-write-abort-reported-as-capture-failed.md) | ✅ | ✅ | gal 写卡阶段被引擎中止时提示说成窗口截图失败 |
| [BUG-5403](bugs/BUG-5403-lyrics-display-sheet-stale-on-track-change.md) | ✅ | ✅ | 歌词显示面板开着时切歌置灰状态不刷新 |
| [BUG-5402](bugs/BUG-5402-media-server-favorite-jump-dead-end.md) | ✅ | ✅ | 媒体服务器直接串流（未入库）的收藏句在收藏夹点了没反应 |
| [BUG-5401](bugs/BUG-5401-anilist-cover-search-novels-only.md) | ✅ | ✅ | anilist-cover-search-novels-only |
| [BUG-5400](bugs/BUG-5400-series-key-split-volume-parts.md) | ✅ | ✅ | series-key-split-volume-parts |
| [BUG-5399](bugs/BUG-5399-series-key-digit-name-dash-title.md) | ✅ | ✅ | series-key-digit-name-dash-title |
| [BUG-5398](bugs/BUG-5398-book-art-bangumi-bilingual-title.md) | ✅ | ✅ | 双语书名（罗马字 + 日文）的系列永远拿不到 Bangumi 候选 |
| [BUG-5397](bugs/BUG-5397-book-art-banner-gc-locked-file.md) | ✅ | ✅ | 孤儿横幅删不掉时整个清除中断 |
| [BUG-5396](bugs/BUG-5396-collection-art-scrape-uid-members.md) | ✅ | ✅ | 合集「获取各卷封面与横幅」对按 uid 存的成员一本都认不出 |
| [BUG-5395](bugs/BUG-5395-mangabaka-search-volume-suffix.md) | ✅ | ✅ | mangabaka-search-volume-suffix |
| [BUG-5394](bugs/BUG-5394-srs-close-blocks-ui-thread-anr.md) | ✅ | ✅ | 关复习库在 UI 线程等在途命令，Android 主线程 ANR |
| [BUG-5393](bugs/BUG-5393-merged-user-collection-resurrected-by-sync.md) | ✅ | ✅ | 用户合集被合并掉后，下一次合集同步按对端旧副本原样重建 |
| [BUG-5392](bugs/BUG-5392-backup-merge-source-id-cross-db.md) | ✅ | ✅ | 备份合并导入把书 / 视频的 source_id（备份库来源自增 id）原样搬进本机，挂到不相干的来源上 |
| [BUG-5391](bugs/BUG-5391-bluray-episodic-disc-bonus-takes-episode-number.md) | ✅ | ✅ | bluray-episodic-disc-bonus-takes-episode-number |
| [BUG-5390](bugs/BUG-5390-curator-book-scrape-no-author-marked-done.md) | ✅ | ✅ | 库管家认对了只缺作者的漫画却写不进作者（Bangumi 候选不带作者），还把这些卷标成做完、从待确认里消失 |
| [BUG-5389](bugs/BUG-5389-update-install-ui-freeze-rm-getlist.md) | ✅ | ✅ | 更新下载完成后交给安装器前窗口「未响应」：Restart Manager 查询在主 isolate 同步跑 |
| [BUG-5388](bugs/BUG-5388-windows-silent-process-vanish.md) | 🚧 | 🚧 | Windows 阅读中进程无声消失：无 dump、无 WER、无 exitReason |
| [BUG-5387](bugs/BUG-5387-restore-quiesce-media-background-writers.md) | ✅ | ✅ | restore-quiesce-media-background-writers |
| [BUG-5386](bugs/BUG-5386-gal-lookup-mine-blocks-until-card-written.md) | ✅ | ✅ | 游戏内查词制卡要等写卡结束（约 10 秒）才能挖下一句 |
| [BUG-5385](bugs/BUG-5385-lyrics-illustration-viewer-stale-reached.md) | ✅ | ✅ | 有声书插图大图浏览打开期间新走过的插图看不到（只列已听到的、且不随播放刷新） |
| [BUG-5384](bugs/BUG-5384-manga-ocr-page-identity.md) | ✅ | ✅ | manga-ocr-page-identity |
| [BUG-5383](bugs/BUG-5383-develop-import-cycle-627.md) | ✅ | ✅ | develop import 环守卫红：最大环 627 > 上限 623 |
| [BUG-5382](bugs/BUG-5382-develop-rename-guard-hibikiaggregate.md) | ✅ | ✅ | develop 旧代号守卫红：书级变更闸门另抄了一份聚合快照后缀表（含 `.hibikiaggregate`） |
| [BUG-5381](bugs/BUG-5381-home-today-time-line-clipped.md) | ✅ | ✅ | home-today-time-line-clipped |
| [BUG-5380](bugs/BUG-5380-popup-source-strip-cross-line-sentence.md) | ✅ | ✅ | popup-source-strip-cross-line-sentence |
| [BUG-5379](bugs/BUG-5379-mangabaka-volume-cover-pop-type.md) | ✅ | ✅ | mangabaka-volume-cover-pop-type |
| [BUG-5378](bugs/BUG-5378-nav-peek-book-progress-ignores-completed.md) | ✅ | ✅ | 导航速览里已读完的书写成 0%，同一本书各卡百分比不一致 |
| [BUG-5377](bugs/BUG-5377-dist-mac-orphan-flutter-tester.md) | 🚧 | 🚧 | dist 在 macOS worker 上跑完测试后留下孤儿 flutter_tester 进程 |
| [BUG-5376](bugs/BUG-5376-android-shared-prefs-multiprocess-clobber.md) | 🚧 | 🚧 | Android 多进程下 SharedPreferences 会被别的进程的旧副本整份覆盖 |
| [BUG-5375](bugs/BUG-5375-android-library-anchor-clobbered-links-lost.md) | ✅ | ✅ | Android 更新后书库全部失去链接（书库位置锚点被别的进程冲掉 + 沙箱重基不经磁盘核实） |
| [BUG-5374](bugs/BUG-5374-windows-dart-silent-black-window.md) | 🚧 | ✅ | Windows 缩窗后主窗口黑屏冻结，平台线程空闲而 Dart 不回应，旧看门狗量不到 |
| [BUG-5373](bugs/BUG-5373-tracking-series-merge-declined-pref-not-device-local.md) | ✅ | ✅ | 系列「不合并」偏好存本机合集 id 却随备份 / 设置同步出境 |
| [BUG-5372](bugs/BUG-5372-tracking-series-attention-n-plus-one.md) | ✅ | ✅ | 追踪页加载时系列合并候选 / 系列待处理卷逐条查库（N+1） |
| [BUG-5371](bugs/BUG-5371-anidb-tag-tree-backtick.md) | ✅ | ✅ | anidb-tag-tree-backtick |
| [BUG-5370](bugs/BUG-5370-page-backdrop-image-lost-after-ios-update.md) | ✅ | ✅ | page-backdrop-image-lost-after-ios-update |
| [BUG-5369](bugs/BUG-5369-lyric-visualizer-style-desc-truncated.md) | ✅ | ✅ | lyric-visualizer-style-desc-truncated |
| [BUG-5368](bugs/BUG-5368-sync-peer-offline-sweep-failure.md) | ✅ | ✅ | sync-peer-offline-sweep-failure |
| [BUG-5367](bugs/BUG-5367-music-visualizer-tap-exits.md) | ✅ | ✅ | 全屏歌词动画单击任意位置就退出 |
| [BUG-5366](bugs/BUG-5366-curator-book-scrape-ignores-series-playlists.md) | ✅ | ✅ | 库管家补刮只认 collection 型合集、系列（playlist）各卷按卷名查而认不出 |
| [BUG-5365](bugs/BUG-5365-library-agent-review-full-loop.md) | ✅ | ✅ | AI 助手自动全库复查把整库灌进一场对话爆上下文、失败不记进度无限重跑 |
| [BUG-5364](bugs/BUG-5364-manga-popup-forwarded-keys-block-scroll.md) | ✅ | ✅ | manga-popup-forwarded-keys-block-scroll |
| [BUG-5363](bugs/BUG-5363-srs-visible-sounds-zero-opacity-animation.md) | ✅ | ✅ | 整面卡面：关键帧 opacity 始终为 0 的动画被当淡入，隐藏发音进自动播放 |
| [BUG-5362](bugs/BUG-5362-overlay-handoff-reading-mismatch.md) | ✅ | ✅ | 覆盖窗转交高级制卡：同表记异读音时定位到错词条 |
| [BUG-5361](bugs/BUG-5361-overlay-handoff-stale-locate-reply.md) | ✅ | ✅ | 覆盖窗转交高级制卡：定位往返途中手动查别的词，旧回包仍开对话框 |
| [BUG-5360](bugs/BUG-5360-jimaku-mixed-numbering-server-fallback.md) | ✅ | ✅ | Jimaku 混合编号：本地集号命中挡住服务端按集回退，要的语言 / 版本整个漏掉 |
| [BUG-5359](bugs/BUG-5359-sync-compare-chaptered-manga-apply-throws.md) | ✅ | ✅ | 对比弹窗「应用」章节式互联漫画时书级进度抛 ArgumentError，并短路有声书断点 |
| [BUG-5358](bugs/BUG-5358-interconnect-manga-volume-progress-landing-not-atomic.md) | ✅ | ✅ | 单卷互联漫画同步落地书级 / 章级分两次写，夹着翻页时章级退回 host 旧页 |
| [BUG-5357](bugs/BUG-5357-manga-novel-arrow-direction-parity.md) | ✅ | ✅ | 小说与漫画左右翻页方向判据不一致 |
| [BUG-5356](bugs/BUG-5356-bluray-playall-episode-axis-anchors.md) | ✅ | ✅ | 原盘「全部播放」按集换库身份后，时间锚点仍在整条播放列表时间轴上 |
| [BUG-5355](bugs/BUG-5355-music-visualizer-top-band-and-picker-clip.md) | ✅ | ✅ | music-visualizer-top-band-and-picker-clip |
| [BUG-5354](bugs/BUG-5354-video-extras-subfolder-not-attached.md) | ✅ | ✅ | video-extras-subfolder-not-attached |
| [BUG-5353](bugs/BUG-5353-srs-web-face-autoplay-visibility-race.md) | ✅ | ✅ | srs-web-face-autoplay-visibility-race |
| [BUG-5352](bugs/BUG-5352-interconnect-manga-progress-key-mismatch.md) | ✅ | ✅ | interconnect-manga-progress-key-mismatch |
| [BUG-5351](bugs/BUG-5351-manga-double-tap-zoom-flash-offset.md) | ✅ | ✅ | 漫画双击放大 / 缩回落定后黑屏闪一帧，缩回最后一帧位置跳动 |
| [BUG-5350](bugs/BUG-5350-android-330-java-crash-mihon.md) | ✅ | ✅ | Android 用 Mihon 在线源时闪退：扩展抛 Error（LinkageError 等）漏过宿主拦截器，经 OkHttp 异步线程重抛带崩进程 |
| [BUG-5349](bugs/BUG-5349-manga-speed-popover-full-height.md) | ✅ | ✅ | 漫画播放条倍速 / 音量弹层撑满屏高 |
| [BUG-5348](bugs/BUG-5348-music-mv-backdrop-toggle-off.md) | ✅ | ✅ | 歌词页开着时关掉「有 MV 时背景放 MV」，MV 照放不停 |
| [BUG-5347](bugs/BUG-5347-overlay-card-advanced-mining-sentence.md) | ✅ | ✅ | 应用外查词覆盖窗没有高级制卡入口，抓取上下文的前后句接不上 |
| [BUG-5340](bugs/BUG-5340-manga-audio-ui-line-edit-hijacks-drama-registration.md) | ✅ | ✅ | 登记的是广播剧 / 动画音轨时，app 内单句补回 / 保留候选会把登记悄悄换回合成成品 |
| [BUG-5338](bugs/BUG-5338-music-visualizer-gpu-fromimage-commit-leak.md) | ✅ | ✅ | music-visualizer-gpu-fromimage-commit-leak |
| [BUG-5337](bugs/BUG-5337-manga-audio-package-import-busy.md) | ✅ | ✅ | manga-audio-package-import-busy |
| [BUG-5336](bugs/BUG-5336-music-peek-remote-now-playing.md) | ✅ | ✅ | 音乐速览：播放服务器 / 插件 / Apple Music 曲目时「继续」为空 |
| [BUG-5335](bugs/BUG-5335-games-peek-running-game.md) | ✅ | ✅ | 游戏速览「继续」不认正在运行的游戏 |
| [BUG-5334](bugs/BUG-5334-games-peek-hide-nsfw.md) | ✅ | ✅ | 游戏速览无视「隐藏成人向」偏好 |
| [BUG-5333](bugs/BUG-5333-downloads-peek-sources.md) | ✅ | ✅ | 下载速览只看视频任务：漫画 / 转录 / 直链 / 旧番剧 / 远端 / 互联任务都不在 |
| [BUG-5332](bugs/BUG-5332-book-peek-continue-mismatch.md) | ✅ | ✅ | 书 / 漫画的侧栏速览、库页「继续阅读」、首页「继续」三处给出三个不同的续读项 |
| [BUG-5331](bugs/BUG-5331-home-peek-continue-mismatch.md) | ✅ | ✅ | 侧栏「首页」悬停速览与首页「继续」区不是同一份：缺远端书 / 服务器条目，游戏不按合集折叠 |
| [BUG-5330](bugs/BUG-5330-video-peek-continue-mismatch.md) | ✅ | ✅ | 侧栏视频速览说「还没有可继续的」，同屏视频首页却有「☁ 下一集 · 第 1 集」 |
| [BUG-5312](bugs/BUG-5312-bluray-menu-playall-phantom-row.md) | ✅ | ✅ | 原盘菜单「全部播放」凭空多出一集整卷行，加密剧集盘各集没有封面 |
| [BUG-5311](bugs/BUG-5311-music-disc-art-cold-start-cache.md) | ✅ | ✅ | music-disc-art-cold-start-cache |
| [BUG-5310](bugs/BUG-5310-overlay-card-selection-hotkey-nested-lookup.md) | ✅ | ✅ | 应用外查词卡片里选中文字再按查词热键，卡片收起后在鼠标处重弹原词，不做嵌套查词 |
| [BUG-5309](bugs/BUG-5309-collection-volume-sort-bonus-first.md) | ✅ | ✅ | 合集「按卷号」排序把『』开头的特典册排到第 1 卷前面 |
| [BUG-5308](bugs/BUG-5308-manga-read-aloud-highlight-not-rotated.md) | ✅ | ✅ | manga-read-aloud-highlight-not-rotated |
| [BUG-5307](bugs/BUG-5307-imusic-offline-download.md) | ✅ | ✅ | 互联音乐库：把 host 曲目下载到本机离线听（design-imusic-q12） |
| [BUG-5306](bugs/BUG-5306-imusic-remote-mv-rematch.md) | ✅ | ✅ | 互联音乐库：客户端请 host 重新匹配 / 手动绑定 MV（design-imusic-q9） |
| [BUG-5305](bugs/BUG-5305-imusic-host-transcode.md) | ✅ | ✅ | 互联音乐库：客户端设码率上限时 host 转码（design-imusic-q6） |
| [BUG-5304](bugs/BUG-5304-imusic-disc-cdda-share.md) | ✅ | ✅ | 互联音乐库：光盘标题与 CDDA 曲目共享（design-imusic-q5） |
| [BUG-5303](bugs/BUG-5303-imusic-relay-network-source.md) | ✅ | ✅ | 互联音乐库：host 网络来源曲目经 host 中继（design-imusic-q4） |
| [BUG-5302](bugs/BUG-5302-imusic-mv-remote-client.md) | ✅ | ✅ | 互联音乐库：客户端歌词页 / 卡拉 OK 页放 host 的 MV（依赖 #4249） |
| [BUG-5301](bugs/BUG-5301-imusic-server-scan-packaging.md) | 🚧 | 🚧 | 互联音乐库第 3 期：服务端扫描音乐与随包 fushi_music |
| [BUG-5300](bugs/BUG-5300-imusic-engine-read-layer.md) | ✅ | ✅ | 互联音乐库第 1 期余项：歌词本地层与封面选取搬进引擎 |
| [BUG-5299](bugs/BUG-5299-game-ocr-mode-phase3.md) | 🚧 | ✅ | OCR 游戏模式第三期：持续截窗直出框内像素、OCR 行的游戏内嵌查词 |
| [BUG-5298](bugs/BUG-5298-imusic-legacy-library-modules.md) | 🚧 | 🚧 | 互联老库类迁入统一模块层（design-imusic-q0） |
| [BUG-5297](bugs/BUG-5297-listening-preset-unrecognized-layout.md) | ✅ | ✅ | 新加的「听力」模板一打开就报「区块以外的代码被改过」，复习走 WebView 卡面 |
| [BUG-5296](bugs/BUG-5296-gen4-duplicate-log-representative.md) | ✅ | ✅ | gen4 迁移对拍：重复日志在协议 3 停在先到的副本上、新代取最小操作号，两份副本任何一处不同都整份撤回 |
| [BUG-5295](bugs/BUG-5295-gen4-register-winners-note-source-deleted.md) | ✅ | ✅ | gen4 迁移对拍：笔记 `source` / `deleted` 寄存器两侧胜者不同（协议 3 多出 1049 条活着的修改记录），整份撤回 |
| [BUG-5294](bugs/BUG-5294-gen4-parity-secondary-profile-builtins-missing.md) | ✅ | ✅ | gen4 迁移对拍：第二个 profile 的三个加盐内置实体协议 3 一侧哪儿都没有，`entities` 判新代多出、整份撤回 |
| [BUG-5293](bugs/BUG-5293-music-replaygain-over-12db-rejected.md) | ✅ | ✅ | ReplayGain 超过 +12 dB 的曲目按 0 dB 播 |
| [BUG-5292](bugs/BUG-5292-song-asr-download-refetches-recognizer.md) | ✅ | ✅ | 歌曲字幕补分离模型时按推荐变体重下整套识别模型 |
| [BUG-5291](bugs/BUG-5291-music-play-source-host-slash.md) | ✅ | ✅ | music-play-source-host-slash |
| [BUG-5290](bugs/BUG-5290-music-history-server-credentials.md) | ✅ | ✅ | music-history-server-credentials |
| [BUG-5289](bugs/BUG-5289-music-lyric-coverage-sync.md) | 🚧 | 🚧 | 音乐歌词「已计句子」并集不跨设备同步 |
| [BUG-5288](bugs/BUG-5288-media-server-grid-stale-watched.md) | ✅ | ✅ | 媒体服务器网格 / 首页在标记未看后仍显示旧的已看状态 |
| [BUG-5287](bugs/BUG-5287-book-art-scrape-ignores-edition-language.md) | ✅ | ✅ | Cover scraping uses Japanese MangaBaka covers for non-Japanese editions |
| [BUG-5286](bugs/BUG-5286-series-grouper-merges-language-editions.md) | ✅ | ✅ | Book series grouper merges same-title editions in different languages into one collection |
| [BUG-5285](bugs/BUG-5285-legacy-disc-stream-rows-not-converted.md) | ✅ | ✅ | 修复前逐个入库的蓝光流文件行（00000.m2ts）一直留在视频库，不会换成原盘合集 |
| [BUG-5284](bugs/BUG-5284-media-title-crc-suffix-not-cleaned.md) | ✅ | ✅ | media-title-crc-suffix-not-cleaned |
| [BUG-5283](bugs/BUG-5283-book-game-pending-identity-invisible.md) | ✅ | ✅ | book-game-pending-identity-invisible |
| [BUG-5282](bugs/BUG-5282-ai-identity-candidate-type-mislabeled.md) | ✅ | ✅ | AI 识别作品时候选类型被标成本地搜索类型，正确候选被压低置信度不采用 |
| [BUG-5281](bugs/BUG-5281-anidb-same-name-character-credit-fk-failure.md) | ✅ | ✅ | 同一声优配两个同名角色时写角色外部 id 撞外键，整部作品刮削失败 |
| [BUG-5280](bugs/BUG-5280-disc-stream-files-counted-as-pending-works.md) | ✅ | ✅ | 逐个入库的原盘流文件（BDMV/STREAM/*.m2ts）被当成作品，挂满「待确认身份」 |
| [BUG-5279](bugs/BUG-5279-continuous-subtitle-bounce.md) | ✅ | ✅ | 连续对白字幕交接时一句贴基线、下一句被抬高，上下跳动 |
| [BUG-5278](bugs/BUG-5278-reader-auto-read-misses-popup-webview.md) | ✅ | ✅ | 阅读器等页面的查词自动发音从未走弹窗 `<audio>`，第一次要等一会 |
| [BUG-5277](bugs/BUG-5277-interconnect-manga-page-id-download-transition.md) | ✅ | ✅ | 互联漫画读到一半 host 下完这章：页身份由源端身份变成文件身份，取页 409、对端整章重下 |
| [BUG-5276](bugs/BUG-5276-settings-reset-pinned-default.md) | ✅ | ✅ | 「恢复本页默认」删不掉与默认同值的显式选择，跟别的设置走的行恢复后反被钉死 |
| [BUG-5275](bugs/BUG-5275-profile-delete-silent-when-srs-unopenable.md) | ✅ | ✅ | 复习库打不开（升级失败等）时删 Profile 点了没反应 |
| [BUG-5274](bugs/BUG-5274-srs-apkg-reimport-moves-cards-to-new-deck.md) | ✅ | ✅ | 重导新版 apkg 把已有卡整批挪进新建的同源牌组，删掉新牌组连带删光旧牌组的卡和笔记 |
| [BUG-5273](bugs/BUG-5273-mihon-desugar-kotlin-abi.md) | ✅ | ✅ | Mihon / Aniyomi 扩展调宿主 kotlin-stdlib 等 java.time 签名 NoSuchMethodError（minSdk 24 脱糖改写成 j$.time） |
| [BUG-5272](bugs/BUG-5272-jitendex-redirect-not-followed.md) | ✅ | ✅ | jitendex-redirect-not-followed |
| [BUG-5271](bugs/BUG-5271-manga-audio-name-reading-phase3.md) | ✅ | ✅ | 漫画有声人名读法第三期：AI 抄原页振假名 / 查官方资料记出处；同一写法按角色区分读音 |
| [BUG-5270](bugs/BUG-5270-webview-wgc-worker-occluded-join-hang.md) | ✅ | ✅ | 显示器关着时关掉带 WebView 的页面，Windows app 整个卡死（WGC 取帧线程 join 不回） |
| [BUG-5269](bugs/BUG-5269-srs4-parity-unverified-card-stats.md) | ✅ | ✅ | srs4-parity-unverified-card-stats |
| [BUG-5268](bugs/BUG-5268-windows-display-off-black-screen.md) | 🚧 | 🚧 | windows-display-off-black-screen |
| [BUG-5267](bugs/BUG-5267-gen4-parity-cross-profile-entities.md) | ✅ | ✅ | gen4 迁移对拍：同库另一个 profile 占走了 `srs_entities` 行的实体，`entities` 判新代多出、整份撤回 |
| [BUG-5266](bugs/BUG-5266-manga-audio-no-volume-control.md) | ✅ | ✅ | manga-audio-no-volume-control |
| [BUG-5265](bugs/BUG-5265-manga-audio-previous-replays-current.md) | ✅ | ✅ | manga-audio-previous-replays-current |
| [BUG-5264](bugs/BUG-5264-srs-trusted-clock-carried-offset.md) | ✅ | ✅ | SRS 可信时钟把「可信时间 − 墙钟」偏移带到下一个进程，改过系统时间后「今天」一直多 1 天 |
| [BUG-5263](bugs/BUG-5263-import-dialog-pops-page-above.md) | ✅ | ✅ | import-dialog-pops-page-above |
| [BUG-5262](bugs/BUG-5262-interconnect-offline-log-noise.md) | ✅ | ✅ | interconnect-offline-log-noise |
| [BUG-5261](bugs/BUG-5261-interconnect-profile-403-english-reason.md) | ✅ | ✅ | interconnect-profile-403-english-reason |
| [BUG-5260](bugs/BUG-5260-video-menu-cm-extra-filename.md) | ✅ | ✅ | video-menu-cm-extra-filename |
| [BUG-5259](bugs/BUG-5259-music-continue-card-no-player-page.md) | ✅ | ✅ | music-continue-card-no-player-page |
| [BUG-5258](bugs/BUG-5258-status-monitor-overlay-section-last.md) | ✅ | ✅ | status-monitor-overlay-section-last |
| [BUG-5257](bugs/BUG-5257-retheme-drops-shell-theme.md) | ✅ | ✅ | retheme-drops-shell-theme |
| [BUG-5256](bugs/BUG-5256-glass-settings-sidebar-scroll-black-band.md) | ✅ | ✅ | glass-settings-sidebar-scroll-black-band |
| [BUG-5255](bugs/BUG-5255-kanji-card-labels-never-localized.md) | 🚧 | 🚧 | kanji-card-labels-never-localized |
| [BUG-5254](bugs/BUG-5254-windows-apple-music-headless-webview-muted.md) | ✅ | ✅ | Windows Apple Music 网页桥完全无声（无头 WebView2 被一刀切静音） |
| [BUG-5253](bugs/BUG-5253-cover-block-sliver-scroll-rebuild.md) | ✅ | ✅ | 色块布局 sliver 每个滚动帧重建视口内全部卡片（媒体库页滚动卡顿） |
| [BUG-5252](bugs/BUG-5252-home-cover-block-logo-size-class.md) | ✅ | ✅ | home-cover-block-logo-size-class |
| [BUG-5251](bugs/BUG-5251-bluray-volume-wrapper-dir-split-collections.md) | ✅ | ✅ | bluray-volume-wrapper-dir-split-collections |
| [BUG-5250](bugs/BUG-5250-srs-gen4-migration-stale-legacy-results.md) | ✅ | ✅ | gen4 迁移对拍：协议 3 一侧旧日志的结果被第一版协议 3 的重放改写过，卡与统计整片判不同、回滚 |
| [BUG-5249](bugs/BUG-5249-manga-audio-not-read-line-still-plays.md) | ✅ | ✅ | manga-audio-not-read-line-still-plays |
| [BUG-5248](bugs/BUG-5248-manga-audio-batch-cancel-overwrites-live.md) | ✅ | ✅ | manga-audio-batch-cancel-overwrites-live |
| [BUG-5247](bugs/BUG-5247-manga-audio-local-rebind-rollback-deletes-live.md) | ✅ | ✅ | manga-audio-local-rebind-rollback-deletes-live |
| [BUG-5246](bugs/BUG-5246-dist-shader-warning-false-red.md) | ✅ | ✅ | Flutter 3.50 的着色器警告让 dist 把绿批次判红（「no done event」） |
| [BUG-5245](bugs/BUG-5245-music-media-session-blur-toggle-stale-art.md) | ✅ | ✅ | 暂停时切换「模糊 NSFW 封面」，锁屏 / 媒体卡不更新，仍显示原图 |
| [BUG-5244](bugs/BUG-5244-music-dlsite-library-cancel-cached.md) | ✅ | ✅ | DLsite 整库识别取消后，缓存命中的专辑仍继续下载主图、写封面和 NSFW |
| [BUG-5243](bugs/BUG-5243-music-dlsite-adult-mark-race.md) | ✅ | ✅ | DLsite 整库识别的 R-18 自动标记与并发取消有空档，取消可被盖回 NSFW |
| [BUG-5242](bugs/BUG-5242-wait-slice-chain-wait-limit.md) | ✅ | ✅ | subagent_wait_slice：链式命令里一条 heavy 自带 --wait-max-min，其余 heavy 都拿不到默认时限 |
| [BUG-5241](bugs/BUG-5241-gal-track-refresh-guard-reads-comments.md) | ✅ | ✅ | 音轨刷新定时器守卫从注释里也能找到 cancel，行为测试看不到存活的定时器 |
| [BUG-5240](bugs/BUG-5240-chrome-tag-guard-misses-node-runtime-probe.md) | ✅ | ✅ | Chrome 标签守卫漏掉 `NodeTestRuntime.probe(needsChrome: true)`，7 个 SRS 卡面套件可被派到无 Chrome 机器 |
| [BUG-5239](bugs/BUG-5239-heavy-wait-prediction-ignores-light-holders.md) | ✅ | ✅ | heavy.dart 排队预测不计轻槽持有者的内存，误判「等不完」提前 exit 75 |
| [BUG-5238](bugs/BUG-5238-manga-download-ledger-duplicate-key-ambiguity.md) | ✅ | ✅ | 章下载续跑账本只记已落地页：共享页地址的旧页被当成新页表里的另一页复用 |
| [BUG-5237](bugs/BUG-5237-interconnect-manga-page-fetch-identity.md) | ✅ | ✅ | 互联漫画按页序取图不核页身份：host 重解析出换了页的页表后端出另一页 |
| [BUG-5236](bugs/BUG-5236-srs-gen4-restore-sort-key-single-copy.md) | ✅ | ✅ | gen4 时间线恢复比同层前身先后时只看胜出 dot 的一份副本，与缓存层的钳位证据不同（HBK-AUDIT-204） |
| [BUG-5235](bugs/BUG-5235-srs-gen4-cache-rules-not-bumped-for-layer-inheritance.md) | ✅ | ✅ | gen4 缓存推导口径没随 BUG-5190 升级：已物化的新代库原地重开留着按卡 ID 序继承的卡片标志（HBK-AUDIT-203） |
| [BUG-5234](bugs/BUG-5234-srs-icon-lookup-link-as-illustration.md) | ✅ | ✅ | 复习卡面上带图标的相对查词链接被认成词典插图，点了不再查词 |
| [BUG-5233](bugs/BUG-5233-lapis-backfill-preview-retains-text.md) | ✅ | ✅ | 旧 Lapis 补迁预演把每条待补字段的全文攒在迁移页里 |
| [BUG-5232](bugs/BUG-5232-legacy-writer-media-case-fold.md) | ✅ | ✅ | v3.0.x 写入者目录的媒体只差大小写时被当成没人引用删掉 |
| [BUG-5231](bugs/BUG-5231-update-check-reveal-other-channel-download.md) | ✅ | ✅ | 手动检查更新先唤回任意在途下载：stable 下载在途时，调试版面板按 debug 查被 stable 浮层截走 |
| [BUG-5230](bugs/BUG-5230-ios-inbox-prefix-stem-cross-subtitle.md) | ✅ | ✅ | iOS 收件箱搬入根上文件：stem 互为前缀时放行交叉配对，较短 stem 的视频选上别人的日语字幕 |
| [BUG-5229](bugs/BUG-5229-popup-trim-preview-double-source.md) | ✅ | ✅ | 「调整句子音频」试听在解码期间换范围再试听会同时响两段，停止只停后一段 |
| [BUG-5228](bugs/BUG-5228-reading-stats-month-goal-week-facts.md) | ✅ | ✅ | 阅读统计页字数环回退到月目标时只读本周数据，漏掉本月更早的字数 |
| [BUG-5227](bugs/BUG-5227-popup-trim-offset-page-global.md) | ✅ | ✅ | 应用外查词卡「调整句子音频」的裁剪偏移是页面全局，并发的普通制卡也带上裁剪 |
| [BUG-5226](bugs/BUG-5226-pdf-progressive-search-unloaded-pages.md) | ✅ | ✅ | PDF 逐步加载时搜索 / 查词 / 有声书高亮把未加载的页当成空白页 |
| [BUG-5225](bugs/BUG-5225-sync-bytes-asset-cap-unenforced.md) | ✅ | ✅ | 同步字节资产 256 MiB 读取上限在 OneDrive / Dropbox / SFTP / FTP / 本机目录上没生效 |
| [BUG-5224](bugs/BUG-5224-stream-video-push-deleted-during-host-get.md) | ✅ | ✅ | 互联流媒体书：等 host 清单期间本机删掉的仍被注册给 host |
| [BUG-5223](bugs/BUG-5223-browser-ext-popup-scan-delay-stale-timer.md) | ✅ | ✅ | 浏览器扩展弹窗内延迟扫词：关窗 / 换设置后排着的扫描照样触发 |
| [BUG-5222](bugs/BUG-5222-manga-audio-start-outlives-reader.md) | ✅ | ✅ | 漫画阅读器起播成品音频期间退出，迟到的加载留下没人接管的会话（可能顶掉别的书） |
| [BUG-5221](bugs/BUG-5221-word-sweep-first-visible-unfiltered.md) | ✅ | ✅ | 只查日文时整句扫词卡在屏首英文段落，同屏日文扫不到 |
| [BUG-5220](bugs/BUG-5220-manga-audio-undo-clobbers-line-edits.md) | ✅ | ✅ | 漫画有声「换音」类操作撤销时整句放回旧稿，抹掉之后独立改的停顿 / 说话人 / 念的文字 |
| [BUG-5219](bugs/BUG-5219-lyrics-word-sweep-input-dispatch.md) | ✅ | ✅ | 有声书歌词视图里整句扫词键 / 鼠标侧键失效（键桥漏动作、非 Windows 鼠标回调只认跳句） |
| [BUG-5218](bugs/BUG-5218-lyrics-sleeve-disc-group-tilt.md) | ✅ | ✅ | lyrics-sleeve-disc-group-tilt |
| [BUG-5217](bugs/BUG-5217-music-sources-switch-away-notify.md) | ✅ | ✅ | music-sources-switch-away-notify |
| [BUG-5216](bugs/BUG-5216-manga-ruby-reading-ignored-in-tts.md) | ✅ | ✅ | manga-ruby-reading-ignored-in-tts |
| [BUG-5214](bugs/BUG-5214-srs4-migration-failure-reason-kernel.md) | ✅ | ✅ | 复习库升级失败页：失败原因由 Dart 另读报告判、与内核不一致，三种中止都说成没通过核对 |
| [BUG-5212](bugs/BUG-5212-resume-missing-host-torrent.md) | ✅ | ✅ | resume-missing-host-torrent |
| [BUG-5211](bugs/BUG-5211-srs-template-save-pop-discard.md) | ✅ | ✅ | 卡片模板保存在途时按返回误报「放弃修改」，途中再改的被记成已保存 |
| [BUG-5210](bugs/BUG-5210-srs4-migration-report-unreachable.md) | ✅ | ✅ | 复习库升级没过核对：报告手机上拿不到，恢复页同时说两种失败 |
| [BUG-5209](bugs/BUG-5209-srs-default-deck-deleted-via-ancestor.md) | ✅ | ✅ | 浏览牌组空断言：默认牌组随祖先牌组被删，树里缺默认牌组 |
| [BUG-5208](bugs/BUG-5208-apple-dark-tier-drops-shell-theme.md) | ✅ | ✅ | Apple 深色档与书内查词弹窗重建主题时丢掉用户外壳样式 |
| [BUG-5207](bugs/BUG-5207-ankidroid-kuma3-fork-package.md) | ✅ | ✅ | 装了改版 AnkiDroid（kuma3 Anki）时设置里一直显示「未安装 AnkiDroid」、权限框也不弹 |
| [BUG-5206](bugs/BUG-5206-home-edit-exit-button-double-click-restore.md) | ✅ | ✅ | 首页编辑态页头「恢复默认」接住连点「编辑首页」的第二下，布局被换回默认 |
| [BUG-5205](bugs/BUG-5205-tooltip-ticker-error-filter-hides-leaks.md) | ✅ | ✅ | main.dart 吞 RawTooltip ticker 错误的过滤会藏掉真实 ticker 泄漏断言 |
| [BUG-5204](bugs/BUG-5204-dart314-aot-deferred-final-switch-capture.md) | ✅ | ✅ | Dart 3.14.0 AOT 编译推迟 final + switch 赋值 + 闭包捕获时崩溃（全平台 release 红） |
| [BUG-5203](bugs/BUG-5203-home-activity-rows-main-isolate-merge.md) | ✅ | ✅ | 首页活动流 `StatFacts.activityRows` 在读方 isolate 上把全部段映射 + 排序 |
| [BUG-5202](bugs/BUG-5202-remote-download-register-cover-delete-flake-windows.md) | 🚧 | 🚧 | 远端下载登记测试在 Windows 上间歇红：删除被占用的封面文件失败 |
| [BUG-5201](bugs/BUG-5201-drift-row-mapping-on-ui-isolate.md) | 🚧 | 🚧 | drift 行映射（`$Table.map`）仍在 UI isolate 上，大库查询回来逐行构造数据类卡帧 |
| [BUG-5200](bugs/BUG-5200-windows-video-frames-wait-main-thread.md) | ✅ | ✅ | Windows 视频每一帧都要等主线程，主线程一忙就被下一帧覆盖丢掉（平移镜头一卡一卡） |
| [BUG-5199](bugs/BUG-5199-media-lock-desktop-system-auth.md) | 🚧 | 🚧 | 上锁作品：Windows / Linux 没有系统验证（只有口令） |
| [BUG-5198](bugs/BUG-5198-media-lock-remaining-consumers.md) | 🚧 | 🚧 | 上锁作品：剩余列出作品标题的次要消费端未接 MediaVisibility |
| [BUG-5197](bugs/BUG-5197-video-collection-scroll-tab-switch-jank.md) | ✅ | ✅ | 视频合集滚动逐帧离屏重烘、切页派生数据每次 build 全量重算（合集滚动与切页卡顿） |
| [BUG-5196](bugs/BUG-5196-mine-notice-refetch-audio-action.md) | 🚧 | 🚧 | mine-notice-refetch-audio-action |
| [BUG-5195](bugs/BUG-5195-mine-notice-chrome-placement.md) | ✅ | ✅ | mine-notice-chrome-placement |
| [BUG-5194](bugs/BUG-5194-encrypted-archive-mokuro-layer.md) | 🚧 | 🚧 | 加密 CBZ / CB7 / CBR 导入丢掉 `.mokuro` 文字层 |
| [BUG-5193](bugs/BUG-5193-home-today-main-goal-filtered-by-swipe-scope.md) | ✅ | ✅ | 首页「今日」格选了周 / 月主目标却显示第一条每日目标 |
| [BUG-5192](bugs/BUG-5192-video-highlight-utf16-as-runes.md) | 🚧 | 🚧 | 视频字幕查词高亮把 UTF-16 匹配长度当码点折算 |
| [BUG-5191](bugs/BUG-5191-manga-audio-ctl-write-races-render-job.md) | ✅ | ✅ | 漫画有声控制通道写操作与整卷生成任务之间没有互斥，期间排上的任务会盖掉改动 |
| [BUG-5190](bugs/BUG-5190-srs-gen4-migration-card-row-parity.md) | ✅ | ✅ | gen4 迁移对拍：同一张卡的行只差继承来的卡片标志，整体回滚（多前身按卡 ID 排先后） |
| [BUG-5189](bugs/BUG-5189-shortcut-inline-record-esc-pops-page.md) | ✅ | ✅ | shortcut-inline-record-esc-pops-page |
| [BUG-5188](bugs/BUG-5188-manga-audio-line-swap-resets-position.md) | ✅ | ✅ | manga-audio-line-swap-resets-position |
| [BUG-5187](bugs/BUG-5187-settings-storage-page-open-jank.md) | ✅ | ✅ | 打开 设置 › 存储 时卡顿（书 / 视频清单整行读大列拷回 UI isolate） |
| [BUG-5186](bugs/BUG-5186-webview2-composition-proxy-eats-desktop-clicks-when-minimized.md) | ✅ | ✅ | 主窗最小化 / 藏托盘后桌面中央点击被吞（composition 档 WebView2 代理窗仍可命中） |
| [BUG-5185](bugs/BUG-5185-windows-exit-loader-deadlock.md) | ✅ | ✅ | Windows 退出时 LdrShutdownProcess 卸载 DLL 死锁：进程变僵尸占着单实例互斥量，之后无法再启动 |
| [BUG-5184](bugs/BUG-5184-external-popup-source-overflow.md) | ✅ | ✅ | 应用内外查词长原文无法完整浏览并挤占释义 |
| [BUG-5183](bugs/BUG-5183-coloros-permission-app-op-kill-misreported.md) | ✅ | ✅ | ColorOS 改应用权限时系统按 uid 结束进程，下次启动误报「意外退出」 |
| [BUG-5182](bugs/BUG-5182-srs-card-source-jump-duplicate.md) | ✅ | ✅ | 复习卡「回到出处」入口重复（媒体胶囊 + 例句旁 ↩） |
| [BUG-5181](bugs/BUG-5181-srs-defs-illustration-huge-and-untappable.md) | ✅ | ✅ | 复习卡释义里的词典插图巨大且点不开 |
| [BUG-5180](bugs/BUG-5180-manga-audio-session-cover-missing.md) | ✅ | ✅ | 阅读器起播有声漫画不带封面，首页迷你播放条只有兜底图标 |
| [BUG-5179](bugs/BUG-5179-manga-floating-chrome-scroll-hide.md) | ✅ | ✅ | 漫画悬浮底栏：切到条漫一滚动就再也点不出底栏 |
| [BUG-5178](bugs/BUG-5178-manga-audio-lookup-exit-keys-highlight.md) | ✅ | ✅ | 有声漫画：查词不及时暂停、退出不停、键盘不接管、高亮不恢复 |
| [BUG-5177](bugs/BUG-5177-video-pause-ocr-tap-wrong-line.md) | 🚧 | ✅ | 视频暂停 OCR 点「中」查词串却从上一行「@utaskyat」的 u 开始 |
| [BUG-5176](bugs/BUG-5176-lapis-migration-oom.md) | ✅ | ✅ | iPad 旧 Lapis 迁移页 load / migrate 整批物化笔记，Dart 堆 Out of Memory 后闪退 |
| [BUG-5175](bugs/BUG-5175-popup-scan-delay-ignored.md) | ✅ | ✅ | 浏览器扩展词典弹窗内悬停扫词不认扫描延迟（侧栏 / 嵌套弹窗连触发键也不认） |
| [BUG-5174](bugs/BUG-5174-tag-chip-mouse-drag-scrolls-long-press-reorders.md) | ✅ | ✅ | 标签 chip 上鼠标按住拖只能重排、不能横滚标签条（鼠标也应长按才重排） |
| [BUG-5173](bugs/BUG-5173-shelf-continue-card-no-menu.md) | ✅ | ✅ | 书架「继续阅读」卡右键 / 长按没有任何菜单 |
| [BUG-5172](bugs/BUG-5172-feedback-detail-paste-shot.md) | ✅ | ✅ | 反馈详情页追加截图只能选相册，没有「粘贴图片」与 Ctrl+V |
| [BUG-5171](bugs/BUG-5171-organize-history-under-masthead.md) | ✅ | ✅ | 整理记录页首个分组头与第一行被页头大字盖住 |
| [BUG-5170](bugs/BUG-5170-rwkv-now-due-vs-queue-count.md) | ✅ | ✅ | 复习首页「RWKV 此刻」的「Due now 7」与牌组头部「19 due」对不上 |
| [BUG-5169](bugs/BUG-5169-gdrive-client-already-closed.md) | ✅ | ✅ | Google Drive 同步 / 比较数据全部报「Client is already closed」 |
| [BUG-5168](bugs/BUG-5168-update-download-hidden-overlay-unreachable.md) | ✅ | ✅ | update-download-hidden-overlay-unreachable |
| [BUG-5167](bugs/BUG-5167-music-backdrop-pixi-default.md) | ✅ | ✅ | music-backdrop-pixi-default |
| [BUG-5166](bugs/BUG-5166-api29-background-kill-misreported-foreground.md) | ✅ | ✅ | Android 10 进程退到后台后被系统回收（死前已收到 UI_HIDDEN），下次启动误报前台闪退 |
| [BUG-5165](bugs/BUG-5165-dht-nodes-multi-endpoint-overwrite.md) | ✅ | ✅ | 双栈 / 多网卡下 DHT 节点数被后到的实例覆盖，误报「DHT 一直连不上任何节点」 |
| [BUG-5164](bugs/BUG-5164-music-split-album-partial-album-artist.md) | ✅ | ✅ | 同一张 CD 只有部分曲目写了专辑艺人，被拆成两张专辑 |
| [BUG-5163](bugs/BUG-5163-cuda-context-held-after-asr.md) | ✅ | ✅ | ASR/TTS 校对用过 CUDA 后进程常驻约 180 MiB 显存与约 850 MiB 私有提交 |
| [BUG-5162](bugs/BUG-5162-download-card-completed-live-snapshot-tear.md) | ✅ | ✅ | 已完成任务卡片：色调/速度/操作读 DB lifecycle，状态文案/进度读引擎实时快照，引擎回退时显示「完成色 + 下载中 4%」 |
| [BUG-5161](bugs/BUG-5161-torrent-resume-offline-save-path-zeroes-progress.md) | ✅ | ✅ | 重启时 save_path 暂不可达：fast-resume 被拒后在空路径全检得 0 片，周期快照把全 0 位图写回 .resume，路径恢复后永久跳过校验从 0% 重下 |
| [BUG-5160](bugs/BUG-5160-server-torrent-upload-off-ignored.md) | ✅ | ✅ | 无头服务端内置 BT：上传关不住、下载被队列卡住、会话设置不可配 |
| [BUG-5159](bugs/BUG-5159-aggregate-cloud-snapshot-json-codec-on-caller.md) | ✅ | ✅ | aggregate-cloud-snapshot-json-codec-on-caller |
| [BUG-5158](bugs/BUG-5158-torrent-resume-save-alert-queue-overflow.md) | ✅ | ✅ | torrent-resume-save-alert-queue-overflow |
| [BUG-5157](bugs/BUG-5157-web-pseudo-fullscreen-survives-navigation.md) | ✅ | ✅ | web-pseudo-fullscreen-survives-navigation |
| [BUG-5156](bugs/BUG-5156-manga-audio-shape-version-reuse.md) | ✅ | ✅ | 重新生成存量漫画演出时复用旧响度片段（整形版本没进复用判据） |
| [BUG-5155](bugs/BUG-5155-music-plugin-search-artist-empty-page-stops-paging.md) | 🚧 | 🚧 | music-plugin-search-artist-empty-page-stops-paging |
| [BUG-5154](bugs/BUG-5154-manga-render-backfill-overwrites-script-edits.md) | 🚧 | 🚧 | manga-render-backfill-overwrites-script-edits |
| [BUG-5153](bugs/BUG-5153-subtitle-glossary-host-runner-unguarded-writer.md) | 🚧 | 🚧 | subtitle-glossary-host-runner-unguarded-writer |
| [BUG-5152](bugs/BUG-5152-windows-shader-multi-return-angle-crash.md) | 🚧 | 🚧 | Windows Impeller(ANGLE) 下带采样器且 main() 多处 return 的片元着色器可能让 d3dcompiler_47 崩溃（flutter#190809） |
| [BUG-5151](bugs/BUG-5151-torrent-offline-mountpoint-resume-freeze.md) | ✅ | ✅ | 空挂载点目录还在而数据不可达时仍开跑清零续传；离线期间写出的空位图让下次启动把种子放出来；上传闸登记表每加一颗种子清扫全表 |
| [BUG-5150](bugs/BUG-5150-loopback-dead-capture-stale-ring-pinned.md) | ✅ | ✅ | loopback 采集线程自行退出后，环里的旧声音仍被当成「最近 N 秒」交出去；常驻的跨应用语音缓存从此再也起不来 |
| [BUG-5149](bugs/BUG-5149-aggregate-live-snapshot-copy-materialize-on-caller.md) | ✅ | ✅ | aggregate-live-snapshot-copy-materialize-on-caller |
| [BUG-5148](bugs/BUG-5148-android-agp9-followup.md) | 🚧 | 🚧 | Flutter 3.50 下 Android 构建仍用即将停支持的 Gradle 9.3.1 / AGP 9.1.1 / KGP 2.4.10，且关着 built-in Kotlin / newDsl |
| [BUG-5147](bugs/BUG-5147-music-album-regroup-provenance-lost.md) | ✅ | ✅ | 专辑补归组后丢失原始归属，后续增量扫描无法纠正；收尾零变化也整源重读 |
| [BUG-5146](bugs/BUG-5146-batch-seeding-toggle-relists-backend.md) | ✅ | ✅ | 下载页批量停 / 续做种（及批量继续）每条重列整个后端、每条各刷新一次面板 |
| [BUG-5145](bugs/BUG-5145-manga-review-stale-session-overwrite.md) | ✅ | ✅ | manga-review-stale-session-overwrite |
| [BUG-5144](bugs/BUG-5144-music-plugin-empty-page-stops-paging.md) | ✅ | ✅ | music-plugin-empty-page-stops-paging |
| [BUG-5143](bugs/BUG-5143-video-section-undo-overwrites-concurrent-edit.md) | ✅ | ✅ | video-section-undo-overwrites-concurrent-edit |
| [BUG-5142](bugs/BUG-5142-favorite-sentence-refavorite-lost-under-tombstone.md) | ✅ | ✅ | 同键收藏句合并只留最早 createdAt：删了重收藏后遇到墓碑会被整条压掉 |
| [BUG-5141](bugs/BUG-5141-game-ocr-mode-phase2.md) | ✅ | ✅ | OCR 游戏模式第二期：等待动画卡死稳定判据、按游戏记区域、小字预处理、AI 操作路由 |
| [BUG-5140](bugs/BUG-5140-favorite-sentence-recolor.md) | ✅ | ✅ | 收藏句改色：已收藏的书摘不能改颜色（同步缺颜色更新时间） |
| [BUG-5139](bugs/BUG-5139-cross-app-audio-preview-trim.md) | ✅ | ✅ | 跨应用语音缓存：制卡前试听 + 调起止（波形选区）两端都还没有 |
| [BUG-5138](bugs/BUG-5138-decision-api-key-leaks-feedback.md) | ✅ | ✅ | 拍板台个人密钥 API 带出关联反馈原文 / 附件与账户 id |
| [BUG-5137](bugs/BUG-5137-srs-gen4-rebuild-slow-on-duplicated-log-library.md) | 🚧 | 🚧 | gen4 迁移第 7/10 步重建在 683 万条操作的库上要 1537 秒 |
| [BUG-5136](bugs/BUG-5136-loopback-shared-ring-stopped-by-other-holder.md) | ✅ | ✅ | loopback 一路被多方共用时，任何一方 stop（含失败 start 后的兜底 stop）都会停掉别人的环 |
| [BUG-5135](bugs/BUG-5135-torrent-active-slots-hot-reset-zero.md) | ✅ | ✅ | 活跃下载 / 做种名额热更新回 0（引擎默认）不生效 |
| [BUG-5134](bugs/BUG-5134-jimaku-season-filter.md) | ✅ | ✅ | 合集字幕只点第二季批量下载仍可能写入第一季字幕（Jimaku 把请求季号抄成候选季号） |
| [BUG-5133](bugs/BUG-5133-ios-inbox-adopt-splits-video-sidecar-stem.md) | ✅ | ✅ | ios-inbox-adopt-splits-video-sidecar-stem |
| [BUG-5132](bugs/BUG-5132-symindex-rust-failure-published-current.md) | ✅ | ✅ | 符号索引 Rust crate 索引失败仍发布成最新、同一提交不再重建 |
| [BUG-5131](bugs/BUG-5131-symindex-cjk-path-quoted.md) | ✅ | ✅ | 符号索引按行读 git 文件清单，中文路径被转义后改动文件漏判、返回旧结果 |
| [BUG-5130](bugs/BUG-5130-caret-line-move-node-prefilter-linear.md) | 🚧 | 🚧 | 阅读器光标每次行移动仍对章内每个文本节点各做一次行盒查询（随章长线性） |
| [BUG-5129](bugs/BUG-5129-onnx-plugin-teardown-cuda-close-uaf.md) | ✅ | ✅ | ONNX 插件析构时 GPU 队列排空在途 CUDA 关会话任务，碰到已析构的空闲释放 mutex 与定时器 |
| [BUG-5128](bugs/BUG-5128-heavy-unc-paths.md) | ✅ | ✅ | heavy.dart 启动检查把 UNC 共享路径折成当前盘根路径，排队前就拒掉存在的脚本 |
| [BUG-5127](bugs/BUG-5127-stats-single-media-scan.md) | ✅ | ✅ | 只看一本书的统计仍扫描本 Profile 全部段与整张计数表 |
| [BUG-5126](bugs/BUG-5126-ai-media-link-verdict-cache-full-read.md) | ✅ | ✅ | ai-media-link-verdict-cache-full-read |
| [BUG-5125](bugs/BUG-5125-web-novel-chapter-fetch-full-reparse.md) | ✅ | ✅ | web-novel-chapter-fetch-full-reparse |
| [BUG-5124](bugs/BUG-5124-web-novel-merge-entries-overwrite.md) | ✅ | ✅ | web-novel-merge-entries-overwrite |
| [BUG-5123](bugs/BUG-5123-cli-ui-only-ops-gaps.md) | ✅ | ✅ | cli-ui-only-ops-gaps |
| [BUG-5122](bugs/BUG-5122-subtitle-glossary-regenerate-overwrites-job.md) | ✅ | ✅ | subtitle-glossary-regenerate-overwrites-job |
| [BUG-5121](bugs/BUG-5121-stall-test-preemption-noise.md) | ✅ | ✅ | stall-test-preemption-noise |
| [BUG-5120](bugs/BUG-5120-kavita-evict-rescans-shelf-per-victim.md) | ✅ | ✅ | Kavita 缓存淘汰每删一本扫两遍书架、逐本查用户数据表（O(M·N) 查询） |
| [BUG-5119](bugs/BUG-5119-kavita-evict-drops-custom-cover.md) | ✅ | ✅ | Kavita 缓存自动淘汰 / 一键清理把用户自定义的封面与书名一起删掉 |
| [BUG-5118](bugs/BUG-5118-audiobook-multitrack-cold-resume-tail.md) | ✅ | ✅ | audiobook-multitrack-cold-resume-tail |
| [BUG-5117](bugs/BUG-5117-media-server-resume-needs-strong-validator.md) | ✅ | ✅ | 断点续传把「总长相同」当版本身份，等长替换后拼成坏片 |
| [BUG-5116](bugs/BUG-5116-manga-fit-resample-whole-image-f32-buffer.md) | ✅ | ✅ | 漫画画质缩放：Rust 重采样为整张图留 f32 中间缓冲，长条页工作集上百 MB |
| [BUG-5115](bugs/BUG-5115-local-audio-delete-tombstone-by-display-name.md) | ✅ | ✅ | local-audio-delete-tombstone-by-display-name |
| [BUG-5114](bugs/BUG-5114-local-audio-identity-ignores-recordings.md) | ✅ | ✅ | local-audio-identity-ignores-recordings |
| [BUG-5113](bugs/BUG-5113-upscale-cache-io-under-state-lock.md) | ✅ | ✅ | 漫画超分：工作线程持状态锁写磁盘缓存，UI isolate 的同步 FFI 跟着排队 |
| [BUG-5112](bugs/BUG-5112-upscale-stale-generation-models-failed.md) | ✅ | ✅ | 漫画超分：旧档迟到的模型加载失败能关掉新档、清掉新档的队列 |
| [BUG-5111](bugs/BUG-5111-book-manual-summary-fill.md) | ✅ | ✅ | 书的简介没有手填入口（BUG-5082 书侧剩余项） |
| [BUG-5110](bugs/BUG-5110-video-work-locks-lost-on-collection-promotion.md) | ✅ | ✅ | 单集作品长成多集合集后重刮，挂在那一集上的手填值 / 字段锁丢失 |
| [BUG-5109](bugs/BUG-5109-manga-series-page-other-book-progress-refresh.md) | ✅ | ✅ | manga-series-page-other-book-progress-refresh |
| [BUG-5108](bugs/BUG-5108-manga-download-pause-waits-verify.md) | ✅ | ✅ | manga-download-pause-waits-verify |
| [BUG-5107](bugs/BUG-5107-tts-silence-not-at-shared-entry.md) | ✅ | ✅ | 纯标点句判定只接了部分合成入口：漫画配音 / Galgame 朗读 / 试听仍把「……」「！」送引擎 |
| [BUG-5106](bugs/BUG-5106-subtitle-postprocess-on-ui-isolate.md) | ✅ | ✅ | 大 SRT / VTT 字幕轨异步解析后，复制 + 排序 + 重叠收口回到 UI isolate |
| [BUG-5105](bugs/BUG-5105-remote-reload-crosses-episode-switch.md) | ✅ | ✅ | 换线路 / 换档重载在停止上报期间被换集，仍拿旧集位置重载并作废新集 |
| [BUG-5104](bugs/BUG-5104-srs-relay-reclaim-decodes-all-versions.md) | 🚧 | 🚧 | 中继回收每收新头解码整位作者的签名版本（HBK-AUDIT-052，未复现） |
| [BUG-5103](bugs/BUG-5103-srs-study-walks-todays-answers.md) | ✅ | ✅ | 常驻出卡会话每次排队复制并整表扫描今天的作答（HBK-AUDIT-010） |
| [BUG-5102](bugs/BUG-5102-aggregate-live-codec-merge-on-caller-isolate.md) | ✅ | ✅ | aggregate-live-codec-merge-on-caller-isolate |
| [BUG-5101](bugs/BUG-5101-sync-peer-gap-capability-reads.md) | ✅ | ✅ | 互联对端缺能力判定每轮多读能力表、逐条墓碑重复记错、降级同步被说成没同步 |
| [BUG-5100](bugs/BUG-5100-manga-page-size-reread-prefix.md) | ✅ | ✅ | WebP/AVIF 漫画页探尺寸重复打开并重读前缀（HBK-AUDIT-051） |
| [BUG-5099](bugs/BUG-5099-manga-epub-volume-double-parse.md) | ✅ | ✅ | 漫画 EPUB 整卷导入在调用 isolate 上重复解析（HBK-AUDIT-013） |
| [BUG-5098](bugs/BUG-5098-video-fingerprint-store-quadratic-rewrite.md) | ✅ | ✅ | video-fingerprint-store-quadratic-rewrite |
| [BUG-5097](bugs/BUG-5097-manga-text-strip-hover-remeasures-ocr.md) | ✅ | ✅ | 台词栏悬停在同一气泡逐字节点间反复重量整屏 OCR 框（HBK-AUDIT-045） |
| [BUG-5096](bugs/BUG-5096-srs-media-prep-ignores-budget.md) | ✅ | ✅ | SRS 媒体准备阶段不守发段前预算，复习记录段被挡 |
| [BUG-5095](bugs/BUG-5095-text-to-epub-implied-body.md) | ✅ | ✅ | text-to-epub-implied-body |
| [BUG-5094](bugs/BUG-5094-caret-line-move-long-paragraph-per-glyph.md) | ✅ | ✅ | 阅读器方向键行移动对跨页长段落逐字量几何（HBK-AUDIT-023） |
| [BUG-5093](bugs/BUG-5093-smart-mask-bgra-crop-in-dart.md) | ✅ | ✅ | 智能遮布：截帧 BGRA→RGBA 裁块逐像素留在 Dart（HBK-AUDIT-008） |
| [BUG-5092](bugs/BUG-5092-smart-mask-stale-ocr-after-seek.md) | ✅ | ✅ | 智能遮布：seek 后旧帧 OCR 结果把遮布盖回新时间点（HBK-AUDIT-007） |
| [BUG-5091](bugs/BUG-5091-video-organize-concurrent-move-overwrite.md) | ✅ | ✅ | 两次独立发起的视频整理 / 搬动落到同一目标时后一个 rename 静默覆盖先搬过去的视频；撤销不核对文件身份 |
| [BUG-5090](bugs/BUG-5090-video-scrape-sourceless-scope-issue-blank-title.md) | ✅ | ✅ | video-scrape-sourceless-scope-issue-blank-title |
| [BUG-5089](bugs/BUG-5089-lnreader-missing-image-path-traversal.md) | ✅ | ✅ | lnreader-missing-image-path-traversal |
| [BUG-5088](bugs/BUG-5088-readintosync-blocks-gc-safepoint.md) | ✅ | ✅ | readintosync-blocks-gc-safepoint |
| [BUG-5087](bugs/BUG-5087-sync-video-sweep-tests-teardown-temp-locked.md) | ✅ | ✅ | sync-video-sweep-tests-teardown-temp-locked |
| [BUG-5086](bugs/BUG-5086-dist-test-verdict-coverage-shared-log.md) | ✅ | ✅ | 「dist 请求 7 个测试文件只跑 2 个仍判 PASSED」是并发代理共用日志名读串了；dist_test 判绿改为逐个核对请求的 suite |
| [BUG-5085](bugs/BUG-5085-srs-mining-generation-blocked-message.md) | ✅ | ✅ | 复习库在换代途中时制卡只报「Fushi review is not available.」，不提示去升级 |
| [BUG-5084](bugs/BUG-5084-interconnect-client-collection-sections-ignore-host-override.md) | ✅ | ✅ | 互联客户端看 host 合集时分栏不认 host 上的手动分栏 |
| [BUG-5083](bugs/BUG-5083-game-sentence-mining-all-games.md) | ✅ | ✅ | GSM 式全游戏台词制卡：非 Hook 游戏没有连续台词流可制卡 |
| [BUG-5082](bugs/BUG-5082-anime-manual-metadata-fill.md) | ✅ | ✅ | 手动填元数据：刮削全失败的动画 / 非 EPUB 书无法手填简介、年份、作者等 |
| [BUG-5081](bugs/BUG-5081-video-fullscreen-blank.md) | ✅ | ✅ | video-fullscreen-blank |
| [BUG-5080](bugs/BUG-5080-srs-gen4-conflict-badge-minutes.md) | ✅ | ✅ | SRS 牌组列表冲突角标的 `conflict_edits` 在迁移库上跑几分钟 |
| [BUG-5079](bugs/BUG-5079-srs-retained-copy-unreadable-unreported.md) | ✅ | ✅ | SRS 保留副本 srs.db 坏了（不是 SQLite 文件）用户毫无提示 |
| [BUG-5078](bugs/BUG-5078-live-progress-test-teardown-temp-delete-fails.md) | ✅ | ✅ | live-progress-test-teardown-temp-delete-fails |
| [BUG-5077](bugs/BUG-5077-manga-read-aloud-bar-finished-no-regression-test.md) | ✅ | ✅ | 漫画朗读读到章末播放条不退的修复（#3986）缺自动化回归测试 |
| [BUG-5076](bugs/BUG-5076-db-enospc-misclassified-as-corruption.md) | ✅ | ✅ | 磁盘写满时 sqlite malformed(11) 被归到「数据库损坏」专屏，引导用户恢复备份 / 清数据 |
| [BUG-5075](bugs/BUG-5075-tts-render-queue-test-windows-teardown.md) | ✅ | ✅ | Windows 上 tts_text_rules_and_rate_limit_test 的 tearDown 删临时目录报 errno 145（目录非空） |
| [BUG-5074](bugs/BUG-5074-srs-gen4-review-lag-after-upgrade.md) | ✅ | ✅ | SRS 升级到新代存储（gen4）后一背卡就卡、越背越卡 |
| [BUG-5073](bugs/BUG-5073-stat-day-reset-hour-profile-switch.md) | ✅ | ✅ | 切 Profile 后统计日界仍按旧 Profile 的值直到重启 |
| [BUG-5072](bugs/BUG-5072-completed-seeding-not-pausable.md) | ✅ | ✅ | 下载页已完成仍做种的视频任务无法暂停/恢复做种（单条与批量） |
| [BUG-5071](bugs/BUG-5071-torrent-upload-block-starves-download.md) | ✅ | ✅ | 单种子停上传（分享率达标）用 set_upload_limit(1) 把下载一起饿死 |
| [BUG-5070](bugs/BUG-5070-stat-trend-iso-week-dst.md) | ✅ | ✅ | 统计趋势按周聚合在有夏令时的时区把相邻两周并成一桶、周号少一 |
| [BUG-5069](bugs/BUG-5069-txt-oversized-single-paragraph.md) | ✅ | ✅ | TXT 超长段落绕过分章上限 |
| [BUG-5068](bugs/BUG-5068-interconnect-mdns-fallback-new-network.md) | ✅ | ✅ | 电脑改连手机热点后手机连不上已配对的互联主机（只拨旧地址，从不在局域网上重新找它） |
| [BUG-5067](bugs/BUG-5067-ios-flutter-logs-enospc-abort.md) | ✅ | ✅ | ios-flutter-logs-enospc-abort |
| [BUG-5066](bugs/BUG-5066-tag-filter-chip-drag-handle-removed.md) | ✅ | ✅ | 库页标签 chip 左侧的拖动柄删除，拖动改由 chip 按指针类型分流 |
| [BUG-5065](bugs/BUG-5065-android-gen4-lock-unsupported.md) | ✅ | ✅ | Android 上 gen4 换代锁永远拿不到，复习库打不开（`try_lock() not supported`） |
| [BUG-5064](bugs/BUG-5064-dict-history-entries-object-rows.md) | ✅ | ✅ | 查词历史 entries 存成对象的坏行每次启动重复报错不清理 |
| [BUG-5063](bugs/BUG-5063-srs-gen4-migration-stats-logid-mismatch.md) | ✅ | ✅ | gen4 迁移对拍：4.7 GB 库第 7/10 步后 stats 两侧 log_id 集合不一致回滚 |
| [BUG-5062](bugs/BUG-5062-masthead-title-ellipsis-phone.md) | ✅ | ✅ | masthead-title-ellipsis-phone |
| [BUG-5061](bugs/BUG-5061-srs-sync-media-upload-blocks-review-log.md) | ✅ | ✅ | srs-sync-media-upload-blocks-review-log |
| [BUG-5060](bugs/BUG-5060-layout-maybe-later-double-prompt.md) | ✅ | ✅ | 「选一种库页布局」点「稍后再说」后紧接着又弹「库页现在默认封面网格」 |
| [BUG-5059](bugs/BUG-5059-apple-design-page-backdrop-missing.md) | ✅ | ✅ | Apple 设计下自定义背景图片不显示（首页 / 设置页全白底） |
| [BUG-5058](bugs/BUG-5058-music-disc-art-split-album-versions.md) | ✅ | ✅ | 同一张 CD 的另一个版本目录（如 24bit 版）不显示盘面图 |
| [BUG-5057](bugs/BUG-5057-music-disc-art-numbered-scans.md) | ✅ | ✅ | 音乐 CD 盘面图认不出只有编号的扫图（`Scans/01.webp`、`BK/Scan 120.jpg`） |
| [BUG-5056](bugs/BUG-5056-srs4-migration-nested-merge-verdict.md) | ✅ | ✅ | 复习库升级（gen4 迁移）在嵌套并入过的库上核对失败、整体撤回 |
| [BUG-5055](bugs/BUG-5055-import-section-block-inherits-outer-scheme.md) | ✅ | ✅ | import-section-block-inherits-outer-scheme |
| [BUG-5054](bugs/BUG-5054-pitch-hl-pattern-not-drawn.md) | ✅ | ✅ | 音调词典 H/L 模式串只显示成文本、不画高低线，且与同型数字位分成两行 |
| [BUG-5053](bugs/BUG-5053-mihon-page-request-id-collision.md) | ✅ | ✅ | Mihon 取图请求号拿 identityHashCode 拼，两个活页引用撞号时互相顶掉 / 取消错页 |
| [BUG-5052](bugs/BUG-5052-rwkv-repeat-guard-scope-mismatch.md) | ✅ | ✅ | rwkv-repeat-guard-scope-mismatch |
| [BUG-5051](bugs/BUG-5051-reader-stats-sheet-load-error-unhandled.md) | ✅ | ✅ | reader-stats-sheet-load-error-unhandled |
| [BUG-5050](bugs/BUG-5050-interconnect-ocr-upload-after-cancel.md) | ✅ | ✅ | 互联 host 代跑 OCR：写盘途中任务被取消，晚到的页图仍落进卷目录、状态写回 uploading |
| [BUG-5049](bugs/BUG-5049-card-source-review-highlight-offset.md) | ✅ | ✅ | 小说卡片「来源」回看高亮整体错位（落到后面的词上） |
| [BUG-5048](bugs/BUG-5048-video-favorite-legacy-unfavorite-miss.md) | ✅ | ✅ | 视频旧 text-only 收藏带集下标时星标亮着却取消不掉 |
| [BUG-5047](bugs/BUG-5047-manga-folder-plan-nas-junk-volume.md) | ✅ | ✅ | 漫画卷归组的 dart:io 入口把群晖 @eaDir 缩略图目录归成一卷（服务端库扫描 / 导入命令） |
| [BUG-5046](bugs/BUG-5046-mihon-sidecar-temp-leak.md) | ✅ | ✅ | 桌面 Mihon sidecar 的临时文件永不回收：每次桥调用一个 NanoHTTPD 请求体文件，强杀后扩展 jar 目录残留 |
| [BUG-5045](bugs/BUG-5045-reader-mining-ignores-srt-cover.md) | ✅ | ✅ | 字幕 + 音频导入的乐曲在阅读器制卡不带封面（Lapis Picture 空） |
| [BUG-5044](bugs/BUG-5044-video-favorite-mirror-stale-external.md) | ✅ | ✅ | 视频播放页收藏星标在页外改收藏后不刷新 |
| [BUG-5043](bugs/BUG-5043-manga-series-cover-ignores-scraped.md) | ✅ | ✅ | 漫画作品页封面不认刮削封面（书架卡已是刮削封面） |
| [BUG-5042](bugs/BUG-5042-lnreader-state-read-failure-shown-as-empty.md) | ✅ | ✅ | LNReader 状态读不出来时扩展页与已装源显示成空态 |
| [BUG-5041](bugs/BUG-5041-video-lookup-favorite-two-copies.md) | ✅ | ✅ | 视频查词浮层收藏星标每查一词全量读库解析，与字幕条星标各存一份 |
| [BUG-5040](bugs/BUG-5040-popup-touch-select-swipe-dismiss.md) | ✅ | ✅ | 触屏在查词弹窗正文里拖选文字时弹窗被本体横滑关掉 |
| [BUG-5039](bugs/BUG-5039-web-mine-round-error-shows-zero-tally.md) | ✅ | ✅ | 网页视频制卡整轮出错时提示仍是成功 0 失败 0 |
| [BUG-5038](bugs/BUG-5038-video-initial-fullscreen-frame-cap.md) | ✅ | ✅ | 换集保持全屏逐帧重试 30 帧，controls 首建晚于 30 帧就丢全屏 |
| [BUG-5037](bugs/BUG-5037-remote-default-subtitle-no-read-timeout.md) | ✅ | ✅ | 远端起播默认字幕下载没有读超时，字幕站不回数据时页面永远停在「正在下载字幕」 |
| [BUG-5036](bugs/BUG-5036-audiobook-import-dialog-swap-no-commit.md) | ✅ | ✅ | 应用内「附加 / 换有声书」对话框换音频不带 commit，旧音频在写库前就删了 |
| [BUG-5035](bugs/BUG-5035-video-sp-dir-extra-misbound.md) | ✅ | ✅ | 视频来源里 SP / SPs 目录下的特典被当成独立作品刮削，按标题「SP」误绑到无关剧集 |
| [BUG-5034](bugs/BUG-5034-video-scrape-maintenance-raw-error-text.md) | ✅ | ✅ | 视频刮削资料清理中的错误以写死中文异常串露给界面 |
| [BUG-5033](bugs/BUG-5033-host-delete-book-leaks-audiobook-and-cover.md) | ✅ | ✅ | 互联对端删书，host 上的有声书副本和自定义封面不清 |
| [BUG-5032](bugs/BUG-5032-kavita-batch-progress-timestamps.md) | ✅ | ✅ | Kavita 对账 / 批量标已读后「继续阅读」落到已读过的旧章；对账逐章整份解码基线偏好 |
| [BUG-5031](bugs/BUG-5031-anime-download-concurrent-subtitle-lost.md) | ✅ | ✅ | 下载中心两集并发时先下完那集的默认字幕静默丢失（在线源 client 只有一个当前流槽位） |
| [BUG-5030](bugs/BUG-5030-video-speed-series-memory.md) | ✅ | ✅ | 倍速记忆本地每集一份、远端原地换集沿用，同一系列两边不一致 |
| [BUG-5029](bugs/BUG-5029-floating-lyric-gap-no-advance.md) | ✅ | ✅ | 句间静音里悬浮字幕不会提前切到下一句（BUG-509 修复不完整） |
| [BUG-5028](bugs/BUG-5028-paged-progress-sample-walks-chapter.md) | ✅ | ✅ | 分页进度采样从章首逐节点 walk，长章章末一次 19ms、插图页 56ms |
| [BUG-5027](bugs/BUG-5027-video-mining-screenshot-holds-player-lock.md) | ✅ | ✅ | 制卡截帧整段占着 Player 串行锁，「制卡后立刻续播」要等 JPEG 编码跑完 |
| [BUG-5026](bugs/BUG-5026-desktop-anime-search-blocked-by-video-list.md) | ✅ | ✅ | 桌面端动画在线源面板被同扩展的慢取流卡住数分钟 |
| [BUG-5025](bugs/BUG-5025-subtitle-batch-save-failure-says-download-failed.md) | ✅ | ✅ | 合集字幕批量写盘或登记失败的行文案仍是「下载失败」 |
| [BUG-5024](bugs/BUG-5024-manga-descriptor-snapshot-rollback.md) | ✅ | ✅ | 在线漫画描述符各写方拿快照整份写回、互相回滚；按下标选章开错章 |
| [BUG-5023](bugs/BUG-5023-shelf-relocate-audio-skips-audiobooks-row.md) | ✅ | ✅ | 书架「重新定位文件」只改 srt 行，EPUB 有声书的 audiobooks 行仍是坏路径 |
| [BUG-5022](bugs/BUG-5022-manga-import-epub-probe-blocks-ui.md) | ✅ | ✅ | 漫画导入框在 UI isolate 上同步定性 EPUB，批量导入每本 EPUB 解析两遍 |
| [BUG-5021](bugs/BUG-5021-caret-line-move-measures-whole-chapter.md) | ✅ | ✅ | 手柄/键盘光标换行移动每按一次键对整章逐字量几何，长章一次约 0.6 秒 |
| [BUG-5020](bugs/BUG-5020-jellyfin-review-transcode-not-released.md) | ✅ | ✅ | 卡片片段回看下 Jellyfin/Emby 转码会话不释放 |
| [BUG-5019](bugs/BUG-5019-resume-decode-refresh-seeks-stale-position.md) | ✅ | ✅ | 回前台重建解码链用可能陈旧的缓存位置原地 seek，后台期间 Dart 侧停摆时会把播放头往回拉 |
| [BUG-5018](bugs/BUG-5018-remote-subtitle-temp-dir-leak.md) | ✅ | ✅ | 远端字幕生成失败 / 取消时不清产物临时目录 |
| [BUG-5017](bugs/BUG-5017-srs-v30-writer-dirs-never-dropped.md) | ✅ | ✅ | v3.0.x 复习同步写入者目录迁移完也永远留在位置上 |
| [BUG-5016](bugs/BUG-5016-deleted-remote-collection-not-recreated-on-explicit-add.md) | ✅ | ✅ | 删掉的在线源作品合集再显式加入或下载也永不重建 |
| [BUG-5015](bugs/BUG-5015-paged-progress-landing-first-after-metrics-invalidation.md) | ✅ | ✅ | 竖排分页 progress 0.9 落点在度量缓存作废后第一次与之后几次不一致 |
| [BUG-5014](bugs/BUG-5014-subtitle-episode-download-scope-switch-silent-abort.md) | ✅ | ✅ | 本集字幕下载途中重搜或切作用域静默丢下载 |
| [BUG-5013](bugs/BUG-5013-manga-epub-import-no-actual-byte-cap.md) | ✅ | ✅ | 纯图 EPUB 漫画导入不按实际解出字节封顶、探测白解整本 |
| [BUG-5012](bugs/BUG-5012-stream-book-client-never-closed.md) | ✅ | ✅ | 流媒体书客户端与来源直链解析器从不关闭（SFTP 每开一次留一条 SSH 连接） |
| [BUG-5011](bugs/BUG-5011-book-sync-tombstone-failure-silent.md) | ✅ | ✅ | 同步删除书时墓碑写入失败被吞且无日志 |
| [BUG-5010](bugs/BUG-5010-online-book-recount-overwrites-prefetched-char-count.md) | ✅ | ✅ | 在线书字数口径重算把后台预取章的正文字数写回成占位页字数 |
| [BUG-5009](bugs/BUG-5009-audio-track-restore-gives-up-after-4s.md) | ✅ | ✅ | 续播恢复音轨用 200 ms × 20 次轮询，音轨超过 4 秒才出现时静默放弃，用户选过的音轨丢失 |
| [BUG-5008](bugs/BUG-5008-subtitle-pipeline-register-glossary-race.md) | ✅ | ✅ | 字幕生成：一集登记抛错连带后面各集不登记；S0 期间保存的专名表被管线盖掉 |
| [BUG-5007](bugs/BUG-5007-cloud-reserved-namespace-listed-as-book.md) | ✅ | ✅ | 云盘对比弹窗把 `__settings__` / `fushi-srs` 列成远端书、可被「删远端」整个删掉 |
| [BUG-5006](bugs/BUG-5006-audiobook-seek-tail-clamped.md) | ✅ | ✅ | 有声书进度条拖到末尾（片尾）拖不进去，被夹回末句结束 |
| [BUG-5005](bugs/BUG-5005-srs-gen4-dangling-op-joins-into-other-collection.md) | ✅ | ✅ | 新代同库 A 拿 B 的实体 ID 写下的悬空操作，A 的集合并入 B 之后改到 B 的笔记 / 卡片（BUG-4626 新代并入场景） |
| [BUG-5004](bugs/BUG-5004-resumable-first-byte-timeout-orphan-connection.md) | ✅ | ✅ | 断点续传下载首字节超时后底层请求不中止，晚到的响应留下孤儿连接 |
| [BUG-5003](bugs/BUG-5003-vn-standalone-image-computed-display.md) | ✅ | ✅ | VN 独立插图归类读脱离文档的 computed display，该分支恒不生效且随挂载状态翻转 |
| [BUG-5002](bugs/BUG-5002-subtitle-collection-pack-only-download-disabled.md) | ✅ | ✅ | 只有整季包的字幕来源「下载全部」是灰的 |
| [BUG-5001](bugs/BUG-5001-video-import-subtitle-parse-blocks-ui.md) | ✅ | ✅ | 视频导入 / 来源扫描 / 互联收字幕在 UI isolate 上同步解析整份字幕，特效重的 ASS 冻住 UI 上百毫秒 |
| [BUG-5000](bugs/BUG-5000-pdf-import-dir-reuse-and-rollback.md) | ✅ | ✅ | PDF 导入书目录存在即复用、失败无条件删除 |
| [BUG-4999](bugs/BUG-4999-remote-episode-switch-stale-failure.md) | ✅ | ✅ | 远端换集：作废那一程的失败仍把页面置成失败态 |
| [BUG-4998](bugs/BUG-4998-video-auto-align-writes-after-episode-switch.md) | ✅ | ✅ | 字幕自动对轴的结果可能写到换集后的视频上 |
| [BUG-4997](bugs/BUG-4997-plex-identity-probe-sends-token.md) | ✅ | ✅ | Plex 连接探测在核对服务器身份之前就把 X-Plex-Token 发给被探测地址 |
| [BUG-4996](bugs/BUG-4996-book-batch-delete-vacuum-per-book.md) | ✅ | ✅ | 批量删书每本都跑一次整库 VACUUM + wal_checkpoint |
| [BUG-4995](bugs/BUG-4995-online-novel-atomic-write-cleanup-masks-error.md) | ✅ | ✅ | 在线书原子写失败后清理临时文件出错会顶掉原始异常 |
| [BUG-4994](bugs/BUG-4994-graphic-track-reselect-kills-inflight-extract.md) | ✅ | ✅ | 图形字幕整轨抽取跑到一半时重新选同一条图形轨，会把 ffmpeg 杀掉从头再抽 |
| [BUG-4993](bugs/BUG-4993-subtitle-estimate-reprobes-duration.md) | ✅ | ✅ | 字幕费用预估每次刷新都对没识别过的集串行重跑 ffprobe |
| [BUG-4992](bugs/BUG-4992-games-home-empty-card-stretched.md) | ✅ | ✅ | 游戏首页空库引导卡被拉满整个高度，窄卡居中两侧大片空白 |
| [BUG-4991](bugs/BUG-4991-interconnect-host-dead-file-box.md) | ✅ | ✅ | 互联 host 同步根堆积已无人读取的客户端文件箱书文件夹 |
| [BUG-4990](bugs/BUG-4990-anime-download-stale-bytes.md) | ✅ | ✅ | 番剧下载状态卡在「231 KB / 231 KB (100%)」 |
| [BUG-4989](bugs/BUG-4989-srs-gen4-legacy-backup-replace-drops-backup-salts.md) | ✅ | ✅ | 旧整包备份覆盖恢复到已打开过的新 profile：备份的盐没进新集合，卡片与复习日志脱钩、界面 0 张 |
| [BUG-4988](bugs/BUG-4988-native-prebuilt-stamp-external-sources.md) | ✅ | ✅ | fushi_music 预编译库戳记不含 #[path] 编入的 crate 外源码，legacy_text.rs 改了不重编 |
| [BUG-4987](bugs/BUG-4987-debug-pulse-hidden-on-mobile.md) | ✅ | ✅ | 调试版流水线面板在 iOS（TestFlight）/ 安卓调试包上不显示 |
| [BUG-4986](bugs/BUG-4986-video-metadata-image-uncapped-decode.md) | ✅ | ✅ | 视频作品详情页与库页远程回落的刮削图（TMDB 原图）整帧解码，几张就压满 ImageCache |
| [BUG-4985](bugs/BUG-4985-server-tls-cert-chrome-invalid.md) | ✅ | ✅ | 服务端 WebUI 在 Chrome 报 ERR_CERT_INVALID 无法进入（自签证书签名算法带 NULL 参数、IP 写成 dNSName） |
| [BUG-4984](bugs/BUG-4984-manga-import-skip-duplicate-after-extract.md) | ✅ | ✅ | 漫画批量导入跳过重复卷前先整包解压、逐页读完 |
| [BUG-4983](bugs/BUG-4983-webvideo-builtin-process-gone.md) | ✅ | ✅ | 内置网页播放器渲染进程死亡后回到起始页且重放循环不知情 |
| [BUG-4982](bugs/BUG-4982-video-init-unexpected-error-spins-forever.md) | ✅ | ✅ | 视频页打开时未预期异常不进失败态，永久转圈 |
| [BUG-4981](bugs/BUG-4981-graphic-sub-ocr-one-cue-fails-whole-track.md) | ✅ | ✅ | 图形字幕整轨转文字一条 cue 出错整个任务作废 |
| [BUG-4980](bugs/BUG-4980-plex-auto-route.md) | ✅ | ✅ | Plex 换网络后起播一直走登录时那条不通的连接，不会自动换线路 |
| [BUG-4979](bugs/BUG-4979-shelf-delete-cover-resurrects.md) | ✅ | ✅ | 书架删书不清自定义封面，同名书重新导入后旧封面复活 |
| [BUG-4978](bugs/BUG-4978-games-stream-wide-floating-title-capsule.md) | ✅ | ✅ | 非 Windows 游戏页（串流接收端）宽屏仍是悬浮标题胶囊，与其它模块的页头大字顶栏不一致 |
| [BUG-4977](bugs/BUG-4977-lnreader-state-read-error-reported-as-plugin-missing.md) | ✅ | ✅ | 在线小说取章时 LNReader 状态读盘失败被误报成「插件没装」 |
| [BUG-4976](bugs/BUG-4976-card-color-scope-children-global-accent.md) | ✅ | ✅ | card-color-scope-children-global-accent |
| [BUG-4975](bugs/BUG-4975-reader-init-restore-no-failure-exit.md) | ✅ | ✅ | 阅读器引擎初始化或初次恢复链抛异常时不回执，只能等8秒兜底 |
| [BUG-4974](bugs/BUG-4974-video-params-sub-stale-after-handle-release.md) | ✅ | ✅ | 放掉视频句柄（数据根迁移 / 删视频 / 文件名整理）后，新 Player 的画面参数事件收不到，HDR 输出与杜比视界提示只剩开片快照补判 |
| [BUG-4973](bugs/BUG-4973-jimaku-same-key-rebuilds-pipeline.md) | ✅ | ✅ | 字幕面板每次搜索都按未变的 Jimaku key 重建下载管线运行时 |
| [BUG-4972](bugs/BUG-4972-interconnect-transcode-retranscodes-segments.md) | ✅ | ✅ | 互联实时转码同一段每次请求都重新起 ffmpeg |
| [BUG-4971](bugs/BUG-4971-nav-rail-short-window-notch-stage-corner.md) | ✅ | ✅ | 窗口矮时左侧导航栏排不开，选中项缺口贴到底部和内容区左下圆角撞出缺口 |
| [BUG-4970](bugs/BUG-4970-web-novel-tail-chapter-snapshot-desync.md) | ✅ | ✅ | web-novel-tail-chapter-snapshot-desync |
| [BUG-4969](bugs/BUG-4969-interconnect-book-download-progress-lost.md) | ✅ | ✅ | 从对端下书：EPUB 落地后进度看不到、卡片换位，后台任务里也看不到 |
| [BUG-4968](bugs/BUG-4968-flatpak-baseapp-state-dir-cross-fs.md) | ✅ | ✅ | CI flatpak-baseapp 未命中缓存时 flatpak-builder 报 state dir 与 target dir 不在同一文件系统 |
| [BUG-4967](bugs/BUG-4967-caption-strip-blank-tap-chrome.md) | ✅ | ✅ | Windows 阅读器顶部标题行空白处单击不唤出/收起悬浮控制栏 |
| [BUG-4966](bugs/BUG-4966-audiobook-first-seek-dropped-before-play.md) | — | — | 有声书刚打开时拖进度条拖不动，要先播一下才能拖 |
| [BUG-4965](bugs/BUG-4965-heavy-offload-followed-foreign-worktree-run.md) | 🚧 | 🚧 | heavy.dart 排队时「另一台机器接走」后跟随了别的工作区的 dist 运行，报出不属于本工作区的 PASSED |
| [BUG-4964](bugs/BUG-4964-android-security-malware-kill-misreport.md) | ✅ | ✅ | Android 安全组件按「恶意软件」杀进程被误报为闪退 |
| [BUG-4963](bugs/BUG-4963-anidb-encrypted-stale-tag-reply-key-mismatch.md) | ✅ | ✅ | AniDB 加密会话里迟到的旧 tag 回包被误判成 Key 不一致，哈希识别整轮停用 |
| [BUG-4962](bugs/BUG-4962-bound-session-lookup-switch.md) | ✅ | ✅ | 关掉 host 的「用这台服务器查词典」后，游戏串流 / 视频遥控查词恒无结果 |
| [BUG-4961](bugs/BUG-4961-ambient-animation-full-refresh-rate-gpu-cost.md) | ✅ | ✅ | 常驻装饰动画按屏幕刷新率逐帧重画：吉祥物光晕 / 主页背景开着时 4K 144 Hz 整窗持续合成，GPU 占用高 |
| [BUG-4960](bugs/BUG-4960-stats-overview-main-isolate-rust-core.md) | ✅ | ✅ | 统计中心「总览」页签在主 isolate 上有 90～250 ms 的同步段（大库） |
| [BUG-4959](bugs/BUG-4959-favorite-sentence-change-watch-rereads-on-any-pref-write.md) | ✅ | ✅ | 收藏句变更通知靠偏好表整表更新流，任何偏好写入都让播放页重读整串收藏 |
| [BUG-4958](bugs/BUG-4958-aggregate-sync-ui-isolate-anr.md) | ✅ | ✅ | 互联/云聚合同步在 UI isolate 上同步跑整份快照折叠与指纹，慢设备 ANR |
| [BUG-4957](bugs/BUG-4957-audiobook-concat-shuffle-order-quadratic.md) | ✅ | ✅ | TTS 朗读 / 多文件有声书建 ConcatenatingAudioSource 时 just_audio 默认 ShuffleOrder 逐个随机 List.insert，O(n²) 占满主线程到 ANR |
| [BUG-4956](bugs/BUG-4956-ios-popup-entries-fetch-status-zero-oom.md) | ✅ | ✅ | iOS 阅读器查词时 Out of Memory 闪退（词条拦截投递在 iOS 上恒失败 + 历史整表重写） |
| [BUG-4955](bugs/BUG-4955-android-dart-symbols.md) | ✅ | ✅ | Android 发布不留 Dart 调试信息，ANR 栈的 libapp.so pc 对不上源码 |
| [BUG-4954](bugs/BUG-4954-fushi-db-background-open-ioerr-no-recovery.md) | ✅ | ✅ | 探测开库过了、drift 后台连接撞上侧车 I/O 错误时不走恢复阶梯，启动落进通用错误屏 |
| [BUG-4953](bugs/BUG-4953-ios-update-kill-false-crash-report.md) | ✅ | ✅ | iOS 装新版时旧进程被系统结束，下次启动误报「意外退出」闪退 |
| [BUG-4952](bugs/BUG-4952-android-cf-verify-crash.md) | ✅ | ✅ | Android 点「网站验证」主进程立即闪退 |
| [BUG-4951](bugs/BUG-4951-mihon-async-interceptor-exception-crash.md) | ✅ | ✅ | 在线漫画取图失败后闪退：扩展拦截器抛非 IOException，OkHttp 异步线程重抛把进程带崩 |
| [BUG-4950](bugs/BUG-4950-srs-conflicts-same-count-quadratic-build.md) | ✅ | ✅ | 冲突中心每次重建都按条全表扫「同类」计数（O(n²)），几千条扣住的删除把主线程卡住数秒，iOS 退出被看门狗杀 |
| [BUG-4949](bugs/BUG-4949-srs-conflicts-page-quadratic-group-count.md) | ✅ | ✅ | iOS 同步冲突页扣住的删除上万条时 build 占住主线程数秒，被看门狗 0x8BADF00D 杀掉 |
| [BUG-4948](bugs/BUG-4948-srs-conflicts-label-n-plus-one.md) | ✅ | ✅ | 冲突中心逐条读实体名，大冲突量的库上整页重读 63 秒、内存翻倍，停在冲突页时意外退出 |
| [BUG-4947](bugs/BUG-4947-audio-source-row-stale-index-removeat.md) | ✅ | ✅ | 音频源对话框连点删除崩溃（RangeError @ List.removeAt） |
| [BUG-4946](bugs/BUG-4946-miui-onekeyclean-exit-misreport.md) | ✅ | ✅ | 小米 MIUI / HyperOS 一键清理（OneKeyClean）被误报为闪退 |
| [BUG-4945](bugs/BUG-4945-reader-panel-null-controller-after-renderer-death.md) | ✅ | ✅ | reader-panel-null-controller-after-renderer-death |
| [BUG-4944](bugs/BUG-4944-android-anr-surface-destroyed-raster-stack.md) | 🚧 | 🚧 | Android ANR：surfaceDestroyed 主线程等 raster 线程，ANR 摘要丢了被等线程的栈 |
| [BUG-4943](bugs/BUG-4943-main-thread-diagnostic-fsync-anr.md) | ✅ | ✅ | Android 后台 ANR：诊断标记在主线程同步 fsync |
| [BUG-4942](bugs/BUG-4942-browser-lookup-advanced-mining-resumes-video.md) | ✅ | ✅ | 内置浏览器查词点「高级制卡」后视频自动续播、字段预填缺例句 |
| [BUG-4941](bugs/BUG-4941-mpv-terminate-destroy-ui-thread-anr.md) | ✅ | ✅ | Android 播放失败后关闭播放页 ANR：mpv_terminate_destroy 在 UI 线程同步阻塞 |
| [BUG-4940](bugs/BUG-4940-popup-engine-bindings-tts-fallback.md) | ✅ | ✅ | 安卓 app 外查词 / 悬浮字幕查词的在线 TTS 兜底发音（Edge / Google 翻译）永远失败：弹窗进程没装引擎宿主装配 |
| [BUG-4939](bugs/BUG-4939-macos-global-lookup-entries-fetch-unintercepted.md) | ✅ | ✅ | macOS 应用外查词卡大结果词条取回地址原生不拦截，卡片停在上一次内容 |
| [BUG-4938](bugs/BUG-4938-reader-top-bar-leading-squeezes-title.md) | ✅ | ✅ | 小说阅读器顶部悬浮栏书名胶囊被左上角前置圆钮挤没 |
| [BUG-4937](bugs/BUG-4937-music-grid-layout-still-blocks.md) | ✅ | ✅ | music-grid-layout-still-blocks |
| [BUG-4936](bugs/BUG-4936-webkit18-ruby-start-margin-shift.md) | ✅ | ✅ | iOS 18 振假名压进基字（WebKit 18 把注音的负 margin-block-start 也算进位置） |
| [BUG-4935](bugs/BUG-4935-extension-popup-display-prefs-unsynced.md) | ✅ | ✅ | 浏览器扩展查词弹窗不跟随 App 的自动展开行数、词频聚合等显示偏好 |
| [BUG-4934](bugs/BUG-4934-extension-page-audio-csp.md) | ✅ | ✅ | 浏览器扩展在 X 等 CSP 严格的网站第一层查词没有单词发音 |
| [BUG-4933](bugs/BUG-4933-manga-overwrite-card-noop.md) | ✅ | ✅ | 漫画/PDF/音乐歌词页查词弹窗覆写 Anki 卡片静默无效 |
| [BUG-4932](bugs/BUG-4932-apple-widget-dark-background-grey.md) | ✅ | ✅ | iOS 主屏小组件深色模式底色比系统原生小组件灰亮 |
| [BUG-4931](bugs/BUG-4931-oled-reader-bg-not-black.md) | ✅ | ✅ | OLED 纯黑深色下阅读器底色不是黑色 |
| [BUG-4930](bugs/BUG-4930-lookup-page-back-with-keyboard-clears-query.md) | ✅ | ✅ | 查词页：键盘弹着时点导航栏「收起键盘」把输入和结果清空 |
| [BUG-4929](bugs/BUG-4929-audiobook-replay-before-play-gap-jumps-book-start.md) | ✅ | ✅ | 有声书开书未播放时「重播本句」/「下一句」落在句间静音就退回全书第一句 |
| [BUG-4928](bugs/BUG-4928-srs-deck-context-menu-at-row-end.md) | ✅ | ✅ | 复习牌组列表右键菜单弹在行的右端，不在鼠标处 |
| [BUG-4927](bugs/BUG-4927-manga-windows-scrollbars.md) | ✅ | ✅ | manga-windows-scrollbars |
| [BUG-4926](bugs/BUG-4926-item-menu-submenu-hover-gap.md) | ✅ | ✅ | 条目右键菜单「设置」子菜单：鼠标往右划向子菜单时收起，永远点不到 |
| [BUG-4925](bugs/BUG-4925-popup-swipe-closes-while-selecting.md) | ✅ | ✅ | 查词弹窗拖选区柄时横滑被当成滑动关闭 |
| [BUG-4924](bugs/BUG-4924-shinnku-b2-firewall-403.md) | ✅ | ✅ | 真红小站合集系列下载 galgamedownload.date 403 |
| [BUG-4923](bugs/BUG-4923-floating-ball-lens-consent-no-navigator.md) | ✅ | ✅ | 悬浮球截屏识字的 Google Lens 同意框弹不出来（context 之上没有 Navigator） |
| [BUG-4922](bugs/BUG-4922-android-audio-capture-killed-by-screen-ocr.md) | ✅ | ✅ | Android：开着 App 外内录时截屏识字会把内录停掉 |
| [BUG-4921](bugs/BUG-4921-continue-label-ordinal-not-episode-number.md) | ✅ | ✅ | 剧集页「继续看 第N集」用列表顺位号，与真实集号不符（只导入后半季时显示第1集而非第151集） |
| [BUG-4920](bugs/BUG-4920-ios-loopback-relay-reclaimed-port.md) | ✅ | ✅ | iOS 本地中继监听 socket 被回收后仍被复用，媒体服务器视频打不开 |
| [BUG-4919](bugs/BUG-4919-music-hidden-tracks-under-masthead.md) | ✅ | ✅ | 已移除的曲目等音乐二级页正文顶端被页头盖住 |
| [BUG-4918](bugs/BUG-4918-srs-conflicts-stale-held-keep.md) | ✅ | ✅ | 冲突页处理失败后列表不重读、处理中按钮仍可点：扣住的删除反复报 no such conflict |
| [BUG-4917](bugs/BUG-4917-manga-online-chapter-sidecar-restart.md) | ✅ | ✅ | 桌面 sidecar 重启后正在读的在线漫画章剩下的页全部失败 |
| [BUG-4916](bugs/BUG-4916-manga-page-enum-nas-junk.md) | ✅ | ✅ | 本地页图卷枚举把群晖 @eaDir 缩略图、__MACOSX 与 ._ 资源叉当成漫画页 |
| [BUG-4915](bugs/BUG-4915-manga-panel-failure-cached-detector-dup.md) | ✅ | ✅ | 漫画分镜检测：暂时性失败被两层缓存、检测器并发创建泄漏 ONNX session |
| [BUG-4914](bugs/BUG-4914-manga-download-pause-cancel-not-immediate.md) | ✅ | ✅ | 漫画下载的暂停 / 取消传不到在途请求，失败不分型一律退避 |
| [BUG-4913](bugs/BUG-4913-manga-series-refresh-lost-update.md) | ✅ | ✅ | 漫画作品页后台刷新覆盖刚开的订阅；下载状态旧读盖新读 |
| [BUG-4912](bugs/BUG-4912-media-server-download-no-resume.md) | ✅ | ✅ | Jellyfin / Emby / Plex 整片下载不能续传、无空闲超时，暂停或断网后从 0 重下 |
| [BUG-4911](bugs/BUG-4911-mpv-property-batch-rejections-silent.md) | ✅ | ✅ | mpv 属性批量下发有五份同形实现，mpv 拒绝写入不留任何痕迹 |
| [BUG-4910](bugs/BUG-4910-mining-queue-remote-stall-blocks-all.md) | ✅ | ✅ | 沉浸制卡全进程一条串行队列，一张远端断流的卡挡住后面所有卡 |
| [BUG-4909](bugs/BUG-4909-manga-lookup-restart-sentence-missing.md) | ✅ | ✅ | 小说「查词后从句首重播」在漫画阅读器不生效 |
| [BUG-4908](bugs/BUG-4908-manga-companion-lookup-no-pause.md) | ✅ | ✅ | 第二块屏上查词不会暂停漫画朗读 / 漫画有声 |
| [BUG-4907](bugs/BUG-4907-manga-audio-no-pause-on-lookup.md) | ✅ | ✅ | 漫画阅读器查词时朗读 / 漫画有声不自动暂停 |
| [BUG-4906](bugs/BUG-4906-manga-audio-page-turn-pulled-back.md) | ✅ | ✅ | 漫画有声播放中翻页 / 滚动，画面先被拉回前一页再翻回来 |
| [BUG-4905](bugs/BUG-4905-ai-cast-text-substitutions.md) | ✅ | ✅ | 小说和漫画 AI 标注未应用系列用词替换表 |
| [BUG-4904](bugs/BUG-4904-book-series-key-store-annotation.md) | ✅ | ✅ | 书店写法「卷号<系列名> (文库名)」的分卷导入后不归合集 |
| [BUG-4903](bugs/BUG-4903-home-desktop-continue-cut-edge-title-concat.md) | ✅ | ✅ | 首页（桌面）「继续」右侧卡被窗口切掉一半、标题拼接成「Re：ゼロ…1<Re：…」 |
| [BUG-4902](bugs/BUG-4902-home-phone-content-covered-by-navbar-sync-fab.md) | ✅ | ✅ | 首页（手机）复习卡被浮动导航栏压住、同步悬浮球盖住内容 |
| [BUG-4901](bugs/BUG-4901-collage-default-scattered-uneven-gaps.md) | ✅ | ✅ | 拼贴库页色块间距忽大忽小（没选过摆放时默认「散落」） |
| [BUG-4900](bugs/BUG-4900-collage-backdrop-cropped-hover-clipped.md) | ✅ | ✅ | 拼贴视频块背景剧照被两侧裁掉、悬停放大后右列块被内容区裁切 |
| [BUG-4899](bugs/BUG-4899-video-tag-chip-drag-reorder-lost.md) | ✅ | ✅ | 视频库标签条拖动排序在桌面鼠标下失效 |
| [BUG-4898](bugs/BUG-4898-book-title-hash-suffix.md) | ✅ | ✅ | 书架 / 漫画库卡片标题带文件名哈希后缀「[679fb7c9]」 |
| [BUG-4897](bugs/BUG-4897-library-switch-masthead-stale-frame.md) | ✅ | ✅ | 库页从「在线」切回「书架」：首帧大号页头压在旧滚动位置的内容上，点下去约 0.5 秒才切 |
| [BUG-4896](bugs/BUG-4896-games-tab-warm-popup-webview-recreated.md) | ✅ | ✅ | 切进 / 切出游戏 tab 每次销毁并冷建查词弹窗 WebView，卡 80～150 ms |
| [BUG-4895](bugs/BUG-4895-video-stutter-covered-dashboard-reload.md) | ✅ | ✅ | 视频从首页打开后播放掉帧：被播放页盖住的首页仪表盘每秒整批重载一次 |
| [BUG-4894](bugs/BUG-4894-anidb-all-bracket-fuzzy-candidates.md) | ✅ | ✅ | 全方括号文件名 `[K-ON!][04][BIG5]…` 待确认列表塞满只共享 `kon` 音节的无关作品 |
| [BUG-4893](bugs/BUG-4893-mascot-glow-starves-windows-input.md) | ✅ | ✅ | 吉祥物光晕开着冷启动：启动期 idle 任务让调度器空转，Windows 鼠标键盘全失灵 |
| [BUG-4892](bugs/BUG-4892-book-series-volume-not-last-ungrouped.md) | ✅ | ✅ | 卷号后面跟副标题、卷号前夹标签、『』特典册的分卷不归组，整套散在书架上 |
| [BUG-4891](bugs/BUG-4891-manga-ctc-body-column-dropped-as-ruby.md) | ✅ | ✅ | 本机 Manga CTC 把正文短列当注音删掉、把疏排竖排读成横排（漫画 OCR 丢列与串列乱码） |
| [BUG-4862](bugs/BUG-4862-cli-ignores-test-root-ctl-dir.md) | ✅ | ✅ | CLI 不认 FUSHI_TEST_ROOT，ctl 命令打到用户安装版 |
| [BUG-4861](bugs/BUG-4861-home-recent-cell-shadow-clipped.md) | ✅ | ✅ | home-recent-cell-shadow-clipped |
| [BUG-4860](bugs/BUG-4860-collage-remote-cover-shadow-mismatch.md) | ✅ | ✅ | collage-remote-cover-shadow-mismatch |
| [BUG-4859](bugs/BUG-4859-book-manga-import-view-no-drop-target.md) | 🚧 | 🚧 | 书 / 漫画导入视图画拖放虚线与悬停态，祖先链却没有落点，拖进来什么都不发生（IM2） |
| [BUG-4858](bugs/BUG-4858-import-network-subtitle-transports-mismatch.md) | ✅ | ✅ | 「添加来源 › 网络」副标题与本域真实可选传输不符（视频写只有 WebDAV，书/漫画/音乐漏 AList、音乐还写了 FTP，IM10） |
| [BUG-4857](bugs/BUG-4857-video-import-view-no-drop-target.md) | ✅ | ✅ | 视频导入视图画拖放虚线与悬停态，祖先链却没有落点，拖进来什么都不发生（IM2） |
| [BUG-4856](bugs/BUG-4856-srs-review-bottom-bar-backdrop-cut.md) | ✅ | ✅ | SRS 复习页底栏画不透明底板，页面背景（柔光等）在底部被截成白条 |
| [BUG-4855](bugs/BUG-4855-shell-rail-preview-overflow.md) | ✅ | ✅ | 外观设置「侧栏样式」两张预览卡画出 OVERFLOWED 红黄条 |
| [BUG-4854](bugs/BUG-4854-shell-grid-preview-blank.md) | ✅ | ✅ | 外观设置「封面网格」预览卡整块空白 |
| [BUG-4853](bugs/BUG-4853-rail-collapse-surface-gap.md) | ✅ | ✅ | 侧栏收起过渡中色块与内容区之间露出一条竖带（镂空脊舞台圆角贴在竖带外） |
| [BUG-4852](bugs/BUG-4852-video-danmaku-per-frame-repaint-blur.md) | ✅ | ✅ | 开弹幕后视频掉帧：弹幕无 key，队首出列让整屏弹幕文本重录、Impeller 模糊阴影全部重做 |
| [BUG-4851](bugs/BUG-4851-home-tab-switch-hidden-pages-rebuild.md) | ✅ | ✅ | 切 tab 时所有访问过的隐藏保活页跟着重建重排（外壳顶部让位挂在共同祖先上） |
| [BUG-4850](bugs/BUG-4850-fullscreen-settings-unmounts-home-body.md) | ✅ | ✅ | 没有自绘标题栏的平台进设置，正文连同全部保活 tab 被整棵卸载 |
| [BUG-4849](bugs/BUG-4849-lookup-srs-tabs-remount-on-every-entry.md) | ✅ | ✅ | 查词 / 复习 tab 每次切入整页重挂（16～94 ms），查词页还要拆建一次预热的查词 WebView |
| [BUG-4848](bugs/BUG-4848-hidden-keepalive-pages-rebuild-on-shared-state.md) | ✅ | ✅ | 回首页卡 100 ms：首页失效书列表 provider，藏着的书架与漫画书架各跟着整页重建四次 |
| [BUG-4847](bugs/BUG-4847-shelf-activation-swaps-remote-future-double-rebuild.md) | ✅ | ✅ | 每次切到书架，书架与藏着的漫画书架各整页重建两次（切回对账无条件换远端 future） |
| [BUG-4846](bugs/BUG-4846-lookup-module-gates-overlay.md) | ✅ | ✅ | 查词模块关闭时 galgame 查词不弹卡、应用外悬浮球缺截屏识字/应用外查词 |
| [BUG-4845](bugs/BUG-4845-dictionary-inflection-cross-language.md) | ✅ | ✅ | 英语查词 My→M、Our→O、One→On 排在原词前面：变形规则不分语言 + 排序先比预处理步数 |
| [BUG-4844](bugs/BUG-4844-book-cover-undo-backup-pruned-by-source-mtime.md) | ✅ | ✅ | book-cover-undo-backup-pruned-by-source-mtime |
| [BUG-4843](bugs/BUG-4843-linux-server-glibc-baseline.md) | ✅ | ✅ | Linux 服务端 CI 包原生库要 GLIBC_2.43，超出 README 声明的 glibc ≥ 2.35 |
| [BUG-4842](bugs/BUG-4842-series-wall-wheel-scroll-rebake.md) | ✅ | ✅ | 视频系列墙滚轮滚动卡顿：每档滚轮把整屏封面面重新离屏烘焙 |
| [BUG-4841](bugs/BUG-4841-epub-import-parse-failure-leaves-staging-dir.md) | ✅ | ✅ | EPUB 导入解析失败时书库根下的 .tmp-* 解压目录永久残留，崩溃留下的 .tmp-* / .bak-* 也没人清 |
| [BUG-4840](bugs/BUG-4840-manga-import-book-dir-not-owned.md) | ✅ | ✅ | 漫画导入直接往书目录里写、失败回滚无条件删目录：会删掉同名并发导入或孤儿书的目录；暂存在系统临时目录 |
| [BUG-4839](bugs/BUG-4839-vn-synthetic-book-cue-hit-null.md) | ✅ | ✅ | VN 模式下合成书（SRT / VTT / LRC）中键与「从此句播放」拿不到句子 |
| [BUG-4838](bugs/BUG-4838-embedded-text-sub-extract-killed-on-slow-disk.md) | ✅ | ✅ | 视频文本内封字幕抽取按总时长强杀：慢盘上一直在读的 ffmpeg 被杀、再整轨重读一次，最后提示「图形或不支持的轨」 |
| [BUG-4837](bugs/BUG-4837-concurrent-same-title-import-deletes-winner-dir.md) | ✅ | ✅ | 并发导入同名书，后一次把前一次的书目录换掉再删掉，留下指向空目录的行 |
| [BUG-4836](bugs/BUG-4836-seamless-start-failure-claims-boundary-forever.md) | ✅ | ✅ | 无缝衔接启动失败后三条边界换章通道被永久认领，这一章里翻不到下一章 |
| [BUG-4835](bugs/BUG-4835-source-scan-leftovers-after-kill-and-book-abort.md) | ✅ | ✅ | 来源扫描被杀后留下临时来源行与临时目录；一本坏书中断整批书导入且不删临时目录 |
| [BUG-4834](bugs/BUG-4834-web-mine-host-machine-playhead-persisted.md) | ✅ | ✅ | 制卡交接页把机器驱动的播放头写成本书续播点，并在开跑前后计观看 |
| [BUG-4833](bugs/BUG-4833-manga-source-index-lost-when-scan-killed.md) | ✅ | ✅ | 漫画来源索引只在扫描结束时落盘，中途被杀后同名卷再导一份 Vol 1 (3) |
| [BUG-4832](bugs/BUG-4832-web-mine-queue-yield-marked-navigate-timeout.md) | ✅ | ✅ | 空闲自动制卡正在换视频时用户回来，那一行被永久标成 navigate_timeout |
| [BUG-4831](bugs/BUG-4831-source-scan-junk-entries-and-unreadable-subdir.md) | ✅ | ✅ | 来源扫描把 ._ 资源叉 / 回收站文件当媒体入库，一个读不了的子目录让整次扫描失败 |
| [BUG-4830](bugs/BUG-4830-lnreader-state-read-failure-overwrites.md) | ✅ | ✅ | LNReader 的 state.json / 插件存储读失败被当成空，下一次写盘把已装插件、仓库和登录态整份盖掉 |
| [BUG-4829](bugs/BUG-4829-web-mine-queue-round-throw-no-finish.md) | ✅ | ✅ | 网页视频制卡队列一轮中途抛异常时不收尾：交接页回不去、后台制卡页不关、调度器停在「在跑」 |
| [BUG-4828](bugs/BUG-4828-kavita-page-image-whole-request-timeout.md) | ✅ | ✅ | Kavita 页图 / 封面用整请求超时且不中止，慢链路大页图必失败；同步路径吞掉的失败不留日志 |
| [BUG-4827](bugs/BUG-4827-manga-ocr-reopen-recovery-misses-system-ocr-cache.md) | ✅ | ✅ | 重开书恢复增量 OCR 结果时漏掉系统 OCR 的逐页缓存 |
| [BUG-4826](bugs/BUG-4826-anki-video-template-corrupt-backup-blocks-apply-restore.md) | ✅ | ✅ | Anki 视频模板：备份目录里一个坏文件让应用 / 恢复全挂 |
| [BUG-4825](bugs/BUG-4825-audiobook-position-stamp-not-atomic.md) | ✅ | ✅ | 有声书播放位置与时间戳分两次提交，中间可被同步的比较后写入插队 |
| [BUG-4824](bugs/BUG-4824-reader-tap-lookup-selection-state-after-await.md) | ✅ | ✅ | 点词查词的选区范围 / 章号写在 await 查词之后，查词在飞时是新旧混合态，连点两词会留下与弹窗不符的范围 |
| [BUG-4823](bugs/BUG-4823-media-server-launch-double-timeout.md) | ✅ | ✅ | 媒体服务器从库行起播：服务器不可达时条目详情连等两轮超时才进失败页，可达时同一份详情串行取三次 |
| [BUG-4822](bugs/BUG-4822-youtube-egress-down-waits-full-client-chain.md) | ✅ | ✅ | YouTube 出口不通时要把 5 个 client 挨个等满（约 65 秒）才报错 |
| [BUG-4821](bugs/BUG-4821-video-subtitle-edit-saved-under-new-source.md) | ✅ | ✅ | 字幕手改的存储键在输入框关闭后才取：编辑期间换了字幕源，改动存到新源名下 |
| [BUG-4820](bugs/BUG-4820-video-move-detection-rebinds-unrelated-file.md) | ✅ | ✅ | 视频「搬家」判定只凭同名 + 旧文件不在，删旧剧再放进同名新文件会把旧行错绑到新文件 |
| [BUG-4819](bugs/BUG-4819-lnreader-chapter-images-no-cloudflare-cookie.md) | ✅ | ✅ | 小说在线源章节插图不带 Cloudflare 放行 cookie 与 Accept，过了验证的站点插图仍被拦，且丢图不留痕 |
| [BUG-4818](bugs/BUG-4818-web-video-session-dispose-stale-cookie-copyback.md) | ✅ | ✅ | 关掉原生播放器网页档时，把内置档罐里的旧 cookie 整批盖回浏览器共享罐 |
| [BUG-4817](bugs/BUG-4817-interconnect-ocr-resume-cache-never-hits.md) | ✅ | ✅ | 互联主机代跑 OCR：取消后重传同卷，保留的逐页断点缓存一页也命中不了 |
| [BUG-4816](bugs/BUG-4816-manga-split-large-panel-rows-dead.md) | ✅ | ✅ | 分镜大格按行切是死代码：文字框上下排列时被切成竖条 |
| [BUG-4815](bugs/BUG-4815-manga-ocr-lens-fill-missing-adopts-other-engine-pages.md) | ✅ | ✅ | Lens 只补缺页时把别的引擎写的整卷产物收作自己的结果，系统 OCR 取消还会写出半卷占位产物 |
| [BUG-4814](bugs/BUG-4814-scrape-sweep-plan-failure-swallowed.md) | ✅ | ✅ | 后台补刮计划失败被吞成空清单：待确认提醒条凭空消失且无日志 |
| [BUG-4813](bugs/BUG-4813-video-mine-queue-exit-retries-failed.md) | ✅ | ✅ | 看完再制卡：每次退出播放页都把写入失败的暂存卡再写一遍，写完的行永不出表 |
| [BUG-4812](bugs/BUG-4812-srs-card-video-clip-load-error-hangs-sequence.md) | ✅ | ✅ | SRS 卡面视频片段加载不了时不落占位，等它播完的复习音频序列永远不返回 |
| [BUG-4811](bugs/BUG-4811-reader-cue-highlight-future-unhandled.md) | ✅ | ✅ | 阅读器 cue 变更回调里放飞的高亮 Future 不接错误，WebView 销毁中抛出的异常成为未处理的异步错误 |
| [BUG-4810](bugs/BUG-4810-audiobook-swap-deletes-old-before-copy.md) | ✅ | ✅ | 换音频 / 换字幕先删旧副本再拷新文件，拷贝中途失败后库里指着已删除的文件 |
| [BUG-4809](bugs/BUG-4809-online-novel-chapter-char-count-stale.md) | 🚧 | ✅ | 在线小说书取章后内存字数不刷新，统计与进度按占位页算 |
| [BUG-4808](bugs/BUG-4808-paged-settle-pixel-writeback-clobbers-late-image-reanchor.md) | ✅ | ✅ | 分页恢复落点后的 16ms settle 与揭示后的下一帧重写把旧像素位置写回，盖掉期间的迟到图片重锚 / 用户翻页 |
| [BUG-4807](bugs/BUG-4807-reader-exit-awaits-tracking-report.md) | ✅ | ✅ | 阅读器关书（返回键）等着追踪上报，未映射的书会等一次站点搜索 |
| [BUG-4806](bugs/BUG-4806-interconnect-video-push-missing-file-noise.md) | ✅ | ✅ | 互联视频同步：host 已有的视频本地文件不在时每轮都报一条 local file missing |
| [BUG-4805](bugs/BUG-4805-video-hls-quality-probe-bypasses-app-proxy.md) | ✅ | ✅ | HLS 画质探测用顶层 http.get，不走应用代理，需代理的网络下画质菜单静默消失 |
| [BUG-4804](bugs/BUG-4804-android-pip-episode-switch-not-seeded.md) | ✅ | ✅ | Android 系统画中画里本地换集（含自动连播），新页不认领 PiP 状态：小窗里画出整套常规 chrome |
| [BUG-4803](bugs/BUG-4803-graphic-sub-region-extract-cancel-first-caller-owned.md) | ✅ | ✅ | 图形字幕位图时间表抽取的取消权归第一个调用方：本地文件由控制器发起时取消不了，换集 / 退出后 ffmpeg 仍把整个文件读完 |
| [BUG-4802](bugs/BUG-4802-subtitle-search-multiselect-contract.md) | ✅ | ✅ | 本集字幕面板多选：全选无视筛选、重搜不清勾选、多选态点行仍直接下载并关页、部分失败的原因与已落盘文件随关页丢失 |
| [BUG-4801](bugs/BUG-4801-ocr-atomic-write-fixed-tmp-name-concurrent-writers.md) | ✅ | ✅ | 漫画 OCR 逐页缓存的原子写用固定名 .tmp，并发写同一页时互相覆盖 |
| [BUG-4800](bugs/BUG-4800-manga-ocr-cancel-frees-slot-before-isolate-exit.md) | ✅ | ✅ | 漫画 OCR 取消 / 暂停后 isolate 还没退出就释放并发名额，新旧任务同时占模型内存 |
| [BUG-4799](bugs/BUG-4799-subtitle-search-reentrancy-stuck.md) | ✅ | ✅ | 本集字幕面板搜索可重入且无代次：迟到的旧一轮覆盖新结果；保存 key 抛错后搜索钮永久禁用；合集面板批量途中回车重搜清掉行状态 |
| [BUG-4798](bugs/BUG-4798-desktop-legacy-encoding-subtitle-unreadable.md) | ✅ | ✅ | 桌面三端与无头服务端读 CP932 / GBK / Big5 / EUC-JP 字幕整份变成 U+FFFD |
| [BUG-4797](bugs/BUG-4797-feedback-files-share-video-ip-quota.md) | ✅ | ✅ | 样本文件与录屏共用每 IP 每天 200 MiB 额度，满额样本文件仍会被 429 挤掉 |
| [BUG-4796](bugs/BUG-4796-disc-back-double-press-repeat-topmenu.md) | ✅ | ✅ | 原盘正片快速连按两次返回会重复发 topMenu，第二次失败会整盘退出 |
| [BUG-4795](bugs/BUG-4795-disc-back-to-menu-transient-error-exits.md) | ✅ | ✅ | 原盘正片按返回回盘菜单时，任何暂时性错误都会让整个原盘会话退出 |
| [BUG-4794](bugs/BUG-4794-subtitle-panel-favorites-filter-width-wasted.md) | ✅ | ✅ | 经典版式字幕列表收藏档的筛选分段被截到剩余宽度一半，收藏计数用不满的宽度空着 |
| [BUG-4793](bugs/BUG-4793-server-admin-update-config-mutates-before-save.md) | ✅ | ✅ | 服务端 AdminContext.updateConfig 写盘前就换了内存配置：config.yaml 写失败时内存与文件分家，BUG-4763 的档位回滚也因此不触发 |
| [BUG-4792](bugs/BUG-4792-cross-app-audio-consent-destroy-busy.md) | ✅ | ✅ | 跨应用语音授权页被系统以非 finishing 方式销毁后，start 永远挂着，之后每次开启都回 busy |
| [BUG-4791](bugs/BUG-4791-cross-app-audio-provider-rpc-main-thread.md) | ✅ | ✅ | 应用外查词取跨应用语音快照时，跨进程 RPC 与约 2.9MB 写盘压在查词窗平台主线程上 |
| [BUG-4790](bugs/BUG-4790-screen-ocr-dart-recognition-no-cancel.md) | ✅ | ✅ | Android 截屏识字交给 Dart 识别期间没有取消出口，识别慢时悬浮球一直藏着 |
| [BUG-4789](bugs/BUG-4789-screen-ocr-engine-destroyed-orphan-dart-reply.md) | ✅ | ✅ | 截屏识字等 Dart 回话时主引擎被销毁，挂起的回话永远不来，流程锁不解、悬浮球一直藏着 |
| [BUG-4788](bugs/BUG-4788-screen-ocr-lens-consent-desktop-wording-on-android.md) | ✅ | ✅ | Android 截屏识字的 Google Lens 同意框照搬桌面文案，手机上写着「整块显示器」 |
| [BUG-4787](bugs/BUG-4787-screen-ocr-card-frame-deleted-before-mining.md) | ✅ | ✅ | 截屏识字：查词窗打开后又截了一次屏，Android 定格帧文件被清掉，这张卡静默不带图 |
| [BUG-4786](bugs/BUG-4786-feedback-dev-save-file-macos.md) | ✅ | ✅ | 处理台另存样本文件在 macOS 上必定失败 |
| [BUG-4785](bugs/BUG-4785-feedback-pending-file-missing-name.md) | ✅ | ✅ | 待传样本文件缺原文件名旁注时用假名上传、被服务端拒收后丢掉 |
| [BUG-4784](bugs/BUG-4784-feedback-video-upload-after-files.md) | ✅ | ✅ | 反馈视频排在样本文件后上传，共用每 IP 每天额度被 429 挤掉 |
| [BUG-4783](bugs/BUG-4783-video-fingerprint-inflight-dedupe.md) | ✅ | ✅ | host 端视频指纹没有在途去重：同一文件并发请求各自整文件算一遍 SHA-256 |
| [BUG-4782](bugs/BUG-4782-remote-fingerprint-unavailable-404-bypass.md) | ✅ | ✅ | 新 host 算指纹失败也回 404，client 当成老 host 直接放行，绕过字节核验 |
| [BUG-4781](bugs/BUG-4781-subtitle-panel-effects-toggle-clipped.md) | ✅ | ✅ | 经典版式字幕列表收藏档里「显示特效字幕」开关被挤出可视区，窄面板要横向拖才看得到 |
| [BUG-4780](bugs/BUG-4780-srs-text-import-progress-stop-empty-decks.md) | ✅ | ✅ | 文本导入纯更新时进度一直是 0、点不了停止；叫停后牌组列新建的牌组留成空牌组 |
| [BUG-4779](bugs/BUG-4779-srs-browse-source-sort-episode-split.md) | ✅ | ✅ | 复习卡浏览按出处列排序时同一部番的笔记被别作同名集拆散，与出处视图的集顺序不一致 |
| [BUG-4778](bugs/BUG-4778-srs-text-import-batch-failure-leaves-new-decks.md) | ✅ | ✅ | 文本导入某一批落库抛异常时这一批刚建的牌组留成空牌组 |
| [BUG-4777](bugs/BUG-4777-overwrite-snapshot-retention-stamp-failure.md) | ✅ | ✅ | 覆盖前快照钉修改时间失败会按旧库时间提前删快照 |
| [BUG-4776](bugs/BUG-4776-overwrite-snapshot-preview-sync-probe-ui.md) | ✅ | ✅ | 覆盖前快照预览在 UI isolate 上同步检查书和视频文件 |
| [BUG-4775](bugs/BUG-4775-merge-audiobook-pos-ignores-tombstone.md) | ✅ | ✅ | 合并与快照恢复的有声书进度不受墓碑与排除过滤 |
| [BUG-4774](bugs/BUG-4774-srs-deck-settings-reload-drops-edits.md) | ✅ | ✅ | 牌组设置页点「立即优化 / 恢复默认参数 / 子牌组继承」后重读，静默盖掉没保存的编辑、按返回也不再拦 |
| [BUG-4773](bugs/BUG-4773-srs-limit-unit-legacy-count-stale-after-log-sync.md) | ✅ | ✅ | 存量单位提醒计数按内容指纹缓存，只同步进来旧复习日志时不刷新 |
| [BUG-4772](bugs/BUG-4772-licenses-7zip-not-in-native-registry.md) | ✅ | ✅ | 随包的 7-Zip（7z.exe / 7z.dll，含 unRAR 派生代码）没进应用内原生许可清单 |
| [BUG-4771](bugs/BUG-4771-shell-thumbs-host-job-window.md) | ✅ | ✅ | 缩略图宿主进程先启动后入内存 job、入 job 失败照跑，并发宿主无总内存上限 |
| [BUG-4770](bugs/BUG-4770-music-album-track-row-no-touch-menu.md) | ✅ | ✅ | 专辑页本地曲目行在触屏上打不开曲目菜单（加入队列 / 加入歌单 / 从音乐库移除只有右键入口） |
| [BUG-4769](bugs/BUG-4769-music-track-blocks-no-touch-menu.md) | ✅ | ✅ | 色块样式曲目格在触屏上打不开曲目菜单（多选 / 从歌单移除 / 加入队列等只有右键入口） |
| [BUG-4768](bugs/BUG-4768-music-local-track-row-no-touch-menu.md) | ✅ | ✅ | 触屏上本地曲目行打不开菜单：歌曲 / 艺人 / 歌单页进不了多选、点不到「从这个歌单移除」 |
| [BUG-4767](bugs/BUG-4767-music-stage-lyrics-blur-pref-stale.md) | ✅ | ✅ | MV / 卡拉 OK 舞台页歌词用 ref.read 读「模糊非当前行」，页面开着时改了偏好不刷新 |
| [BUG-4766](bugs/BUG-4766-frame-cover-preview-concurrent-ffmpeg.md) | ✅ | ✅ | 挑帧封面弹窗连点微调会并发起多个 ffmpeg 抽帧 |
| [BUG-4765](bugs/BUG-4765-lyrics-zlib-bomb-unbounded.md) | ✅ | ✅ | KRC / 加密 QRC 解压没有明文上限，构造的歌词文件或插件结果能把内存撑爆导致闪退 |
| [BUG-4764](bugs/BUG-4764-qrc-kana-ideograph-count-mismatch.md) | ✅ | ✅ | QRC 注音轨汉字计数口径和来源不一致（〇 〆 等），整首歌的注音全部丢失 |
| [BUG-4763](bugs/BUG-4763-server-srs-put-rwkv-not-atomic.md) | ✅ | ✅ | 服务端 admin PUT 同时改 RWKV 档位与别的复习配置时不原子：档位文件写不进去时报 500，但其它字段已经生效 |
| [BUG-4762](bugs/BUG-4762-cover-meta-store-zone-hang.md) | ✅ | ✅ | CoverMetaStore 共享加载 / 写锁建在发起者 Zone 里，那个 Zone 停摆后同目录读写全部永久挂住 |
| [BUG-4761](bugs/BUG-4761-cross-app-audio-stop-purge-race.md) | ✅ | ✅ | 跨应用语音缓存停止时清不干净：清扫后还能落下新快照，句子音频临时目录在进程被杀后留在缓存里 |
| [BUG-4760](bugs/BUG-4760-subtitle-per-char-effect-quadratic.md) | ✅ | ✅ | 逐字拆开歌词的特效标记是两两比较，单字事件多又长时间同屏时解析 ASS 退化成 O(N²) |
| [BUG-4759](bugs/BUG-4759-lnreader-kakuyomu-list-covers.md) | ✅ | ✅ | LNReader kakuyomu 热门 / 搜索列表无封面、详情页才有 |
| [BUG-4758](bugs/BUG-4758-ios-asr-jetsam-memory-gate.md) | ✅ | ✅ | iOS 视频页生成字幕被 jetsam 杀（ASR 内存门槛只在 Android 生效） |
| [BUG-4757](bugs/BUG-4757-miui-screenoff-cpu-kill-reported-as-crash.md) | ✅ | ✅ | MIUI 熄屏耗电检查杀进程（ScreenOffCPUCheckKill）被当成闪退 |
| [BUG-4756](bugs/BUG-4756-lapis-selection-text-yield-empty.md) | ✅ | ✅ | Lapis 下选中弹窗释义后制卡，SelectionText 是空的 |
| [BUG-4755](bugs/BUG-4755-disc-title-back-exits-session.md) | ✅ | ✅ | 原盘正片阶段按返回越级退出整个原盘会话，应先回盘菜单 |
| [BUG-4754](bugs/BUG-4754-manga-series-key-episode-suffix.md) | ✅ | ✅ | 漫画「第N話 前編 [hash]」按话发布的各话没并成系列合集 |
| [BUG-4753](bugs/BUG-4753-nested-lookup-webkit-zoom-hit-offset.md) | ✅ | ✅ | 嵌套查词：macOS 查词页点释义里的字查到相邻的字（WebKit 旧 zoom 坐标系 + 沙箱取字半字偏移） |
| [BUG-4752](bugs/BUG-4752-open-with-confused-deputy.md) | ✅ | ✅ | 用其他应用打开 / 分享导入替发起方读它无权读的 content:// URI（confused deputy） |
| [BUG-4751](bugs/BUG-4751-ja-i18n-english-fallback.md) | ✅ | ✅ | 日语界面外观设置与导航速览卡大量文案仍是英文回退 |
| [BUG-4749](bugs/BUG-4749-srs-swipe-follow-jitter.md) | ✅ | ✅ | 复习页横向滑动评分时卡面来回抖动（WebView 卡面页内坐标随跟手平移反馈进位移） |
| [BUG-4748](bugs/BUG-4748-video-batch-delete-n-plus-one.md) | ✅ | ✅ | 视频库批量删一万多条「像没删」——删除链逐条 N+1 + 无进度反馈 |
| [BUG-4747](bugs/BUG-4747-ext-mining-queue-persist.md) | ✅ | ✅ | 浏览器扩展制卡入队提示成功但队列没真正落盘，攒到十几条后丢卡 |
| [BUG-4746](bugs/BUG-4746-reader-ruby-snap-covered-char.md) | ✅ | ✅ | 小说查词：义训 ruby 段内靠后的字（じょうろ鼬 的鼬）点不到 |
| [BUG-4745](bugs/BUG-4745-lyrics-margin-left-right-swapped.md) | ✅ | ✅ | 歌词模式横排左右边距写反 |
| [BUG-4744](bugs/BUG-4744-android-exit-fgs-trim-background.md) | ✅ | ✅ | android-exit-fgs-trim-background |
| [BUG-4743](bugs/BUG-4743-anime-match-title-truncation.md) | ✅ | ✅ | anime-match-title-truncation |
| [BUG-4742](bugs/BUG-4742-youtube-secondary-caption-tracks.md) | ✅ | ✅ | youtube-secondary-caption-tracks |
| [BUG-4741](bugs/BUG-4741-work-profile-dict-engine-load.md) | ✅ | ✅ | 书籍指定配置后查不到词：引擎装载集合只看激活配置 |
| [BUG-4740](bugs/BUG-4740-android-share-copy-main-thread-anr.md) | ✅ | ✅ | Android 分享在主线程同步拷贝整份文件导致 ANR |
| [BUG-4739](bugs/BUG-4739-manga-spread-seam.md) | ✅ | ✅ | 漫画双页模式两页之间有一条细缝 |
| [BUG-4738](bugs/BUG-4738-mihon-android-host-appinfo.md) | ✅ | ✅ | Android Mihon 宿主缺 eu.kanade.tachiyomi.AppInfo，MangaDex 等调用它的扩展 NoClassDefFoundError |
| [BUG-4737](bugs/BUG-4737-browser-adblock-cold-engine.md) | ✅ | ✅ | 内置浏览器广告拦截在联网刷新过期列表期间整页失效 |
| [BUG-4736](bugs/BUG-4736-fsrs7-crate-release.md) | ✅ | ✅ | fsrs 依赖从钉 git rev 切到 crates.io 7.0.0；升级 rev 后旧参数组被当成不认识的版本、自动优化永久停掉 |
| [BUG-4735](bugs/BUG-4735-fab-extended-label-overflow.md) | ✅ | ✅ | 详情页「继续观看」扩展 FAB 长标题画出按钮外、不省略（MD3） |
| [BUG-4734](bugs/BUG-4734-srs-fushi-defs-image-tap.md) | ✅ | ✅ | 复习页 Fushi 卡片释义里的词典插图点按不能放大 |
| [BUG-4733](bugs/BUG-4733-source-review-banner-compact-height.md) | ✅ | ✅ | Android 横屏手机上卡片来源回看横幅固定两行，占顶部约 1/5 画面高度 |
| [BUG-4732](bugs/BUG-4732-apple-music-stale-user-token.md) | ✅ | ✅ | macOS Apple Music 重新授权后一直用作废的 Music-User-Token，资料库 403 |
| [BUG-4731](bugs/BUG-4731-ai-models-upstream-metadata.md) | ✅ | ✅ | AI 提供方选模型时丢掉上游给的显示名 / 收图能力 / 单价，只能手填 |
| [BUG-4730](bugs/BUG-4730-macos-exit-mpv-callback-after-engine-shutdown.md) | ✅ | ✅ | 桌面退出时引擎先于 libmpv 回调收尾，mpv 核心线程回调进已释放跳板崩溃 |
| [BUG-4729](bugs/BUG-4729-miui-swipeupclean-exit-misreport.md) | ✅ | ✅ | 小米 MIUI / HyperOS 在最近任务里划掉（SwipeUpClean）被误报为闪退 |
| [BUG-4728](bugs/BUG-4728-epub-english-default-vertical.md) | ✅ | ✅ | 英文 EPUB 未声明排版方向时被套成全局竖排，拉丁字母整行侧躺 |
| [BUG-4727](bugs/BUG-4727-game-scrape-cross-source-same-title.md) | ✅ | ✅ | 游戏批量刮削把跨源同名当成歧义，Bangumi 与 VNDB 都收录的作品刮不出封面 |
| [BUG-4726](bugs/BUG-4726-srs-main-dict-toggle-fill.md) | ✅ | ✅ | 复习卡背面主词典收起按钮带底色并顶出词典卡圆角 |
| [BUG-4725](bugs/BUG-4725-windows-taskbar-activation-starved-by-deferred-task.md) | ✅ | ✅ | 任何真实常驻动画 + idle 任务让调度器零延迟空转，任务栏点 Fushi 唤不到前台（BUG-4387 复发） |
| [BUG-4724](bugs/BUG-4724-card-source-remote-open-no-feedback.md) | ✅ | ✅ | 点卡片来源跳互联 host 上的视频时等拉清单期间毫无反馈，像点坏了 |
| [BUG-4723](bugs/BUG-4723-lyrics-source-lrclib-reorder.md) | ✅ | ✅ | 歌词来源列表 LRCLIB 固定排第一，不能和插件一起排序 |
| [BUG-4722](bugs/BUG-4722-cupertino-doubled-library-headers.md) | ✅ | ✅ | Cupertino 下外壳标题条与库页页头大字重复显示页名 |
| [BUG-4721](bugs/BUG-4721-local-audio-forvo-null-reading-excluded.md) | ✅ | ✅ | 本地发音库精确读音查询排除 reading 为 NULL 的行，日语 Forvo 发音不显示 |
| [BUG-4720](bugs/BUG-4720-popup-srs-badge-open-card-rule.md) | ✅ | ✅ | 制完卡当下与重开弹窗后「打开卡片」跳到不同笔记 |
| [BUG-4719](bugs/BUG-4719-ext-overlapping-cues.md) | ✅ | ✅ | 浏览器扩展：ASS 字幕两句时间重叠时覆盖层只显示一句 |
| [BUG-4718](bugs/BUG-4718-audiobook-pointer-seek-focus-loss.md) | ✅ | ✅ | audiobook-pointer-seek-focus-loss |
| [BUG-4717](bugs/BUG-4717-manga-context-menu-image-hit-page.md) | ✅ | ✅ | 漫画双页跨页右键「复制 / 保存 / 分享图片」「设为封面」作用于当前跨页主页而不是右键落点那一页 |
| [BUG-4716](bugs/BUG-4716-onboarding-music-module.md) | ✅ | ✅ | 新手引导的功能模块方格没有音乐，向导既不出方格也不写 module_music_enabled |
| [BUG-4715](bugs/BUG-4715-header-sort-menu-anchor-follows-trigger.md) | ✅ | ✅ | 库页排序菜单不从排序按钮下方弹出而是弹在页头动作组右下角 |
| [BUG-4714](bugs/BUG-4714-web-video-dom-lookup-mine-no-media.md) | ✅ | ✅ | 网页播放器窗口宿主档 DOM 字幕点词制卡丢失锚点 cue，静默出无画面无音频的纯字段卡 |
| [BUG-4713](bugs/BUG-4713-popup-bottom-dock-per-module.md) | ✅ | ✅ | 底部停靠删掉「仅在小说中」特例，改为每个模块独立可选 |
| [BUG-4712](bugs/BUG-4712-fushiplug-drag-import.md) | ✅ | ✅ | .fushiplug 插件包拖进插件管理 / 音源 / 歌词来源 / 追踪插件页毫无反应，只能走文件选择器 |
| [BUG-4711](bugs/BUG-4711-ext-youtube-caption-default-wrong-lang.md) | ✅ | ✅ | 扩展 YouTube 默认挂无关语言的字幕轨；手动选的轨取不到时永远停在「选中加载」 |
| [BUG-4710](bugs/BUG-4710-srs-browse-has-audio-ignores-inline-audio.md) | ✅ | ✅ | SRS 浏览健康条把视频片段卡都算成「缺单词音频」 |
| [BUG-4709](bugs/BUG-4709-manga-topbar-full-width.md) | ✅ | ✅ | 漫画阅读器顶栏在桌面宽屏限宽 1080 居中，与小说全宽顶栏不一致 |
| [BUG-4708](bugs/BUG-4708-download-summary-legacy-rate.md) | ✅ | ✅ | 下载中心合计速度不计入磁力 / 外部来源（legacy 番剧下载计划）行的实时速率 |
| [BUG-4707](bugs/BUG-4707-screen-ocr-lookup-line-wrap.md) | ✅ | ✅ | 截屏识字点字查词只扫被点那一行，折行处把词截断 |
| [BUG-4706](bugs/BUG-4706-library-import-shelf-tab-dead.md) | ✅ | ✅ | 书库导入页点左上角「书架」回不去，仍停在导入页 |
| [BUG-4705](bugs/BUG-4705-android-system-ocr-full-res-decode.md) | ✅ | ✅ | Android 系统 OCR 全分辨率解码在主线程、无上限，大图闪退；无 GMS 被报成识别失败 |
| [BUG-4704](bugs/BUG-4704-manga-4k-page-image-memory.md) | ✅ | ✅ | 漫画阅读器打开 4K 页图卷内存暴涨闪退 |
| [BUG-4703](bugs/BUG-4703-library-arrangement-default-dirty.md) | ✅ | ✅ | 外观页「色块摆放」恢复默认对照旧默认：全新安装（封面网格）就标已改过，恢复默认反把网格下色块分区写成散落 |
| [BUG-4702](bugs/BUG-4702-online-manga-ignores-download-root.md) | ✅ | ✅ | 在线漫画不跟随下载目录设置，删书后已下载章节无法重新入库 |
| [BUG-4701](bugs/BUG-4701-overwrite-import-unrecoverable-library.md) | ✅ | ✅ | 覆盖导入把书库换掉后无法找回：覆盖前快照成功即删、书文件成孤儿目录无法重新登记 |
| [BUG-4700](bugs/BUG-4700-manga-import-staging-copy-doubles-disk.md) | ✅ | ✅ | 漫画导入从暂存目录拷贝进书目录，大包磁盘峰值是包体积的三倍 |
| [BUG-4699](bugs/BUG-4699-epub-parse-whole-file-in-memory.md) | ✅ | ✅ | EPUB（含纯图漫画）导入整本读进内存并缓存全部解压内容，2 GiB 以上必然内存耗尽 |
| [BUG-4698](bugs/BUG-4698-recommended-pack-import-overwrites-library.md) | ✅ | ✅ | 导入推荐包后漫画和小说全没了（推荐包走通用导入框、默认覆盖） |
| [BUG-4697](bugs/BUG-4697-bluray-menu-loop-picked-as-main-feature.md) | ✅ | ✅ | 蓝光盘的菜单背景循环被选成正片，真正的正片反成特典 |
| [BUG-4696](bugs/BUG-4696-mixed-works-playlist-collection-scraped-as-one.md) | ✅ | ✅ | 装着不同作品的清单合集被当成一部作品去识别 |
| [BUG-4695](bugs/BUG-4695-disc-scrape-title-candidates-use-bdmv-dirs.md) | ✅ | ✅ | 原盘作品拿 `PLAYLIST` / `BDMV` 和带卷标的盘名去搜，换回一屏无关候选 |
| [BUG-4694](bugs/BUG-4694-native-licenses-git-symlink-placeholder.md) | ✅ | ✅ | 原生许可生成器在 core.symlinks=false 的 git 检出里把符号链接许可文件读成目标路径文本，产物随机器而变 |
| [BUG-4693](bugs/BUG-4693-remote-dict-profile-seed-on-insert.md) | ✅ | ✅ | 先应用配置、后拉到服务器词典目录时，配置里的服务器词典顺序 / 开关不生效（要切走再切回才生效） |
| [BUG-4692](bugs/BUG-4692-remote-dictionary-two-reachability-trackers.md) | ✅ | ✅ | 离线时查词等远端 4.5 秒、服务器恢复后查词仍只出本机结果（查词与目录服务各记一份可达性） |
| [BUG-4691](bugs/BUG-4691-interconnect-peer-rows-look-duplicated.md) | ✅ | ✅ | 配对与设备：同一台服务器的两条地址显示成两个同名「TestServer」，像重复配对 |
| [BUG-4690](bugs/BUG-4690-focus-repair-steals-dialog-autofocus.md) | ✅ | ✅ | 键盘回车打开改名对话框，焦点落在输入框的屏幕键盘按钮而非输入框 |
| [BUG-4660](bugs/BUG-4660-manga-zip64-data-descriptor-size.md) | ✅ | ✅ | ZIP64 数据描述符被按 4 字节读，条目大小读成 0，导入报损坏 |
| [BUG-4659](bugs/BUG-4659-manga-zip-2gib-cap.md) | ✅ | ✅ | 解出超过 2 GiB 的 .zip 漫画一律报 too large 无法导入 |
| [BUG-4658](bugs/BUG-4658-manga-zip-non-utf8-names.md) | ✅ | ✅ | 非 UTF-8 文件名（Shift_JIS）的 .zip 漫画打不开，导入框报不支持的格式 |
| [BUG-4657](bugs/BUG-4657-apkg-deleted-card-revlog-dropped.md) | ✅ | ✅ | apkg 导入丢掉 Anki 端已删卡的复习记录（统计 / 日历少算） |
| [BUG-4656](bugs/BUG-4656-ios-unsigned-ipa-unstripped.md) | ✅ | ✅ | 未签名 IPA 的 Mach-O 没 strip 本地符号 |
| [BUG-4655](bugs/BUG-4655-ios-dart-split-debug-info.md) | ✅ | ✅ | iOS 出包没拆 Dart 调试信息 |
| [BUG-4647](bugs/BUG-4647-manual-finish-mark-not-tracked.md) | ✅ | ✅ | Marked Finished / watched by hand is not sent to the tracking site |
| [BUG-4646](bugs/BUG-4646-tracking-reconcile-misses-watched-episodes.md) | ✅ | ✅ | 媒体追踪对账与待关联列表漏掉播放看完的集（BUG-3491 后不再写 completedAt） |
| [BUG-4645](bugs/BUG-4645-tracking-same-link-resent.md) | ✅ | ✅ | Linking again to the same entry and number sent the progress again |
| [BUG-4644](bugs/BUG-4644-tracking-relink-book-number-reverts.md) | ✅ | ✅ | Reopening a book link showed the planned volume, and Link silently put it back |
| [BUG-4643](bugs/BUG-4643-tracking-search-focus-lost.md) | ✅ | ✅ | Tracking page search box lost focus when the list turned empty or back |
| [BUG-4642](bugs/BUG-4642-apple-dialog-segmented-intrinsic.md) | ✅ | ✅ | Apple segmented control in a dialog broke layout: no intrinsic size inside IntrinsicWidth |
| [BUG-4641](bugs/BUG-4641-tracking-replay-resent.md) | ✅ | ✅ | Watching a linked movie or episode again after a restart sent it to the site again |
| [BUG-4640](bugs/BUG-4640-slang-flat-map-aot-size.md) | ✅ | ✅ | slang flat map 让 Dart AOT 胖 15 MB 并撑爆 Windows gen_snapshot 栈 |
| [BUG-4628](bugs/BUG-4628-srs-browse-enter-steals-focused-control.md) | ✅ | ✅ | SRS 浏览页按键处理抢走持焦控件的 Enter |
| [BUG-4627](bugs/BUG-4627-srs-admin-decks-route-shadows-ctl.md) | ✅ | ✅ | srs-admin-decks-route-shadows-ctl |
| [BUG-4626](bugs/BUG-4626-srs-by-id-cross-profile.md) | ✅ | ✅ | 复习库按实体 ID 的读写不看 profile：点名 A 的命令能读 / 改 / 删 B 的笔记、卡片、牌组、笔记类型 |
| [BUG-4625](bugs/BUG-4625-linux-wpe-click-pointerup-button-mask.md) | ✅ | ✅ | Linux 漫画阅读器 OCR 文字无法点击查词 |
| [BUG-4624](bugs/BUG-4624-linux-wpe-resize-stride-crash.md) | ✅ | ✅ | Linux 漫画页面出现条纹，调整窗口大小时阅读器崩溃 |
| [BUG-4623](bugs/BUG-4623-linux-wpe-borrowed-pixels-refcount.md) | ✅ | ✅ | Linux 漫画阅读器释放 WPE 借用像素缓冲区后崩溃 |
| [BUG-4622](bugs/BUG-4622-manga-ocr-apostrophe.md) | ✅ | ✅ | 漫画 OCR 逐字节点的词内撇号扫描与小说不一致 |
| [BUG-4621](bugs/BUG-4621-manga-ocr-dehyphenation.md) | ✅ | ✅ | 漫画 OCR 行尾断字导致整词查词失败 |
| [BUG-4620](bugs/BUG-4620-cuda-budget-read-from-igpu-adapter.md) | ✅ | ✅ | CUDA 转录的显存预算读的是 DXGI 适配器 0，混合显卡笔记本上是核显 |
| [BUG-4610](bugs/BUG-4610-tracking-sign-in-state-cleared.md) | ✅ | ✅ | A rejected sign-in looked fixed after any sync, and signing in again did not send what waited |
| [BUG-4609](bugs/BUG-4609-tracking-hand-link-before-progress.md) | ✅ | ✅ | A video can be hand-linked only after progress, and starts at episode 1 |
| [BUG-4608](bugs/BUG-4608-tracking-sync-status-bangumi-only.md) | ✅ | ✅ | Settings Sync section and control status report Bangumi only |
| [BUG-4607](bugs/BUG-4607-tracking-book-series-ignore.md) | ✅ | ✅ | "Don't track the series" is never offered for a book series made by rule |
| [BUG-4606](bugs/BUG-4606-tracking-multi-season-collection-link.md) | ✅ | ✅ | A hand link of a multi-season video collection is saved and never sends |
| [BUG-4605](bugs/BUG-4605-tracking-search-video-file-names.md) | ✅ | ✅ | Tracking link search pre-fill keeps episode / group noise of video file names |
| [BUG-4577](bugs/BUG-4577-interconnect-auth-exemption-path-method.md) | ✅ | ✅ | 互联鉴权豁免按编码路径且不看方法，与路由分发的路径形态不一致 |
| [BUG-4576](bugs/BUG-4576-interconnect-unbounded-request-body.md) | ✅ | ✅ | 互联 host 与扩展 API 读请求体没有上限，免鉴权配对端点可被巨体耗尽内存 |
| [BUG-4575](bugs/BUG-4575-interconnect-peer-token-cache-revoke-race.md) | ✅ | ✅ | 吊销已配对设备时若恰逢 token 集合加载，旧 token 被写回缓存继续有效 |
| [BUG-4557](bugs/BUG-4557-gal-kirikiri-bootstrap-silent-stall.md) | ✅ | ✅ | KiriKiri 查词 / KAG 文本道 bootstrap 静默停住：addHook 一个钩子名被拒即整个传感器作废，安装链各出口无诊断 |
| [BUG-4533](bugs/BUG-4533-flatpak-x11-mesa-crash.md) | ✅ | ✅ | flatpak-x11-mesa-crash |
| [BUG-4521](bugs/BUG-4521-mokuro-import-volumes-not-grouped.md) | ✅ | ✅ | mokuro catalog import does not group volumes into a series |
| [BUG-4513](bugs/BUG-4513-srs-browse-inspector-autosave-loses-focus.md) | ✅ | ✅ | 浏览页检查器快捷编辑自动保存后输入框重建、丢焦点 |
| [BUG-4512](bugs/BUG-4512-srs-browse-search-ime-composing-split.md) | ✅ | ✅ | 浏览页搜索框把输入法组字中间态当提交值：Windows 中文输入法组字被拆 |
| [BUG-4511](bugs/BUG-4511-srs-first-sync-confirm-page-disposed.md) | ✅ | ✅ | 首次同步确认后页面已卸载：No ProviderScope，首次同步不执行 |
| [BUG-4510](bugs/BUG-4510-dict-materialize-reprobe-loop.md) | ✅ | ✅ | 词典物化探测自我喂养：预算后回报触发重装，重装又对全部目录起新 worker，启动卡在 rebuild-dict-paths、窗口无响应 |
| [BUG-4509](bugs/BUG-4509-fushi-db-corrupt-retry-loop.md) | ✅ | ✅ | 主库页损坏（SQLITE_CORRUPT）不进终态，启动错误屏「重试」无限循环 |
| [BUG-4508](bugs/BUG-4508-screen-ocr-mlkit-unavailable-despite-ready.md) | 🚧 | 🚧 | 悬浮球截屏 OCR 一直报「系统 OCR 模型未就绪」，配置弹窗却说已就绪 |
| [BUG-4507](bugs/BUG-4507-audiobook-notification-metadata-flood-anr.md) | ✅ | ✅ | 有声书播放中 Android 无响应（ANR）：媒体通知元数据被重复推送几千次 |
| [BUG-4506](bugs/BUG-4506-migration-uninstall-hibiki-button-noop.md) | ✅ | ✅ | 首页「卸载 Hibiki」按钮点了没反应，迁移完成提示关不掉 |
| [BUG-4505](bugs/BUG-4505-i18n-zh-leak-non-zh-locales.md) | ✅ | ✅ | 非中文界面里冒出简体中文（Anime4K 首次提示等） |
| [BUG-4504](bugs/BUG-4504-lyrics-sweep-furigana-lit-early.md) | ✅ | ✅ | 歌词模式逐字扫过时振假名起句即点亮、先于基字 |
| [BUG-4503](bugs/BUG-4503-voicevox-streaming-talk-styles-filtered.md) | ✅ | ✅ | VOICEVOX 0.26 风格列表为空，选不了说话人 |
| [BUG-4502](bugs/BUG-4502-feedback-account-seen-lost-on-relaunch.md) | ✅ | ✅ | feedback-account-seen-lost-on-relaunch |
| [BUG-4501](bugs/BUG-4501-sync-summary-ignores-settings.md) | ✅ | ✅ | sync-summary-ignores-settings |
| [BUG-4500](bugs/BUG-4500-srs-native-card-summary-tap-triggers-lookup.md) | ✅ | ✅ | 复习原生卡面点「语法详情」折叠标题会同时弹出查词 |
| [BUG-4499](bugs/BUG-4499-popup-image-lightbox-persists-across-lookups.md) | ✅ | ✅ | 查词弹窗里点开的放大图跨查词残留，下次查别的词仍盖在结果上 |
| [BUG-4498](bugs/BUG-4498-study-clock-idle-resume-recredits.md) | ✅ | ✅ | 空闲门过期后恢复输入，超出阈值的暂停被整段算回学习时长 |
| [BUG-4496](bugs/BUG-4496-collection-subtitle-batch-player-not-refreshed.md) | ✅ | ✅ | 整季下载字幕后当前视频的字幕列表仍为空，要重开视频才有 |
| [BUG-4495](bugs/BUG-4495-music-lyrics-latin-lookup-mid-word.md) | ✅ | ✅ | 音乐歌词点英文单词中间的字母只查到后半截 |
| [BUG-4494](bugs/BUG-4494-music-song-list-local-rows-no-cover.md) | ✅ | ✅ | 音乐「歌曲」分区本地曲目行全是音符图标，不显示封面 |
| [BUG-4493](bugs/BUG-4493-music-artist-combined-credit-not-split.md) | ✅ | ✅ | 音乐艺人列表同一组人散成多条：扫描入库不拆合写的艺人署名 |
| [BUG-4492](bugs/BUG-4492-manga-ctc-ocr-model-revision-404.md) | ✅ | ✅ | manga-ctc-ocr-model-revision-404 |
| [BUG-4491](bugs/BUG-4491-android-permission-kill-no-killuid-prefix-misreport.md) | ✅ | ✅ | 华为改所有文件访问权限后被系统结束报成意外退出 |
| [BUG-4490](bugs/BUG-4490-android-exit-schedulecrash-failed-misreport.md) | ✅ | ✅ | Android 系统 scheduleCrash 失败结束冻结进程被报成崩溃 |
| [BUG-4481](bugs/BUG-4481-srs-edit-undo-blind-overwrite.md) | ✅ | ✅ | srs-edit-undo-blind-overwrite |
| [BUG-4480](bugs/BUG-4480-srs-by-id-access-not-profile-scoped.md) | ✅ | ✅ | 复习库按 id 的读写不按 profile 过滤：点名的 profile 与 id 不属于同一份时写错库 |
| [BUG-4479](bugs/BUG-4479-mine-shortcut-focused-entry.md) | ✅ | ✅ | mine-shortcut-focused-entry |
| [BUG-4478](bugs/BUG-4478-srs-sync2-bootstrap-channel-never-selected.md) | ✅ | ✅ | 复习同步 v2 的新设备收段通道在生产里一次都不会被选中 |
| [BUG-4477](bugs/BUG-4477-srs-adopt-deletes-decks-without-notes.md) | ✅ | ✅ | 复习同步关联只看笔记，只建了牌组 / 改了预设的设备被自动采用对方 uid，自建牌组与预设被删 |
| [BUG-4476](bugs/BUG-4476-gal-dom-no-voice-mining-spins.md) | ✅ | ✅ | TyranoScript 无语音行制卡时浮窗制卡按钮长时间转圈 |
| [BUG-4475](bugs/BUG-4475-lookup-caption-tap-no-dismiss.md) | ✅ | ✅ | 查词弹窗打开时点窗口最顶部关不掉弹窗 |
| [BUG-4474](bugs/BUG-4474-cold-start-dict-history-decode-on-ui-isolate.md) | ✅ | ✅ | 冷启动白屏：十条查词历史（几 MB JSON）每次都在 UI 线程同步解析，挡住首帧 |
| [BUG-4473](bugs/BUG-4473-gal-measured-lookup-lost-after-screen-switch.md) | ✅ | ✅ | 切屏后游戏内查词（实测排版路线）失效，要到下一句才恢复 |
| [BUG-4472](bugs/BUG-4472-gal-printwindow-dpi-virtualized-partial.md) | ✅ | ✅ | DPI-unaware 游戏在缩放屏上 WGC 失败后 PrintWindow 兜底把逻辑尺寸整帧误判为 partial，制卡无图失败 |
| [BUG-4471](bugs/BUG-4471-catsystem2-2-6-1-90-sites-unresolved.md) | ✅ | ✅ | CatSystem2 cs2 2.6.1.90 查词与语音站点全部 unresolved |
| [BUG-4470](bugs/BUG-4470-galhook-leaf-wa2-second-build-unrecognized.md) | ✅ | ✅ | Leaf/AQUAPLUS：WHITE ALBUM2 另一构建不被认领（准入钉在单个 exe 摘要 + glyph 返回点判据无选择性） |
| [BUG-4469](bugs/BUG-4469-tyrano-measured-client-size-dpr-rounding.md) | ✅ | ✅ | TyranoScript 内嵌查词在 Electron 全屏 + 小数缩放下永远不出卡：DOM 推算的客户区与真实客户区差 1px 被逐像素拒收 |
| [BUG-4468](bugs/BUG-4468-gal-dom-text-waiting-thread.md) | ✅ | ✅ | TyranoScript DOM 正文在线时工作台仍显示等待选择台词线程 |
| [BUG-4467](bugs/BUG-4467-popup-scroll-leaks-across-lookups.md) | ✅ | ✅ | 查词弹窗滚动位跨查词残留（app 外 / galgame 根 iframe；同词缓存命中） |
| [BUG-4466](bugs/BUG-4466-galhook-test-exe-av-false-positive.md) | ✅ | ✅ | Kaspersky 把 galgame hook 测试 exe 报为 Trojan.Win32.Sdum.gen 并删除 |
| [BUG-4465](bugs/BUG-4465-srs-sync2-rotated-identity-segments-deleted.md) | ✅ | ✅ | SRS 同步 v2：换身份后仍删旧身份目录里的旧小段，旧身份留着的 head 引用落空 |
| [BUG-4464](bugs/BUG-4464-srs-sync2-segment-deleted-before-referencing-head.md) | ✅ | ✅ | SRS 同步 v2：旧小段可能先于引用它的旧 head 被删（保留代数写在 Dart，内核看不到） |
| [BUG-4463](bugs/BUG-4463-srs-orphan-sweep-rerun-after-purge-unify.md) | ✅ | ✅ | 无主复习数据扫描在 BUG-4292 之前已扫过的库里不再跑，采用 / 并入旧实现的残留永远留下 |
| [BUG-4462](bugs/BUG-4462-host-job-concurrent-persist-and-delete-resurrect.md) | ✅ | ✅ | host 任务运行中被删除：两笔落盘并发写同一个临时文件，收尾落盘把删掉的目录建回来 |
| [BUG-4461](bugs/BUG-4461-transcode-superseded-token-keeps-running.md) | ✅ | ✅ | 播放会话结束 / 换档换集后旧 token 的转码分段照样转完，占满转码名额拖慢新流起播 |
| [BUG-4460](bugs/BUG-4460-adaptive-quality-switch-no-rollback.md) | ✅ | ✅ | 自适应换档失败后共享档位不回滚，重试仍用没起来的档 |
| [BUG-4459](bugs/BUG-4459-adaptive-quality-seek-grace-unbounded.md) | ✅ | ✅ | 频繁 seek 时自适应画质的 seek 宽限不断续命，差网永不降档 |
| [BUG-4458](bugs/BUG-4458-remote-agent-answer-not-bound-to-card.md) | ✅ | ✅ | 远端 AI 助手的确认 / 候选作答不绑定卡片，晚到的作答会落到下一张卡上 |
| [BUG-4457](bugs/BUG-4457-host-update-tracking-null-loops.md) | ✅ | ✅ | 主机更新跟踪中 host 回 404 时无限每 2 秒轮询、界面卡在进行中 |
| [BUG-4456](bugs/BUG-4456-manga-ocr-client-error-orphan.md) | 🚧 | 🚧 | 漫画 OCR client 出错时只报错不清理、host 任务成孤儿（未复现） |
| [BUG-4455](bugs/BUG-4455-remote-job-client-lifecycle.md) | ✅ | ✅ | 远端任务客户端不区分观测失败与任务失败：瞬时断网即删除 host 任务、清理失败当任务失败、观测可被卡住的响应体永久挂起 |
| [BUG-4454](bugs/BUG-4454-host-jobs-ttl-only-at-startup.md) | ✅ | ✅ | 通用任务 host 只在启动时清理过期任务，被遗弃的上传永不回收 |
| [BUG-4453](bugs/BUG-4453-manga-ocr-host-shared-volume-dir-deleted.md) | ✅ | ✅ | 漫画 OCR host 清理过期 / 取消的旧任务时删掉同卷新任务正在用的目录 |
| [BUG-4452](bugs/BUG-4452-remote-job-poll-delay-overflow.md) | ✅ | ✅ | 远端任务轮询退避在约 2.4 小时后溢出抛错并删除 host 任务 |
| [BUG-4436](bugs/BUG-4436-remote-video-open-bypasses-three-way.md) | ✅ | ✅ | 远端视频开播按 LWW 选位置，绕过三方判定（含合集切成员） |
| [BUG-4435](bugs/BUG-4435-playback-position-no-baseline-lww-fallback.md) | ✅ | ✅ | 播放位置缺基线时退回跨设备墙钟 LWW |
| [BUG-4434](bugs/BUG-4434-sync-baseline-not-scoped-by-remote.md) | ✅ | ✅ | 同步基线不带远端身份：多 host 共用互联 live 基线，换 host 后静默导入旧值 |
| [BUG-4433](bugs/BUG-4433-compare-dialog-audiobook-follows-book-choice.md) | ✅ | ✅ | 对比弹窗把书的选择强加给有声书断点，绕过有声书的三方判定 |
| [BUG-4432](bugs/BUG-4432-interconnect-live-put-blind-overwrite.md) | ✅ | ✅ | 互联 live 进度按旧快照盲写 host，覆盖对端更新（sweep / 实时上报 / 冲突弹窗） |
| [BUG-4431](bugs/BUG-4431-interconnect-live-put-unconfirmed-baseline.md) | ✅ | ✅ | 互联 live 进度 PUT 不回结果，client 无条件记基线 |
| [BUG-4430](bugs/BUG-4430-host-video-manifest-position-stamp-diverges.md) | ✅ | ✅ | host 视频清单与位置端点对同一断点给出不同的位置 / 时间戳 |
| [BUG-4429](bugs/BUG-4429-interconnect-book-progress-future-stamp-unguarded.md) | ✅ | ✅ | 互联书籍进度没接未来时间戳防护，毒戳在 LWW 里永远胜出并扩散到各端 |
| [BUG-4406](bugs/BUG-4406-interconnect-assistant-single-address-endless-poll.md) | ✅ | ✅ | AI 助手只认一条地址、会话期间不换路，凭据失效后仍每 3 秒无限重试 |
| [BUG-4405](bugs/BUG-4405-remote-download-tasks-single-host-silent-failure.md) | ✅ | ✅ | 下载中心远端任务段只看一台 host、失败无提示、任务域与创建时间写错 |
| [BUG-4404](bugs/BUG-4404-interconnect-probe-failure-reason-lost.md) | ✅ | ✅ | 互联能力探测把凭据失效、证书不符、老版本、连不上都折成『没有可用主机』 |
| [BUG-4403](bugs/BUG-4403-interconnect-client-no-shared-host-channel.md) | ✅ | ✅ | 互联功能 client 各自复制传输层：响应体不受超时约束、client 不回收、凭据与选路各处漂移 |
| [BUG-4402](bugs/BUG-4402-interconnect-p2p-network-change-not-notified.md) | ✅ | ✅ | P2P 隧道不知道系统网络变化，Android 切网、iOS 唤醒后隧道长时间不通 |
| [BUG-4401](bugs/BUG-4401-interconnect-p2p-badge-invalid-node-crash.md) | ✅ | ✅ | p2p 地址不校验 NodeId，路径徽章在定时器里抛未捕获异常 |
| [BUG-4400](bugs/BUG-4400-interconnect-p2p-forward-origin-lifecycle.md) | ✅ | ✅ | P2P 转发口撤销后反查映射残留，学习器拿临时转发口当锚点学不到地址 |
| [BUG-4399](bugs/BUG-4399-interconnect-plaintext-address-unverified-host.md) | ✅ | ✅ | 明文互联地址未核对 hostId 就带 token 发出（单地址组与竞速失败时） |
| [BUG-4398](bugs/BUG-4398-interconnect-address-owner-unchecked.md) | ✅ | ✅ | 互联地址写凭据不核对归属：同 URL 配对把 token 写进另一台 host 的整组，明文手输行按 URL 被收编 |
| [BUG-4397](bugs/BUG-4397-lan-discovery-self-reported-id-key.md) | ✅ | ✅ | 局域网发现以对端自报 id 为键被冒名覆盖，mDNS 回退缓存收录无关记录且不回收 |
| [BUG-4396](bugs/BUG-4396-app-p2p-host-listen-survives-stop.md) | ✅ | ✅ | 互联主机停止或启动失败回滚时绕过 P2P 串行队列，隧道转发残留 |
| [BUG-4395](bugs/BUG-4395-headless-bind-ignored-listens-all.md) | ✅ | ✅ | 无头服务端 bind 配成具体地址或 ::1 仍监听全部网卡 |
| [BUG-4394](bugs/BUG-4394-dictionary-media-url-carries-master-token.md) | ✅ | ✅ | 扩展词典图片 URL 只能携带主机主凭据原值，且不认可吊销的设备凭据 |
| [BUG-4393](bugs/BUG-4393-interconnect-derived-tokens-survive-revoke.md) | ✅ | ✅ | 吊销已配对设备后，它签出的视频流 / 原盘 / 音频链接仍可用，老客户端拿到的共享 token 也无法单独吊销 |
| [BUG-4392](bugs/BUG-4392-pairing-pin-shared-slot-overwritten.md) | ✅ | ✅ | 配对 PIN 存在全局单槽，另一个配对请求会把审批框上的 PIN 换成别人的 |
| [BUG-4391](bugs/BUG-4391-pairing-pin-bruteforce-spoofable-source.md) | ✅ | ✅ | PIN 防爆破按可伪造的自报设备 id 分桶且无总量预算，无头端可被无人值守穷举 |
| [BUG-4390](bugs/BUG-4390-pairing-proxied-request-treated-as-lan.md) | ✅ | ✅ | 经反向代理 / 内网穿透进来的公网配对请求被当成局域网免 PIN |
| [BUG-4389](bugs/BUG-4389-srs-profile-conflict-dialog-freeze.md) | ✅ | ✅ | SRS profile conflict dialog never lays out; desktop app stops reacting to the mouse |
| [BUG-4388](bugs/BUG-4388-heavy-ticket-open-race.md) | ✅ | ✅ | heavy 租约的等待者探测排队票据时撞上别的进程删票据，排队中途崩溃退出 255 |
| [BUG-4387](bugs/BUG-4387-windows-input-starved-by-engine-wakeups.md) | ✅ | ✅ | 启动时 WebView 预热的 idle 任务被常驻背景动画永久挡住，调度器空转饿死 Windows 输入 |
| [BUG-4386](bugs/BUG-4386-anime-source-magnet-opened-as-file.md) | ✅ | ✅ | 视频源扩展（Torrentio）给的磁链被当本地文件打开，无限加载 |
| [BUG-4385](bugs/BUG-4385-music-exclusive-pause-holds-device.md) | ✅ | ✅ | 音乐 WASAPI 独占输出暂停时不交还设备 |
| [BUG-4384](bugs/BUG-4384-apple-music-preview-full-duration.md) | ✅ | ✅ | Apple Music 试听片段放约 30 秒就「回到开头」，进度条按整首时长画、无试听提示 |
| [BUG-4383](bugs/BUG-4383-jellyfin-default-embedded-sub.md) | ✅ | ✅ | Jellyfin 服务器标为默认的内嵌字幕起播不显示 |
| [BUG-4382](bugs/BUG-4382-srs-sync-now-trailing-rounds.md) | ✅ | ✅ | 复习「立即同步」报完已同步后同步状态行仍空跑几轮（推送残留 + host 长轮询叫醒写者自己） |
| [BUG-4381](bugs/BUG-4381-interconnect-pdf-books.md) | ✅ | ✅ | 互联看不到对端导入的 PDF 书（PDF 没有互联内容通道） |
| [BUG-4380](bugs/BUG-4380-windows-a11y-engine-tree-never-half-applied.md) | ✅ | ✅ | Windows 无障碍树：引擎在语义更新被 AXTree 拒收后不自愈（半应用、委托悬空），且框架违约更新直接交给 AXTree |
| [BUG-4379](bugs/BUG-4379-manga-mine-source-tag-book.md) | ✅ | ✅ | 漫画制卡的来源分类标签写成 book 而非 manga |
| [BUG-4378](bugs/BUG-4378-srs-card-remote-tts-audio.md) | ✅ | ✅ | eggrolls 卡组例句在线 TTS 键点了没声音（WebKit 播不了不支持 Range 的远程音频） |
| [BUG-4377](bugs/BUG-4377-remote-cover-cache-dir-deleted-at-runtime.md) | ✅ | ✅ | 远端封面磁盘缓存：运行中缓存目录被删（存储页清缓存 / iOS 系统清理）后写入静默失败到重启 |
| [BUG-4376](bugs/BUG-4376-ai-agent-landscape-sheet-too-short.md) | ✅ | ✅ | 横屏打开 AI 助手只剩标题和输入框 |
| [BUG-4375](bugs/BUG-4375-manga-image-epub-folder-import.md) | ✅ | ✅ | 漫画导入框选纯图 EPUB 文件夹识别不到；批量导入不归合集 |
| [BUG-4374](bugs/BUG-4374-srs-conflicts-bulk-dropped.md) | ✅ | ✅ | 同步冲突页批量处理被删成只剩逐条 |
| [BUG-4373](bugs/BUG-4373-manga-command-keys-dead-under-webview-focus.md) | ✅ | ✅ | 漫画：WebView2 持键盘焦点时切换界面 / 统计 / 计时（及新书签）快捷键收不到，改键也不生效 |
| [BUG-4372](bugs/BUG-4372-android-asr-memory-gate.md) | ✅ | ✅ | Android 低内存机跑 ASR 被系统杀（无内存门槛） |
| [BUG-4371](bugs/BUG-4371-video-mine-popup-blocks-playback.md) | ✅ | ✅ | 视频查词弹窗点制卡后弹窗不关、视频停着等制卡完成 |
| [BUG-4370](bugs/BUG-4370-coloros-ostop-exit-misreport.md) | ✅ | ✅ | ColorOS / OnePlus 的 o-stop 停应用被误报为闪退 |
| [BUG-4369](bugs/BUG-4369-lyrics-illustration-seen-dot.md) | ✅ | ✅ | 歌词模式插图缩略图的新插图红点看过也不消失 |
| [BUG-4368](bugs/BUG-4368-reader-tap-lookup-off-swallows-taps.md) | ✅ | ✅ | 关闭单击查词后单击正文被吞（悬浮栏唤不出、VN 不前进、弹窗外点词照查） |
| [BUG-4367](bugs/BUG-4367-windows-screen-ocr-forensics-and-word-hit.md) | ✅ | ✅ | Windows 应用外截屏识字「基本识别不出或错位」：点字按整行等分错位 + 无几何取证 |
| [BUG-4366](bugs/BUG-4366-srs-fushi-card-native-fallback-frozen-template.md) | ✅ | ✅ | Fushi 卡片冻住的旧版内置模板让复习卡静默回退整面 WebView |
| [BUG-4365](bugs/BUG-4365-srs-autopush-skips-cloud-channel.md) | ✅ | ✅ | 答卡后的去抖推送不覆盖云盘通道，背完卡云盘不自动同步 |
| [BUG-4364](bugs/BUG-4364-browse-installed-sources-not-lazy.md) | ✅ | ✅ | 浏览页已装在线源整组非懒建：上千行全绘进合成树 |
| [BUG-4363](bugs/BUG-4363-seamless-slow-drag-double-chapter-skip.md) | ✅ | ✅ | 连续模式无缝衔接：章节交界处按住慢拖跨一章落到下下章（无缝晋升与边界拉动两个换章所有者叠加） |
| [BUG-4362](bugs/BUG-4362-video-grouping-mode-switch-scatter.md) | ✅ | ✅ | 视频来源从「按文件夹」改「按作品」后，系列页整部剧散成每集一张卡、刮削逐集当作品 |
| [BUG-4361](bugs/BUG-4361-manga-ocr-latin-word-start-cross-glyph.md) | ✅ | ✅ | 英文漫画 OCR 点词中字母只查后半截：词首回退不跨字格文本节点（WELL 点 E 得 ELL） |
| [BUG-4360](bugs/BUG-4360-manga-paged-double-tap-ios-touch-delay.md) | ✅ | ✅ | iOS 漫画分页模式双击缩放几乎总是先弹控制层：WebView 触摸经 Flutter 手势竞技场延后投递 |
| [BUG-4359](bugs/BUG-4359-android-startup-webview-prewarm-anr.md) | ✅ | ✅ | Android 低端机冷启动 8s ANR：WebView 预热在首帧前于主线程初始化 chromium |
| [BUG-4358](bugs/BUG-4358-interconnect-remote-video-sidecar-subtitle-list.md) | ✅ | ✅ | 互联远端视频只暴露一条 sidecar 字幕：host 多条外挂字幕菜单只列默认那条 |
| [BUG-4357](bugs/BUG-4357-subtitle-waveform-truncated-at-probe-limit.md) | ✅ | ✅ | 波形对轴视图被自动对轴的 20 分钟探测上界截断，24 分钟的一集 20:00 之后无波形、拖不过去 |
| [BUG-4356](bugs/BUG-4356-online-manga-completion-per-book.md) | ✅ | ✅ | online-manga-completion-per-book |
| [BUG-4355](bugs/BUG-4355-gal-direct-nested-flip-up-layer-reset.md) | ✅ | ✅ | 游戏内卡嵌套子卡向上翻出后两张卡下方出现透明区 |
| [BUG-4354](bugs/BUG-4354-alist-download-gateway-pow-required.md) | ✅ | ✅ | 发现页 AList 下载网关返回 403 pow_required，下载器没有人机验证握手 |
| [BUG-4353](bugs/BUG-4353-cloud-legacy-manga-sniff-webdav-sftp.md) | ✅ | ✅ | WebDAV / SFTP 同步后端没有区间读，云端旧名漫画包无法判型 |
| [BUG-4352](bugs/BUG-4352-video-explicit-pos-cues-stacked-karaoke.md) | ✅ | ✅ | ASS 卡拉 OK 歌词（同一 \pos 多条事件）被竖排成多行、光晕残影；渲染活动集只按 125ms 刷新 |
| [BUG-4351](bugs/BUG-4351-shortcut-bindings-work-session-scope.md) | ✅ | ✅ | 作品会话期间改的快捷键重启后失效（GitHub #3089） |
| [BUG-4350](bugs/BUG-4350-game-library-add-source.md) | ✅ | ✅ | 游戏库缺少「添加来源」扫描目录（SourceLibraryKind 没有 game） |
| [BUG-4349](bugs/BUG-4349-audiobook-stale-play-resumes-after-lookup-pause.md) | ✅ | ✅ | 弹窗顶栏按过播放后，查词暂停有声书被排队的旧 play 立刻顶回去 |
| [BUG-4348](bugs/BUG-4348-subtitle-version-filename-truncated.md) | ✅ | ✅ | 字幕版本视图文件名被截断，看不出版本差异 |
| [BUG-4347](bugs/BUG-4347-embedded-torrent-runtime-misreported.md) | ✅ | ✅ | 下载后端引导把「下载服务没起」误报成「本次安装缺少内置引擎运行库」 |
| [BUG-4346](bugs/BUG-4346-srs-card-synthetic-bold.md) | ✅ | ✅ | 复习卡词头 / 加粗段在单字重用户字体上被合成假粗体糊字 |
| [BUG-4345](bugs/BUG-4345-pdf-audiobook-wrong-reader.md) | ✅ | ✅ | PDF 书挂上有声书后打开一片空白（SRT 卡写死 EPUB 阅读器 + PDF 卡露出「导入有声书」） |
| [BUG-4339](bugs/BUG-4339-windows-video-output-teardown-order.md) | ✅ | ✅ | Windows 视频输出拆除顺序错：mpv 渲染上下文在 GL 上下文/共享显示销毁之后、且晚于 Dispose 回复才释放，卡面视频反复开关内存上涨后 libmpv abort / ANGLE AV |
| [BUG-4338](bugs/BUG-4338-discovery-search-irrelevant-results.md) | ✅ | ✅ | 游戏发现页搜索结果混入大量无关条目（真红小站模糊搜索透传） |
| [BUG-4337](bugs/BUG-4337-online-manga-sync-chapters-json-crash.md) | ✅ | ✅ | 在线（扩展源）漫画同步恒失败：按字符表解析在线漫画的章节清单抛 TypeError，且对比弹窗失败原因不可见 |
| [BUG-4336](bugs/BUG-4336-md3-floating-bar-stranded-on-lookup.md) | ✅ | ✅ | MD3 悬浮底栏在查词页收起后回不来，用户离不开查词页 |
| [BUG-4335](bugs/BUG-4335-media-name-4digit-episode.md) | ✅ | ✅ | 文件名 S01E0005 这类 4 位集号识别不出，每集成独立系列 |
| [BUG-4334](bugs/BUG-4334-game-session-card-floating-toolbar.md) | ✅ | ✅ | 游戏工作台会话卡的工具组用浮动胶囊样式、悬在卡片中段，与主操作不在同一行 |
| [BUG-4333](bugs/BUG-4333-windows-axtree-desync-pending-children-recur.md) | 🚧 | 🚧 | Windows 3.3.0 AXTree 失步复发：父节点列出从未下发的子节点（BUG-4073 未覆盖的来源） |
| [BUG-4332](bugs/BUG-4332-video-cue-nav-same-start.md) | ✅ | ✅ | 视频 ASS 同起止多条 Dialogue：上/下一句要按两次 |
| [BUG-4331](bugs/BUG-4331-srs-card-gaiji-image-huge.md) | ✅ | ✅ | 复习卡上明鏡的外字 SVG（［参考］菱形）画成 150px 方块 |
| [BUG-4330](bugs/BUG-4330-mokuro-hyphen-volume-not-grouped.md) | ✅ | ✅ | mokuro.moe 连字符卷号不归组、本地改名不参与归组 |
| [BUG-4329](bugs/BUG-4329-web-browser-rotate-reloads-webview.md) | ✅ | ✅ | 内置浏览器旋转屏幕网页重载、YouTube 播放中断（iOS） |
| [BUG-4328](bugs/BUG-4328-video-seek-tail-unreachable.md) | ✅ | ✅ | 视频进度条显示还有时间（23:39/24:02）但拖不到后面：mkv 容器时长被字幕轨拉长 |
| [BUG-4327](bugs/BUG-4327-android-java-uncaught-crash-no-stack.md) | ✅ | ✅ | Android Java 层崩溃退出报告没有异常栈 |
| [BUG-4326](bugs/BUG-4326-android-custom-icon-shortcut-disabled-by-app-shortcuts.md) | ✅ | ✅ | android-custom-icon-shortcut-disabled-by-app-shortcuts |
| [BUG-4325](bugs/BUG-4325-collection-member-cover-no-tilt.md) | ✅ | ✅ | collection-member-cover-no-tilt |
| [BUG-4324](bugs/BUG-4324-ext-popup-page-backdrop.md) | ✅ | ✅ | app 外查词 / 悬浮词典浮窗卡片外铺了页面底色和 M3E 形状背景 |
| [BUG-4323](bugs/BUG-4323-android-exit-permission-kill-misreport.md) | ✅ | ✅ | Android 权限变更导致的系统杀进程被误报为闪退 |
| [BUG-4322](bugs/BUG-4322-manual-address-host-no-device-name.md) | ✅ | ✅ | 手动地址添加的 host 没有设备名：peer ls 不列出、远端复习标题显示 host.docker.internal |
| [BUG-4321](bugs/BUG-4321-cli-anki-mine-ignores-remote-lookup.md) | ✅ | ✅ | fushi_cli anki mine 在依赖远端查词的客户端上释义为空（只查本地词典） |
| [BUG-4320](bugs/BUG-4320-srs-sync-v2-host-not-joined-silent.md) | ✅ | ✅ | SRS 同步 v2：host 未点「开始同步」时客户端显示「全部已同步」、什么都没同步且无提示 |
| [BUG-4306](bugs/BUG-4306-srs-sync2-device-trust.md) | ✅ | ✅ | srs-sync2-device-trust |
| [BUG-4305](bugs/BUG-4305-sync-module-off-keeps-syncing.md) | ✅ | ✅ | 关掉同步模块后在飞同步与定时同步仍继续跑 |
| [BUG-4304](bugs/BUG-4304-interconnect-video-resume-stale-pref-cache.md) | ✅ | ✅ | 互联客户端视频续播用旧断点并写回 host（偏好内存缓存不知道同步写库） |
| [BUG-4303](bugs/BUG-4303-remote-video-watched-label-stale.md) | ✅ | ✅ | 视频页远端卡「看到 X」只显示 host 清单快照：同步拉到新断点 / 播完返回后不刷新 |
| [BUG-4302](bugs/BUG-4302-sync-summary-ignores-progress.md) | ✅ | ✅ | 同步完成提示只数内容传输：拉到 / 推出视频断点、书籍与有声书进度仍显示「无变化」 |
| [BUG-4301](bugs/BUG-4301-bd-pack-without-batch-title-no-full-plan.md) | ✅ | ✅ | 没写 batch / 季号的 BD 整包给不出「全集」下载计划 |
| [BUG-4300](bugs/BUG-4300-srs-day-rollover-not-synced.md) | ✅ | ✅ | 复习的「今天」日界不随同步、profile 时区字段从没有写入方 |
| [BUG-4299](bugs/BUG-4299-srs-sync2-plaintext-downgrade.md) | ✅ | ✅ | SRS 同步 v2：没有密钥的设备会往已加密的位置写明文 |
| [BUG-4298](bugs/BUG-4298-srs-kernel-reads-share-one-connection.md) | ✅ | ✅ | SRS 内核只读命令共用一条读连接：全库统计读着时复习排队等它跑完 |
| [BUG-4297](bugs/BUG-4297-srs-panic-poisons-writer.md) | ✅ | ✅ | SRS 内核一次 panic 后写连接永久毒化，所有写命令报 srs writer poisoned |
| [BUG-4296](bugs/BUG-4296-srs-conflict-stale-profile.md) | ✅ | ✅ | 复习同步冲突：一边采用对方 profile 解决后，另一边仍按检出时缓存的旧冲突再问一次（旧候选、旧笔记数），选了会分叉 |
| [BUG-4295](bugs/BUG-4295-srs-read-store-swallows-open-failure.md) | ✅ | ✅ | readSrsStore 吞掉复习库打开失败：复习页报「排程内核不可用」，操作目录报「复习库还没就绪」 |
| [BUG-4294](bugs/BUG-4294-srs-review-ignores-external-changes.md) | ✅ | ✅ | 复习页不接收外部变更（同步拉入、操作目录写入、模板编辑器返回），预取命中也认不出笔记 / 模板变化 |
| [BUG-4293](bugs/BUG-4293-srs-remote-review-bumps-local-sessions.md) | ✅ | ✅ | 远程复习推动本机 runtime 的活跃复习会话计数 |
| [BUG-4292](bugs/BUG-4292-srs-profile-purge-three-impls.md) | ✅ | ✅ | 删 / 换 profile uid 的三份实现不一致，并入与采用后旧 uid 在 srs.db 留残留 |
| [BUG-4291](bugs/BUG-4291-electron-game-launch-crash-noaccess-section.md) | ✅ | ✅ | Electron/Chromium 打包游戏经 Fushi 启动即崩（不可读 PE 节被扫描） |
| [BUG-4290](bugs/BUG-4290-server-backup-config-flag-shadowed.md) | ✅ | ✅ | fushi_server backup: --config <path> after the subcommand is taken as the restore-config flag |
| [BUG-4289](bugs/BUG-4289-mine-target-reset-stale-main-process.md) | ✅ | ✅ | Save to reset written by the lookup popup process is invisible to the main process |
| [BUG-4288](bugs/BUG-4288-save-to-default-deck-listed-twice.md) | ✅ | ✅ | 保存到列表里默认牌组出现两次 |
| [BUG-4287](bugs/BUG-4287-popup-toast-truncated-two-lines.md) | ✅ | ✅ | 「保存到」退回主机默认的提示被截断 / 被结果提示顶掉 |
| [BUG-4286](bugs/BUG-4286-server-srs-note-count-stale.md) | ✅ | ✅ | 服务端复习状态的笔记数不随写入刷新 |
| [BUG-4285](bugs/BUG-4285-srs-conflict-dialog-marquee-intrinsic.md) | ✅ | ✅ | SRS 同步冲突弹窗在 debug 下不显示，只剩遮罩挡住复习页（FushiMarquee 的 LayoutBuilder 答不了 intrinsic） |
| [BUG-4284](bugs/BUG-4284-popup-gutter-observer-loop.md) | ✅ | ✅ | 查词弹窗错误日志反复出现 ResizeObserver loop completed with undelivered notifications（滚动条 gutter 观察者在投递中同步重排） |
| [BUG-4283](bugs/BUG-4283-cross-process-lookup-count-locked.md) | ✅ | ✅ | Companion / popup lookups not counted: addLookupCount fails with database is locked |
| [BUG-4282](bugs/BUG-4282-thor-secondary-screen-volume-mutes-stream.md) | 🚧 | 🚧 | AYN Thor: game stream audio near silent while Fushi has a window on the bottom screen |
| [BUG-4281](bugs/BUG-4281-game-stream-companion-r1-takes-controller.md) | ✅ | ✅ | Game stream: companion R1 panel drive takes the controller when the stream leaves the second screen to the companion |
| [BUG-4280](bugs/BUG-4280-android-controller-dpad-device-type.md) | ✅ | ✅ | Android controller D-pad reaches Dart as keyboard arrows (lookup mode / panel drive ignore it) |
| [BUG-4279](bugs/BUG-4279-audiobook-multifile-cues-stay-on-file0.md) | ✅ | ✅ | 服务端 / 发现页 / 书+字幕+音频导入的多文件有声书 cue 全落在第 0 个文件 |
| [BUG-4278](bugs/BUG-4278-interconnect-host-client-p2p-fallback.md) | ✅ | ✅ | 互联：主机能力探测 / GET 与选路缓存不走 P2P 隧道，直连不通时远程复习找不到主机 |
| [BUG-4277](bugs/BUG-4277-collection-manage-count-mismatch.md) | ✅ | ✅ | collection-manage-count-mismatch |
| [BUG-4276](bugs/BUG-4276-lan-devices-duplicate-host.md) | ✅ | ✅ | 互联「局域网设备」列表把同一台 host 列两遍，配对后红屏 `_dependents.isEmpty` |
| [BUG-4275](bugs/BUG-4275-interconnect-peer-row-shows-url-not-name.md) | ✅ | ✅ | 互联连接列表行标题只显示 URL、不显示对端设备名 |
| [BUG-4274](bugs/BUG-4274-interconnect-test-all-probes-disabled.md) | ✅ | ✅ | 互联「测试连接」连已停用的地址也测 |
| [BUG-4273](bugs/BUG-4273-media-server-unnumbered-episode.md) | ✅ | ✅ | 媒体服务器缺集号的集被显示成列表位置并排到最前 |
| [BUG-4272](bugs/BUG-4272-yomitan-per-dict-frequency-unmappable.md) | ✅ | ✅ | yomitan-per-dict-frequency-unmappable |
| [BUG-4271](bugs/BUG-4271-background-engine-kills-flutter-logs-startup-hang.md) | ✅ | ✅ | 后台被 WorkManager 拉起后打开白屏、启动耗时超出预期（flutter_logs 静态 channel 被后台引擎销毁时清掉） |
| [BUG-4270](bugs/BUG-4270-video-enqueue-duplicate-torrent-opaque-drift-error.md) | ✅ | ✅ | 重复入队同一种子报不透明的 DriftRemoteException，诊断日志无记录 |
| [BUG-4269](bugs/BUG-4269-nyaa-trust-signals-ignored-by-ranking.md) | ✅ | ✅ | 资源排序不看索引器信任标记：Nyaa remake 在 provider 边界丢失、trusted 不参与排序 |
| [BUG-4268](bugs/BUG-4268-macos-stale-ips-false-crash.md) | ✅ | ✅ | macOS 把别的版本 / 上次会话之前的 .ips 判成上次闪退 |
| [BUG-4267](bugs/BUG-4267-resource-search-misses-best-batches.md) | ✅ | ✅ | 资源搜索漏掉高种整季包：贴合度只认单一查询词、S01 季包给不出下载计划 |
| [BUG-4266](bugs/BUG-4266-android-fgs-importance-false-foreground.md) | ✅ | ✅ | Android 死时重要度 125（前台服务）被当成界面在前台，后台被杀判成闪退 |
| [BUG-4265](bugs/BUG-4265-ios-background-launch-inactive-false-crash.md) | ✅ | ✅ | iOS 后台拉起会话的 headless 标记被初始 inactive 覆盖，后台回收被判启动即闪退 |
| [BUG-4264](bugs/BUG-4264-popup-mined-button-tip-rightclick.md) | ✅ | ✅ | Windows 查词弹窗已制卡 ✓：提示错位、右键被宿主菜单抢 |
| [BUG-4263](bugs/BUG-4263-ios-video-import-tmp-copy-lost.md) | ✅ | ✅ | iOS 单个导入的视频过一阵「找不到文件」，重新导入后又失效 |
| [BUG-4262](bugs/BUG-4262-onedrive-dropbox-json-latin1-decode.md) | ✅ | ✅ | OneDrive/Dropbox 下载 JSON 按 latin1 解码，非 ASCII 每轮多编一层致聚合快照与本地库膨胀 |
| [BUG-4261](bugs/BUG-4261-webview-page-finished-cookie-flush-anr.md) | ✅ | ✅ | Android WebView 每次页面加载完在 UI 线程同步 CookieManager.flush 致 ANR |
| [BUG-4260](bugs/BUG-4260-online-manga-grid-thumbnails.md) | ✅ | ✅ | 在线漫画「全部页面」网格不显示缩略图，已看过的页也没有 |
| [BUG-4259](bugs/BUG-4259-audiobook-delay-not-applied-to-cue-seek.md) | ✅ | ✅ | 有声书音画同步偏移未作用于点句跳转 / 单句试听停止点 / 上下句导航 |
| [BUG-4258](bugs/BUG-4258-ios-background-launch-inactive-gate-full-init.md) | ✅ | ✅ | iOS 后台拉起时 inactive 被精简入口当成有界面，完整初始化在后台照跑并被判闪退 |
| [BUG-4257](bugs/BUG-4257-media-server-episode-unstable-sort.md) | ✅ | ✅ | 媒体服务器剧集无集号时 List.sort 不稳定，超过 32 集顺序被打乱 |
| [BUG-4256](bugs/BUG-4256-continue-hero-side-row-hover-clip.md) | ✅ | ✅ | 首页「继续」并排封面行：方向待探测的视频卡解出横图后悬停放大，左缘被视口裁掉 |
| [BUG-4255](bugs/BUG-4255-srs-reposition-progress-says-anki.md) | ✅ | ✅ | srs-reposition-progress-says-anki |
| [BUG-4254](bugs/BUG-4254-srs-anki-revlog-double-count.md) | ✅ | ✅ | 从 Anki 迁移后复习数 ×2（同一条 Anki revlog 落在两张卡上算两次） |
| [BUG-4253](bugs/BUG-4253-ldoce-mdx-sound-sandbox-swallowed.md) | ✅ | ✅ | LDOCE5++ MDX 内置发音点了不响（沙箱里词典脚本吞掉 sound:// 点击） |
| [BUG-4252](bugs/BUG-4252-lyrics-unread-symbol-paragraph.md) | ✅ | ✅ | lyrics-unread-symbol-paragraph |
| [BUG-4251](bugs/BUG-4251-advanced-mining-clear-keeps-audio.md) | ✅ | ✅ | 高级制卡清空前文/后文被当成删句，最外侧那句的音频一起丢 |
| [BUG-4250](bugs/BUG-4250-video-popover-click-through-and-drag-hide.md) | ✅ | ✅ | 视频音量 / 倍速浮层点空白处下穿到进度条；拖浮层滑条时控制条照样自动隐藏 |
| [BUG-4249](bugs/BUG-4249-subtitle-list-filter-labels-truncated.md) | ✅ | ✅ | 视频字幕列表 M3E 侧栏「全部 / 收藏」分段文字消失（横屏手机） |
| [BUG-4248](bugs/BUG-4248-popup-tablet-near-fullscreen.md) | ✅ | ✅ | Android 平板外部查词浮卡近乎全屏、调最大宽高无效 |
| [BUG-4247](bugs/BUG-4247-galhook-attach-audio-fallback-not-restored.md) | ✅ | ✅ | 附着已运行游戏时不读回该游戏上次的「音频降级」选择 |
| [BUG-4246](bugs/BUG-4246-resource-search-sibling-work-accepted.md) | ✅ | ✅ | AI 下视频把同系列续作 / 另一季的发布当成所选作品（ガルパ☆ピコ 下成 Fever） |
| [BUG-4245](bugs/BUG-4245-download-organizer-splits-disc-structure.md) | ✅ | ✅ | 视频下载整理器拆散 BDMV/VIDEO_TS 原盘结构，盘按 m2ts 逐文件改名 |
| [BUG-4244](bugs/BUG-4244-onedrive-json-asset-upload-session.md) | ✅ | ✅ | OneDrive 大 JSON 资产（聚合快照）不走上传会话，>10MiB 单请求 PUT 一直 400 |
| [BUG-4243](bugs/BUG-4243-pull-refresh-ignores-sync-module.md) | ✅ | ✅ | 下拉刷新无视「同步与备份」模块开关仍触发同步 |
| [BUG-4242](bugs/BUG-4242-obfuscating-sync-temp-leak.md) | ✅ | ✅ | iOS 混淆同步上传临时目录 obf_up_* 进程被杀后永久残留（9×603MB） |
| [BUG-4241](bugs/BUG-4241-sqlite-busy-timeout-collapses-under-sigprof.md) | ✅ | ✅ | Linux 上 Fushi 库的 5s busy 超时被 SIGPROF 压成几十毫秒（并发迁移偶发 database is locked） |
| [BUG-4240](bugs/BUG-4240-music-plugin-enabled-state-concurrent-load.md) | ✅ | ✅ | 音乐插件启停状态并发首读各得一份副本，停用丢失 |
| [BUG-4239](bugs/BUG-4239-continuous-diagonal-swipe-dropped.md) | ✅ | ✅ | 滚动模式斜着滑（拇指弧线）正文不动、也不跨章 |
| [BUG-4238](bugs/BUG-4238-android-file-rss-no-attribution.md) | ✅ | ✅ | Android 文件映射常驻暴涨时没有按文件分项 |
| [BUG-4237](bugs/BUG-4237-android-tombstone-summary-misses-crash-thread.md) | ✅ | ✅ | Android 原生崩溃摘要抽不到崩溃线程栈 |
| [BUG-4236](bugs/BUG-4236-manga-series-chapter-column-anr.md) | ✅ | ✅ | 作品页章节表一次建全上千行致主线程 ANR |
| [BUG-4235](bugs/BUG-4235-anime-subtitle-file-uri-fetched-over-http.md) | ✅ | ✅ | 在线视频源本地 file:// 字幕被当 HTTP 去取 |
| [BUG-4234](bugs/BUG-4234-windows-memory-sample-no-breakdown.md) | ✅ | ✅ | Windows 内存采样只有工作集没有分项 |
| [BUG-4233](bugs/BUG-4233-srs-remote-deck-list-flat-and-buried.md) | ✅ | ✅ | srs-remote-deck-list-flat-and-buried |
| [BUG-4232](bugs/BUG-4232-anki-source-link-mine-missing-original.md) | ✅ | ✅ | anki-source-link-mine-missing-original |
| [BUG-4231](bugs/BUG-4231-crash-prompt-stale-pending-after-update.md) | ✅ | ✅ | Windows 自动更新后又弹「上次意外退出」闪退报告提示（旧的待报没人答就每次启动重问） |
| [BUG-4230](bugs/BUG-4230-popup-platform-view-ghost-pointer.md) | ✅ | ✅ | 查词弹窗按住时子弹窗就位导致平台视图丢指针：滑不动、点词失效、选区菜单关不掉 |
| [BUG-4229](bugs/BUG-4229-lyrics-mine-toast-covers-text.md) | ✅ | ✅ | 歌词模式（平板）制卡结果小卡压住正文 |
| [BUG-4228](bugs/BUG-4228-lyrics-mode-reader-chrome-stays-on-top.md) | ✅ | ✅ | 歌词模式下阅读器底部迷你播放条与悬浮工具栏留在歌词覆盖层上面 |
| [BUG-4227](bugs/BUG-4227-youtube-asr-caption-line-mismatch.md) | ✅ | ✅ | YouTube 自动字幕制卡错位：悬停上一行配了下一行的例句与片段、Dart 解析不截滚动重叠 |
| [BUG-4226](bugs/BUG-4226-collection-detail-open-eager-grid.md) | ✅ | ✅ | collection-detail-open-eager-grid |
| [BUG-4225](bugs/BUG-4225-cloud-manga-shelf-download-stuck-100.md) | 🚧 | 🚧 | 书架下载云盘漫画卡 100% 打不开（对比页正常） |
| [BUG-4224](bugs/BUG-4224-manga-webtoon-zoom-scroll-toggles-chrome.md) | ✅ | ✅ | manga-webtoon-zoom-scroll-toggles-chrome |
| [BUG-4223](bugs/BUG-4223-cloud-manga-placeholder-on-books-shelf.md) | ✅ | ✅ | 云盘漫画远端占位卡落在书籍书架 |
| [BUG-4222](bugs/BUG-4222-series-fan-hover-lag.md) | ✅ | ✅ | 书库系列扇形卡悬停动画卡顿（后几本常驻旋转永不烘焙、3D 倾斜整摞实时重画） |
| [BUG-4221](bugs/BUG-4221-dialog-controller-disposed-while-closing.md) | ✅ | ✅ | 配对后红屏：弹窗关闭动画期间输入框控制器已被释放 |
| [BUG-4220](bugs/BUG-4220-youtube-timedtext-double-escaped.md) | ✅ | ✅ | 内置播放器 YouTube 字幕残留 HTML 实体（&#39;） |
| [BUG-4219](bugs/BUG-4219-shelf-columns-shrink-regression.md) | ✅ | ✅ | shelf-columns-shrink-regression |
| [BUG-4218](bugs/BUG-4218-srs-history-duplicate-event-copies.md) | ✅ | ✅ | SRS 历史把同一事件的多 ID 副本算成多次复习、撤销一份不生效 |
| [BUG-4217](bugs/BUG-4217-srs-merge-duplicate-review-logs.md) | ✅ | ✅ | 合并 profile 后同一次复习变成两条，FSRS 优化 log loss 从 0.6 涨到 1.6 |
| [BUG-4216](bugs/BUG-4216-popup-swipe-dismiss-no-follow.md) | ✅ | ✅ | popup-swipe-dismiss-no-follow |
| [BUG-4215](bugs/BUG-4215-subtitle-book-vertical-halfwidth-bang.md) | ✅ | ✅ | 转录 / 字幕合成书竖排时半角「!」「?」横躺 |
| [BUG-4214](bugs/BUG-4214-apple-music-init-timeout-misreported-drm.md) | ✅ | ✅ | Apple Music 登录 init 超时一律报「系统 DRM 服务没有响应」 |
| [BUG-4213](bugs/BUG-4213-wavy-seek-tap-cancelled-by-drag.md) | ✅ | ✅ | 波浪进度条点按不跳转（按住超过 100ms 的点按被横向拖动的 cancel 清掉） |
| [BUG-4212](bugs/BUG-4212-music-id3-legacy-encoding-mojibake.md) | ✅ | ✅ | 音乐库 / 有声书导入：ID3 Latin-1 帧里的日文旧编码显示成乱码 |
| [BUG-4211](bugs/BUG-4211-music-recommend-liked-spacing.md) | ✅ | 🚧 | 音乐推荐页「我喜欢的音乐」贴着筛选条、底下多 8dp；歌单页签按钮 / 段头层级不齐 |
| [BUG-4210](bugs/BUG-4210-music-plugin-intro-markup-raw.md) | ✅ | ✅ | 网易云艺人简介 <h> 标记原样画出、摘要只露信息框键名 |
| [BUG-4209](bugs/BUG-4209-lookup-result-mined-card-action-unwired.md) | ✅ | ✅ | 查词页结果区点 ✓ / ☆ / ↗ 静默无反应，没句子的旧卡覆写不了 |
| [BUG-4208](bugs/BUG-4208-anki-allow-dupes-still-asks-overwrite.md) | ✅ | ✅ | 勾了「允许重复」，点已制卡 ✓ 仍弹覆写 / 新增选择框 |
| [BUG-4207](bugs/BUG-4207-anki-glossary-first-labels-say-entries.md) | ✅ | 🚧 | 字段映射「释义（前 N 条）/（首条）」文案与实际取值（前 N 本词典 / 选中词典）不符 |
| [BUG-4206](bugs/BUG-4206-sgre-voice-pending-unpaired.md) | ✅ | ✅ | 命运石之门（SGRE）制卡音频一直「匹配中」，未配上的行仍显示 game_resource 与播放键 |
| [BUG-4205](bugs/BUG-4205-segmented-equal-width-remaining-paths.md) | ✅ | ✅ | 分段控件段宽分配没有只走一处：连接式按钮组 / 墨水屏 / Cupertino / Apple 退回形态仍等宽等比缩窄截断最长段（MD3 框架 TabBar 页签未修，反馈未收口） |
| [BUG-4204](bugs/BUG-4204-mac-reader-cmd-c-copy.md) | ✅ | ✅ | macOS 小说阅读器选中正文后 ⌘C 无法复制 |
| [BUG-4203](bugs/BUG-4203-music-lyrics-lrclib-romaji-for-japanese.md) | ✅ | ✅ | 音乐歌词：日文歌拿到 LRCLIB 罗马音版（不检查歌词书写系统） |
| [BUG-4202](bugs/BUG-4202-lyrics-chapter-cross-reload.md) | ✅ | ✅ | 歌词模式跨章时歌词页整页重新加载（下一章文字已在窗口里仍刷新） |
| [BUG-4201](bugs/BUG-4201-video-menu-cover-missing.md) | ✅ | ✅ | 视频库首页行卡右键菜单头部不显示刮削海报、标题是原始文件名 |
| [BUG-4200](bugs/BUG-4200-ios-nested-popup-solid-panel-transparent.md) | ✅ | ✅ | iOS 嵌套查词：透明度不被允许时子层实底压在正文上整块透明 |
| [BUG-4199](bugs/BUG-4199-android-play-services-status-collapsed.md) | ✅ | ✅ | 安卓系统 OCR 把 Play 服务所有异常码合成「缺失/停用/过旧」一句，丢掉原始码，给不出准确失败原因 |
| [BUG-4198](bugs/BUG-4198-music-desktop-lyric-lookup-no-pause.md) | ✅ | ✅ | Music desktop lyric lookups ignore Pause while looking up words |
| [BUG-4197](bugs/BUG-4197-interconnect-standalone-subtitle-book-plain.md) | ✅ | ✅ | 互联：独立字幕书（字幕 + 音频、无 EPUB）在对端只显示成一本没有音频的普通书 |
| [BUG-4196](bugs/BUG-4196-music-desktop-lyric-fixed-two-lines.md) | ✅ | ✅ | Music desktop lyric always shows two lines; ignores Sentences shown |
| [BUG-4195](bugs/BUG-4195-movie-pack-main-by-title.md) | ✅ | ✅ | movie-pack-main-by-title |
| [BUG-4194](bugs/BUG-4194-video-secondary-forced-anchor-overlaps-pos.md) | ✅ | ✅ | 副字幕被强制置顶后与同轨顶部定位字幕叠字、控制条显隐时一个动一个不动 |
| [BUG-4193](bugs/BUG-4193-background-tasks-sheet-edge-and-srs-stats-narrow.md) | ✅ | ✅ | 后台任务弹层行贴边 / 复习页窄屏统计卡并排挤压 |
| [BUG-4192](bugs/BUG-4192-ios-manga-solo-title-shelf.md) | ✅ | ✅ | ios-manga-solo-title-shelf |
| [BUG-4191](bugs/BUG-4191-gal-attached-state-not-in-feedback-log.md) | ✅ | ✅ | attached 表面隐藏多久、为什么隐藏，反馈日志里查不到 |
| [BUG-4190](bugs/BUG-4190-game-library-settings-submenu-offscreen.md) | ✅ | ✅ | 游戏库最右侧条目右键菜单里的「设置」子菜单打不开 |
| [BUG-4189](bugs/BUG-4189-srs-design-skin-covers-wallpaper.md) | ✅ | ✅ | 复习卡面「跟随设计系统」铺不透明底色盖住壁纸，与 Fushi 卡片不一致 |
| [BUG-4188](bugs/BUG-4188-srs-conflicts-confirm-all-greyed.md) | ✅ | ✅ | 同步冲突页只有重复笔记时右上角「全部确认」是一颗灰掉点不动的按钮 |
| [BUG-4187](bugs/BUG-4187-srs-duplicate-groups-reads-all-edits.md) | ✅ | ✅ | 打开同步冲突页把重复建议里每条笔记的全部修改记录读回，大库 22 万条 / 441 MB 后进程被杀 |
| [BUG-4186](bugs/BUG-4186-web-video-progress-extrapolates-while-stalled.md) | ✅ | ✅ | 网页视频（Netflix）跳转后站点卡住，进度条仍按外推往前走 |
| [BUG-4185](bugs/BUG-4185-web-video-study-chars-zero.md) | ✅ | ✅ | 内置浏览器 / 扩展里看网页视频（YouTube）只计时长，字幕字数恒为 0 |
| [BUG-4184](bugs/BUG-4184-web-page-flip-comic-not-detected.md) | ✅ | ✅ | 内置浏览器把 canvas / 跨页翻页式漫画试读页认不成漫画 |
| [BUG-4183](bugs/BUG-4183-interconnect-host-update-lan-only.md) | ✅ | ✅ | 互联主机版本卡写「只能在局域网内让主机更新」，异地已配对设备被信任区门拒 |
| [BUG-4182](bugs/BUG-4182-audiobook-clip-unaligned-utterance.md) | ✅ | ✅ | 有声书导出片段视频：第二句只有声音没字幕（对齐数据把漏听台词并入下一句，导出窗口本身正确） |
| [BUG-4181](bugs/BUG-4181-vertical-arrow-symbol-lookup-column-start.md) | 🚧 | 🚧 | 竖排点「↓」符号查出列首「顔」（未复现，缺原书 DOM） |
| [BUG-4180](bugs/BUG-4180-webview-floating-menu-no-close-on-selection-end.md) | ✅ | ✅ | Android 查词弹窗 search/copy 浮动菜单选区结束后不关，盖住制卡按钮 |
| [BUG-4179](bugs/BUG-4179-manga-latin-ocr-words-glued.md) | ✅ | ✅ | 英文漫画 OCR 点词查不到：叠加层丢掉词间空格与换行，取词把整行粘成一个词 |
| [BUG-4178](bugs/BUG-4178-srs-profile-conflict-candidate-info.md) | ✅ | ✅ | 复习同步冲突弹窗候选只有名字和 uid，看不出该选哪份 |
| [BUG-4177](bugs/BUG-4177-mihon-android-pref-save-returns-stale.md) | ✅ | ✅ | Android 上扩展源偏好点 SAVE 后 Token 丢失（偏好桥回传上一拍的旧值） |
| [BUG-4176](bugs/BUG-4176-music-track-duplicated-by-path-spelling.md) | ✅ | ✅ | 同一个音频文件在曲库里出现两次（路径拼法随扫描根而变） |
| [BUG-4175](bugs/BUG-4175-pure-audio-in-video-library.md) | ✅ | ✅ | 广播剧 CD 的 mp3/flac 出现在视频库：纯音频改归音乐库 |
| [BUG-4174](bugs/BUG-4174-settings-segment-hidden-last-row.md) | ✅ | ✅ | 设置分段分组末行没有组尾圆角：空的「待发卡片」行以零尺寸混进组尾 |
| [BUG-4173](bugs/BUG-4173-gal-two-line-only-second-lookup.md) | 🚧 | 🚧 | 外部窗口挖矿两行台词只有第二行能查（金色ラブリッチェ） |
| [BUG-4172](bugs/BUG-4172-srs-defs-collapsed-top-clipped.md) | ✅ | ✅ | 复习卡窄版式背面释义上沿被切（第一条释义的词典卡头 / 词头不在画面里） |
| [BUG-4171](bugs/BUG-4171-video-settings-tab-switch-entrance-replay.md) | ✅ | ✅ | video-settings-tab-switch-entrance-replay |
| [BUG-4132](bugs/BUG-4132-manga-rtl-slider-readout-direction.md) | ✅ | ✅ | 漫画右开本底部进度栏当前页 / 总页数与已读高亮方向反了 |
| [BUG-4131](bugs/BUG-4131-video-auto-resume-replays-completed.md) | ✅ | ✅ | 视频播完等下一集倒计时期间，自动续播路径把当前视频从头重播 |
| [BUG-4130](bugs/BUG-4130-video-jump-back-double-button.md) | ✅ | ✅ | 视频顶栏「返回」跳转按钮在圆胶囊里叠出方块，像两颗按钮 |
| [BUG-4129](bugs/BUG-4129-side-panel-drag-autoscroll-shrinkwrap-ancestor.md) | ✅ | ✅ | side-panel-drag-autoscroll-shrinkwrap-ancestor |
| [BUG-4128](bugs/BUG-4128-asr-video-model-variant-flips-on-gpu-budget.md) | 🚧 | 🚧 | asr-video-model-variant-flips-on-gpu-budget |
| [BUG-4127](bugs/BUG-4127-webview-windows-unknown-display-null-check.md) | ✅ | ✅ | Windows WebView build 读 FlutterView.display 空断言（视图 displayId 不在引擎显示器表里） |
| [BUG-4126](bugs/BUG-4126-android-lyrics-mode-heat.md) | ✅ | ✅ | Android 有声书歌词模式发热：被歌词覆盖层盖住的阅读器层仍按 vsync 请帧，每帧拖着 Hybrid Composition 全屏 overlay 合成 |
| [BUG-4125](bugs/BUG-4125-video-home-continue-adaptive-cover.md) | ✅ | ✅ | 视频首页「继续观看」竖图被垫模糊塞进 16:9，大卡旁窄卡标题被挤没 |
| [BUG-4124](bugs/BUG-4124-ios-island-clipped-and-large-widget-overflow.md) | ✅ | ✅ | ios-island-clipped-and-large-widget-overflow |
| [BUG-4123](bugs/BUG-4123-music-lookup-popup-cover-theme.md) | ✅ | ✅ | music-lookup-popup-cover-theme |
| [BUG-4122](bugs/BUG-4122-srs-reposition-probe-delegated.md) | ✅ | ✅ | Fushi 复习下按词频重排新卡报 AnkiRepositionUnsupportedException：探测委派给了 Anki 后端 |
| [BUG-4121](bugs/BUG-4121-mpv-cache-on-disk-without-cache-dir.md) | ✅ | ✅ | 每次开网络流 mpv 报 "Failed to create file cache" |
| [BUG-4120](bugs/BUG-4120-linux-x11-video-software-rendering.md) | ✅ | ✅ | Linux X11（Steam 游戏模式）视频走 mpv 软件渲染、卡顿 |
| [BUG-4119](bugs/BUG-4119-linux-lan-scan-without-avahi.md) | ✅ | ✅ | linux-lan-scan-without-avahi |
| [BUG-4118](bugs/BUG-4118-update-cleanup-deletes-shared-temp.md) | ✅ | ✅ | 非 Windows 的更新清理在共享临时目录里删别的程序的文件 |
| [BUG-4117](bugs/BUG-4117-external-lookup-never-opens-dictionary.md) | ✅ | ✅ | app 外显式查词（深链 / fushi_cli）只排队、不打开查词页 |
| [BUG-4116](bugs/BUG-4116-lan-discovery-stop-without-avahi.md) | ✅ | ✅ | Linux 无 Avahi 时局域网发现停止抛空检查异常 |
| [BUG-4115](bugs/BUG-4115-immersive-media-pages-window-not-draggable.md) | ✅ | ✅ | Windows 音乐歌词页 / 有声书歌词模式 / 小说阅读器里拖不动窗口 |
| [BUG-4114](bugs/BUG-4114-webview-windows-frame-pacing.md) | ✅ | ✅ | Windows WebView 纹理桥取帧相位抖动，歌词换句 / 滚轮看着掉帧 |
| [BUG-4113](bugs/BUG-4113-work-profile-session-partial-scope.md) | ✅ | ✅ | 作品级配置会话只覆盖阅读样式 / 悬浮字幕 / 查词：进书不换 Anki 牌组、复习制卡目标、主题、视频字幕样式与字体，Android 弹窗 / 悬浮词典仍按全局配置 |
| [BUG-4112](bugs/BUG-4112-apple-widget-parity-lost-in-merge.md) | ✅ | ✅ | apple-widget-parity-lost-in-merge |
| [BUG-4111](bugs/BUG-4111-ankiconnect-reposition-due-rejected.md) | ✅ | ✅ | AnkiConnect 下「按词频重排新卡」被拒——新版 AnkiConnect 禁写 due |
| [BUG-4110](bugs/BUG-4110-short-clip-sidecar-dropped.md) | ✅ | ✅ | 短片（识别稿少于 30 行）的外挂字幕在自动字幕生成里整条被丢 |
| [BUG-4109](bugs/BUG-4109-player-cover-resume-tabs.md) | ✅ | ✅ | 播放页退出后浏览器标签页不续播；有声书 / 音乐播放页盖住浏览器不按住网页 |
| [BUG-4108](bugs/BUG-4108-epub-utf8-mojibake-windows.md) | ✅ | ✅ | Windows 中文系统上 EPUB 正文 UTF-8 弯引号显示成「鈥檛」：WebView2 拦截响应丢了 charset |
| [BUG-4107](bugs/BUG-4107-srs-mining-no-background-queue.md) | ✅ | ✅ | 挖词目标 = Fushi 复习时没有后台制卡队列：每张卡都同步写完才返回 |
| [BUG-4106](bugs/BUG-4106-popup-header-meta-resize-observer-loop.md) | ✅ | ✅ | 查词弹窗词头元数据列 ResizeObserver 同步写布局：每次弹窗变宽都报 loop 错误灌满错误日志，且逐词条强制回流 |
| [BUG-4105](bugs/BUG-4105-webdav-href-raw-non-ascii.md) | ✅ | ✅ | WebDAV 同步根 PROPFIND href 含裸日文字符时 Uri.decodeFull 抛 Illegal percent encoding |
| [BUG-4104](bugs/BUG-4104-srs-rated-chip-lingers.md) | ✅ | ✅ | srs-rated-chip-lingers |
| [BUG-4103](bugs/BUG-4103-source-jump-target-no-highlight.md) | ✅ | ✅ | 卡片来源回跳落点不高亮且回看横幅下正文底部被挡 |
| [BUG-4102](bugs/BUG-4102-ios-metrickit-oversized-crash-drops-stack.md) | ✅ | ✅ | iOS 崩溃诊断调用树超 256 KB 时丢掉崩溃线程与机型 / 构建号 |
| [BUG-4101](bugs/BUG-4101-windows-webview-creation-error-controller-type.md) | ✅ | ✅ | Windows WebView2 创建失败时 sentinel 恢复链因控制器类型错 TypeError，PlatformException 再作为未捕获异常冒两次 |
| [BUG-4100](bugs/BUG-4100-srs-browse-preview-kaishi-blank.md) | 🚧 | 🚧 | Kaishi（Anki 卡型）卡在浏览器预览中空白，根因未定位 |
| [BUG-4099](bugs/BUG-4099-srs-passphrase-dialog-keyboard-overflow.md) | ✅ | ✅ | 复习数据位置「开启加密」口令弹窗键盘弹出后内容被裁 |
| [BUG-4098](bugs/BUG-4098-ai-resources-burned-in-unflagged.md) | ✅ | ✅ | AI 助手把硬字幕 / 只有配音的资源当同等候选推荐给学习 |
| [BUG-4097](bugs/BUG-4097-music-album-cover-under-top-bar.md) | ✅ | ✅ | MD3 专辑页 / 单曲详情页首项被悬浮顶栏盖住 |
| [BUG-4096](bugs/BUG-4096-ass-drawing-offset-by-bbox-min.md) | ✅ | ✅ | ASS 矢量绘图遮罩落点减掉了包围盒最小角，与 libass 错位成白条 |
| [BUG-4095](bugs/BUG-4095-video-web-return-bar-under-caption.md) | ✅ | ✅ | video-web-return-bar-under-caption |
| [BUG-4094](bugs/BUG-4094-paired-host-mine-failure-unlabeled.md) | ✅ | ✅ | 开着「制卡到已配对设备」时主机 Anki 落卡失败，客户端只显示「连不上 AnkiConnect」看不出是主机 |
| [BUG-4093](bugs/BUG-4093-inline-notice-actions-mid-banner.md) | ✅ | ✅ | 横幅（FushiInlineNotice）同行动作按钮停在横幅中间 |
| [BUG-4092](bugs/BUG-4092-video-panel-scheme-ignores-app-surface.md) | ✅ | ✅ | 播放器面板（字幕轨抽屉等）表面色与自定义主题页面底色不同族 |
| [BUG-4091](bugs/BUG-4091-ass-style-transfer-japanese-italic.md) | ✅ | ✅ | 参考英语ASS生成的日语ASS整行变斜体 |
| [BUG-4090](bugs/BUG-4090-tv-job-single-movie-file-organize-fails.md) | ✅ | ✅ | 剧集身份的下载任务下到单文件剧场版，整理报 unable to determine episode number |
| [BUG-4089](bugs/BUG-4089-ms-translator-tts-tfettts-500.md) | ✅ | ✅ | 微软翻译朗读恒失败：bing tfettts 接口已弃用 |
| [BUG-4088](bugs/BUG-4088-web-browser-enter-ignores-address.md) | ✅ | ✅ | web-browser-enter-ignores-address |
| [BUG-4087](bugs/BUG-4087-advanced-mining-srs-deck-ignored.md) | ✅ | ✅ | 高级制卡在挖词目标为 Fushi 复习时仍列 Anki 牌组、所选牌组不生效 |
| [BUG-4086](bugs/BUG-4086-download-task-search-ctrl-f.md) | ✅ | ✅ | 浏览 › 下载任务页按 Ctrl+F 不聚焦任务搜索框 |
| [BUG-4085](bugs/BUG-4085-video-subtitle-lookup-highlight-leading-punct.md) | ✅ | ✅ | 视频字幕查词高亮落在句首括号上，没覆盖真正查到的词 |
| [BUG-4084](bugs/BUG-4084-web-browser-hidden-tab-autoplay.md) | ✅ | ✅ | 浏览页被视频页盖住时网页预告片仍自动播放 |
| [BUG-4083](bugs/BUG-4083-extension-mined-panel-transparent.md) | ✅ | ✅ | 浏览器扩展「卡片已在 Anki 中」面板底板透明，字叠字 |
| [BUG-4082](bugs/BUG-4082-manga-macos-context-menu-stack.md) | ✅ | ✅ | macOS 漫画阅读器右键菜单不消失、重复叠加 |
| [BUG-4081](bugs/BUG-4081-shelf-contact-shadow-dot.md) | ✅ | ✅ | shelf-contact-shadow-dot |
| [BUG-4080](bugs/BUG-4080-reader-lookup-highlight-invisible-light-theme.md) | ✅ | ✅ | 浅色跟随主题下阅读器查词选区高亮几乎看不出来 |
| [BUG-4079](bugs/BUG-4079-reader-focus-steals-dialog-keyboard.md) | ✅ | ✅ | 小说阅读器高级制卡对话框的句子输入框键盘弹出即收回 |
| [BUG-4078](bugs/BUG-4078-lyrics-overlay-menu-duplicate-seek.md) | ✅ | ✅ | 歌词覆盖层 ⋯ 菜单的 -10s / +10s 与播放器上的 ±10 键重复 |
| [BUG-4077](bugs/BUG-4077-android-startup-scudo-oom-loop-pre-23152.md) | ✅ | ✅ | Android 启动约 6 s 内 Scudo OOM 中止并反复重启（23152 之前的版本） |
| [BUG-4076](bugs/BUG-4076-desktop-unexpected-exit-no-evidence.md) | 🚧 | 🚧 | 桌面端无原生证据的「意外退出」（Windows 22838+ / macOS） |
| [BUG-4075](bugs/BUG-4075-mobile-srs-sync-memory-exhaustion.md) | ✅ | ✅ | iOS / Android 互联 SRS 同步中内存耗尽（SIGABRT / Scudo OOM / Dart Out of Memory） |
| [BUG-4074](bugs/BUG-4074-windows-update-handoff-false-crash-pre-22838.md) | ✅ | ✅ | Windows 应用内更新交接被误报「停在前台时没了」（22838 之前的版本） |
| [BUG-4073](bugs/BUG-4073-windows-uia-hittest-av.md) | ✅ | ✅ | Windows flutter_windows.dll+0x133cb 访问冲突：UIA HitTestSync 打到失步的 AX 节点 |
| [BUG-4072](bugs/BUG-4072-android-audioservice-headless-main-false-startup-crash.md) | ✅ | ✅ | 无界面拉起的进程跑 main()，被判「启动即闪退」（Android audio_service / iOS 后台拉起） |
| [BUG-4071](bugs/BUG-4071-android-exit-importance-overrides-marker.md) | ✅ | ✅ | Android 后台被厂商杀进程仍被判「停在前台时没了」弹闪退报告 |
| [BUG-4070](bugs/BUG-4070-interconnect-ipv6-href-brackets.md) | ✅ | ✅ | 互联 / WebDAV 走 IPv6 地址时子路径丢方括号，SRS 同步每轮 Invalid port |
| [BUG-4069](bugs/BUG-4069-macos-screen-ocr-slow-and-wrong-lookup.md) | ✅ | ✅ | macOS 应用外截屏识字 4K 屏要一分钟以上才出行框，点字查词总是「ー」 |
| [BUG-4068](bugs/BUG-4068-ai-agent-restored-turn-cannot-continue.md) | ✅ | ✅ | AI 助手一轮中途存档后进程没了：读回的会话显示空白失败 / 假拒绝，且再也续不上 |
| [BUG-4067](bugs/BUG-4067-ai-agent-remote-session-history.md) | ✅ | ✅ | 远端执行的 AI 助手会话没有历史记录，host 端也看不到 |
| [BUG-4066](bugs/BUG-4066-feedback-overlap-no-material.md) | 🚧 | 🚧 | 不应该重叠（反馈无截图，未定位） |
| [BUG-4065](bugs/BUG-4065-feedback-bottom-left-image-no-material.md) | ✅ | ✅ | 歌词模式左下角插图卡不自动收起 |
| [BUG-4064](bugs/BUG-4064-video-volume-popover-md2-slider.md) | ✅ | ✅ | 视频音量浮层仍是 MD2 圆钮细轨、外框不分设计系统 |
| [BUG-4063](bugs/BUG-4063-filled-field-label-clipped-desktop-density.md) | ✅ | ✅ | 带标题输入框 / 下拉的浮起标题贴住或骑出填充块上沿（文字显示不全） |
| [BUG-4062](bugs/BUG-4062-srs-type-answer-unsupported.md) | ✅ | ✅ | 迁移后打字输入卡变成基础卡 |
| [BUG-4061](bugs/BUG-4061-srs-first-review-rating-guide.md) | ✅ | ✅ | 首次复习不说明四个评分按钮 |
| [BUG-4060](bugs/BUG-4060-srs-home-review-today-stats.md) | ✅ | ✅ | 首页复习面板缺少今日复习统计 |
| [BUG-4059](bugs/BUG-4059-srs-browse-preview-webview-vs-native.md) | ✅ | ✅ | 浏览预览与复习实际卡面不一致 |
| [BUG-4058](bugs/BUG-4058-srs-front-sentence-no-target-highlight.md) | ✅ | ✅ | 复习卡正面例句不高亮目标词 |
| [BUG-4057](bugs/BUG-4057-android-online-anime-black-video.md) | 🚧 | 🚧 | Android 在线动画源视频全部黑屏（只有播放器界面） |
| [BUG-4056](bugs/BUG-4056-scrape-locale-empty-follows-ui-not-original.md) | ✅ | ✅ | 刮削资料语言留空时跟随界面语言而非作品原语言 |
| [BUG-4055](bugs/BUG-4055-app-video-scan-never-prunes-deleted-files.md) | ✅ | ✅ | app 本地视频来源重扫从不回收已删除文件，删掉的视频留在待确认刮削队列 |
| [BUG-4054](bugs/BUG-4054-sync-unchanged-books-slow.md) | ✅ | ✅ | 同步时未变的书和统计仍逐本往返、整份重下 |
| [BUG-4053](bugs/BUG-4053-browser-ext-arrows-hijacked-without-subtitles.md) | ✅ | ✅ | 浏览器扩展字幕没开时左右键仍被上一句下一句接管 |
| [BUG-4052](bugs/BUG-4052-browser-ext-seek-hold-speed-shortcuts.md) | ✅ | ✅ | 浏览器扩展缺按秒快退快进与按住临时倍速快捷键，设置说明写死旧键 |
| [BUG-4051](bugs/BUG-4051-browser-floating-player-btn-touch.md) | ✅ | ✅ | 安卓应用内浏览器看油管时找不到换字幕的 Fushi 播放器按钮 |
| [BUG-4050](bugs/BUG-4050-mac-reader-click-lookup-dead-until-reopen.md) | 🚧 | 🚧 | macOS 阅读器点词不查词、退出重进恢复 |
| [BUG-4049](bugs/BUG-4049-popup-selection-text-plain.md) | ✅ | ✅ | 制卡字段 popup-selection-text 拍平成纯文本 |
| [BUG-4048](bugs/BUG-4048-lookup-tab-nested-mining-no-sentence.md) | ✅ | ✅ | 查词页释义里点词叠出的浮层制卡例句恒空 |
| [BUG-4047](bugs/BUG-4047-popup-dict-long-press-also-toggles.md) | ✅ | ✅ | 查词弹窗长按词典标题选词典松开后又折叠该词典 |
| [BUG-4046](bugs/BUG-4046-gal-attached-mining-hides-surfaces.md) | ✅ | ✅ | 游戏制卡期间查词卡消失、点不了别的词、hook 文本不更新；制卡后主界面打不开 |
| [BUG-4045](bugs/BUG-4045-gal-mining-serial-blocks-next-card.md) | ✅ | ✅ | 游戏制卡整张卡串行：上一张卡编码 / 写库期间下一张卡无法采样（无后台制卡队列） |
| [BUG-4044](bugs/BUG-4044-interconnect-quality-no-original-auto-literal-lan.md) | ✅ | ✅ | 互联播放缺「原画」档，「自动」按地址字面量判局域网，在家也看不到原片 |
| [BUG-4043](bugs/BUG-4043-video-remote-host-default-subtitle-hidden-by-selection.md) | ✅ | ✅ | 互联远端视频有字幕选择时 host 默认字幕从菜单消失 |
| [BUG-4042](bugs/BUG-4042-macos-popup-header-button-clipped.md) | ✅ | ✅ | macOS 查词弹窗右上角调节按钮被右边缘裁掉一半 |
| [BUG-4041](bugs/BUG-4041-dict-render-strange-symbols.md) | ✅ | ✅ | 词典释义里出现奇怪符号 |
| [BUG-4040](bugs/BUG-4040-shinmeikai-headword-kanji-mark-render.md) | ✅ | ✅ | 新明解国語辞典词头表外字标注渲染异常 |
| [BUG-4039](bugs/BUG-4039-linux-lookup-popup-content-invisible.md) | — | — | Linux 查词弹窗词典内容不显示但可点击、可制卡 |
| [BUG-4038](bugs/BUG-4038-srs-lookup-expanded-bottom-clipped.md) | ✅ | ✅ | 复习卡背面释义展开后底部被截断且其他词典消失 |
| [BUG-4037](bugs/BUG-4037-srs-lookup-popup-flash-below-then-above.md) | — | — | 复习卡查词弹窗先在下方出现再跳到上方 |
| [BUG-4036](bugs/BUG-4036-dict-style-preview-theme-after-unmount.md) | ✅ | ✅ | 离开词典样式页时预览续体读已卸载 context 空断言 |
| [BUG-4035](bugs/BUG-4035-srs-native-lookup-no-highlight.md) | ✅ | ✅ | 复习卡原生卡面查词后卡面上没有被查词高亮 |
| [BUG-4034](bugs/BUG-4034-anki-reposition-editor-open.md) | — | — | Anki 卡组按词频重排失败（AnkiConnect 拒绝全部写入：有编辑器开着） |
| [BUG-4033](bugs/BUG-4033-srs-legacy-mining-tags-no-source.md) | ✅ | ✅ | 旧 fushi / hibiki 制的卡统计页「制卡来源」认不出出处 |
| [BUG-4032](bugs/BUG-4032-srs-anki-template-audio-dom-contract.md) | ✅ | ✅ | eggrolls 卡组复习时不播单词音频（卡面外壳不满足 Anki reviewer 的 DOM 契约） |
| [BUG-4031](bugs/BUG-4031-srs-review-no-rating-feedback.md) | ✅ | ✅ | SRS 评分后没有任何结果提示 |
| [BUG-4030](bugs/BUG-4030-srs-review-undo-lost-on-reentry.md) | ✅ | ✅ | SRS 退出再进复习页后无法撤销上一次评分 |
| [BUG-4029](bugs/BUG-4029-gal-subtitle-drops-leading-quote.md) | ✅ | ✅ | 游戏抓取文本进字幕窗后丢句首「、偶尔先重复上一句三遍 |
| [BUG-4028](bugs/BUG-4028-windows-update-new-instance-locks-dll.md) | ✅ | ✅ | Windows 应用内更新：安装期间新启动的 Fushi 占用 DLL 致整包回滚 |
| [BUG-4027](bugs/BUG-4027-lyrics-modern-wide-missing-stats.md) | ✅ | ✅ | 歌词模式新版宽屏缺阅读速度 / 已读字数 / 阅读时长 |
| [BUG-4026](bugs/BUG-4026-lyrics-esc-exits-book.md) | ✅ | ✅ | 歌词模式按 Esc 先回阅读器、要再按一次才回书架 |
| [BUG-4025](bugs/BUG-4025-manga-download-bytes-as-pages.md) | ✅ | ✅ | 漫画下载进度把字节数显示成页数 |
| [BUG-4024](bugs/BUG-4024-video-continue-watching-streaming-series-scattered.md) | ✅ | ✅ | 继续观看里 Netflix 等流媒体剧集按集散开、不归组 |
| [BUG-4023](bugs/BUG-4023-video-mobile-hidden-subtitle-no-reveal.md) | ✅ | ✅ | 移动端隐藏字幕播放中无从唤出：点开进度条也不显示 |
| [BUG-4022](bugs/BUG-4022-video-autoplay-drops-immersive-and-series-volume.md) | ✅ | ✅ | 自动连播（本地换集）退出沉浸锁定，音量不跟随系列 |
| [BUG-4021](bugs/BUG-4021-video-immersive-long-press-speed.md) | ✅ | ✅ | 沉浸锁定时长按画面仍会临时加速，不跟随沉浸模式档位 |
| [BUG-4020](bugs/BUG-4020-video-external-subtitle-chars-zero.md) | ✅ | ✅ | 视频外挂字幕（调轴后）字幕字数统计恒为 0 |
| [BUG-4016](bugs/BUG-4016-lyrics-modern-stats-hidden.md) | ✅ | ✅ | 歌词模式新版底栏自动收起，阅读速度/进度/时间读数随之消失 |
| [BUG-4014](bugs/BUG-4014-srs-sync2-device-names.md) | ✅ | ✅ | srs-sync2-device-names |
| [BUG-4013](bugs/BUG-4013-ios-virtual-address-exhaustion.md) | ✅ | ✅ | iOS 同步 / 播歌 / 浏览器搜索时闪退（进程虚拟地址空间耗尽） |
| [BUG-4012](bugs/BUG-4012-srs-rwkv-replay-oom.md) | ✅ | ✅ | srs-rwkv-replay-oom |
| [BUG-4011](bugs/BUG-4011-srs-sync2-duplicate-migration-streams.md) | ✅ | ✅ | 复习同步里同一份旧库被两台设备各包一遍，操作日志与修改记录成双 |
| [BUG-4010](bugs/BUG-4010-lyrics-collapse-chrome-jump.md) | ✅ | ✅ | 歌词模式宽屏底栏收起时字幕跳走、看不到当前句 |
| [BUG-4009](bugs/BUG-4009-apple-music-web-login-unauthorized.md) | ✅ | ✅ | apple-music-web-login-unauthorized |
| [BUG-4008](bugs/BUG-4008-page-curl-back-bleed-and-manga-letterbox.md) | ✅ | ✅ | page-curl-back-bleed-and-manga-letterbox |
| [BUG-4007](bugs/BUG-4007-lyrics-window-blank-tail.md) | ✅ | ✅ | 歌词模式自动播放一段后后面的文字空白、拨过去整页刷新 |
| [BUG-4006](bugs/BUG-4006-srs-store-same-uid-retired.md) | ✅ | ✅ | srs-store-same-uid-retired |
| [BUG-4005](bugs/BUG-4005-srs-sync2-alias-dedup.md) | ✅ | ✅ | srs-sync2-alias-dedup |
| [BUG-4004](bugs/BUG-4004-srs-sync2-head-references-unuploaded-segment.md) | ✅ | ✅ | 复习同步 head 引用了位置上没有的段，读者待应用永久卡住 |
| [BUG-4003](bugs/BUG-4003-game-stream-mining-ignores-target.md) | ✅ | ✅ | 游戏串流制卡无视主机挖词目标、一律发往 Anki |
| [BUG-4002](bugs/BUG-4002-gal-session-survives-game-exit.md) | ✅ | ✅ | 附加 / 启动的游戏关掉后捕获会话仍显示正在监听 |
| [BUG-4001](bugs/BUG-4001-srs-android-temp-store-oom.md) | ✅ | ✅ | Android 上大 srs.db 做备份导出 / 整理时 Scudo OOM 闪退 |
| [BUG-4000](bugs/BUG-4000-srs-legacy-lapis-card-type-flags-empty.md) | ✅ | ✅ | 旧 Lapis 迁来的 Fushi 卡片四个卡型开关全空，正面不显示例句 |
| [BUG-3999](bugs/BUG-3999-srs-new-device-ingest-slow.md) | ✅ | ✅ | 新设备从同步文件夹收复习数据极慢 |
| [BUG-3998](bugs/BUG-3998-subtitle-batch-mixed-versions.md) | ✅ | ✅ | 合集批量下载字幕逐集混排不同版本 |
| [BUG-3997](bugs/BUG-3997-asr-gpu-vram-held-after-transcription.md) | ✅ | ✅ | 每次转录漏一个不退出的后台 isolate（「GPU 转录后显存常驻」未复现） |
| [BUG-3996](bugs/BUG-3996-srs-folder-sync-no-progress.md) | ✅ | ✅ | SRS 文件夹位置同步整轮停在「正在准备」、不留面包屑 |
| [BUG-3995](bugs/BUG-3995-subtitle-ai-reply-truncated-retry.md) | ✅ | ✅ | 整季生成字幕 AI 校对暂停：AI 回复多次不完整 |
| [BUG-3994](bugs/BUG-3994-study-clock-covering-overlays.md) | ✅ | ✅ | 盖住学习页的弹层 / 整页不停学习计时（只认 PageRoute，漫画 / PDF / 浏览器无判据） |
| [BUG-3993](bugs/BUG-3993-media-server-header-under-status-bar.md) | ✅ | ✅ | media-server-header-under-status-bar |
| [BUG-3992](bugs/BUG-3992-browser-shortcuts-dead-after-unfocus.md) | ✅ | ✅ | 浏览器 Ctrl+F 等快捷键在焦点离开地址栏后失效 |
| [BUG-3991](bugs/BUG-3991-browser-svg-favicon-letter.md) | ✅ | ✅ | 浏览器标签页图标退回首字母（站点声明 SVG favicon） |
| [BUG-3990](bugs/BUG-3990-browser-tab-strip-gap.md) | ✅ | ✅ | 浏览器顶部活动标签不贴地址栏、中间露 6dp 缝 |
| [BUG-3989](bugs/BUG-3989-srs-v1-media-migration-never-finishes.md) | ✅ | ✅ | srs-v1-media-migration-never-finishes |
| [BUG-3988](bugs/BUG-3988-srs-deck-settings-slow-open.md) | ✅ | ✅ | srs-deck-settings-slow-open |
| [BUG-3987](bugs/BUG-3987-srs-timeline-restore-empty-templates.md) | ✅ | ✅ | srs-timeline-restore-empty-templates |
| [BUG-3986](bugs/BUG-3986-online-source-dash-external-audio.md) | ✅ | ✅ | online-source-dash-external-audio |
| [BUG-3985](bugs/BUG-3985-control-layout-drag-edge-autoscroll.md) | ✅ | ✅ | control-layout-drag-edge-autoscroll |
| [BUG-3984](bugs/BUG-3984-video-remote-subtitle-state-model.md) | ✅ | ✅ | video-remote-subtitle-state-model |
| [BUG-3983](bugs/BUG-3983-srs-autoplay-hidden-media.md) | ✅ | ✅ | srs-autoplay-hidden-media |
| [BUG-3982](bugs/BUG-3982-srs-card-selection-gesture-ownership.md) | ✅ | ✅ | srs-card-selection-gesture-ownership |
| [BUG-3981](bugs/BUG-3981-srs-remote-review-scope-leak-and-browse-ops.md) | ✅ | ✅ | srs-remote-review-scope-leak-and-browse-ops |
| [BUG-3980](bugs/BUG-3980-netflix-handoff-before-commit.md) | ✅ | ✅ | 浏览器 Netflix 观看页先在网页里建会话再交给播放器，同账号双会话 |
| [BUG-3979](bugs/BUG-3979-diagnostics-outside-fushi-folder.md) | ✅ | ✅ | 桌面端错误日志 / 面包屑写在用户 Documents 根，不在 Fushi 目录 |
| [BUG-3978](bugs/BUG-3978-reader-ruby-tail-tap-highlight.md) | ✅ | ✅ | 阅读器点 ruby 词的后半个基字：查的只有后半、亮的却是整个词 |
| [BUG-3977](bugs/BUG-3977-ext-youtube-queue-permanent-failure.md) | ✅ | ✅ | YouTube 批量制卡：付费视频的卡永远留队、每次生成都重跑 |
| [BUG-3976](bugs/BUG-3976-ext-prev-cue-strict.md) | ✅ | ✅ | 浏览器扩展「上一句」进句超过 600ms 只回本句句首 |
| [BUG-3975](bugs/BUG-3975-ext-audio-menu-outside-click.md) | ✅ | ✅ | 浏览器扩展：右键音频源菜单点选项即关查词窗、不播放 |
| [BUG-3974](bugs/BUG-3974-restore-positional-copy-profiles-column-shift.md) | ✅ | ✅ | restore-positional-copy-profiles-column-shift |
| [BUG-3973](bugs/BUG-3973-exit-intent-misreported-as-crash.md) | ✅ | ✅ | exit-intent-misreported-as-crash |
| [BUG-3972](bugs/BUG-3972-srs-restore-deletes-migrated-builtins.md) | ✅ | ✅ | srs-restore-deletes-migrated-builtins |
| [BUG-3971](bugs/BUG-3971-srs-sync-scheduler-hol-dup-folders.md) | ✅ | ✅ | srs-sync-scheduler-hol-dup-folders |
| [BUG-3970](bugs/BUG-3970-srs-sync-pending-backlog-loaded-whole.md) | ✅ | ✅ | srs-sync-pending-backlog-loaded-whole |
| [BUG-3969](bugs/BUG-3969-sync-compare-cards-not-selectable.md) | ✅ | ✅ | sync-compare-cards-not-selectable |
| [BUG-3968](bugs/BUG-3968-srs-browse-forever-spinner.md) | ✅ | ✅ | srs-browse-forever-spinner |
| [BUG-3967](bugs/BUG-3967-srs-builtin-template-restore.md) | ✅ | ✅ | srs-builtin-template-restore |
| [BUG-3966](bugs/BUG-3966-music-lyrics-mining-plugin-path.md) | ✅ | ✅ | music-lyrics-mining-plugin-path |
| [BUG-3965](bugs/BUG-3965-music-plugin-liked-list-refresh.md) | ✅ | ✅ | music-plugin-liked-list-refresh |
| [BUG-3964](bugs/BUG-3964-lyrics-lookup-pause-and-past-hover.md) | ✅ | ✅ | lyrics-lookup-pause-and-past-hover |
| [BUG-3963](bugs/BUG-3963-lyrics-document-input-chain.md) | ✅ | ✅ | lyrics-document-input-chain |
| [BUG-3962](bugs/BUG-3962-srs-split-executor-close-hang-and-writer-pool-wait.md) | ✅ | ✅ | srs-split-executor-close-hang-and-writer-pool-wait |
| [BUG-3961](bugs/BUG-3961-srs-concurrent-reads-serialized.md) | ✅ | ✅ | 同步跑着时打开卡片 / 牌组设置很慢：srs.db 的读全排在一条队列里 |
| [BUG-3960](bugs/BUG-3960-srs-restore-legacy-original-time.md) | ✅ | ✅ | srs-restore-legacy-original-time |
| [BUG-3959](bugs/BUG-3959-srs-sync2-synthetic-writer-ctx-bloat.md) | ✅ | ✅ | 复习同步 v2：合成写入者 `sync2:` 进了因果上下文，本机每条新修改 ctx ≈ 780 KB |
| [BUG-3958](bugs/BUG-3958-floating-ball-photo-ocr-mines-no-sentence.md) | ✅ | ✅ | 悬浮球拍照查词、悬浮字幕点字制卡没有例句 |
| [BUG-3957](bugs/BUG-3957-srs-native-pitch-graph-notation.md) | ✅ | ✅ | 复习卡原生声调图给低拍画下划线，与模板记法不一致 |
| [BUG-3956](bugs/BUG-3956-reader-lyrics-system-back-twice.md) | ✅ | ✅ | 歌词模式下系统返回要两次才回书架 |
| [BUG-3955](bugs/BUG-3955-ext-mined-duplicate-add-silently-rejected.md) | ✅ | ✅ | 浏览器扩展里已制卡的词点 ✓ 没有「是否添加重复卡」的选择，再制只得到「已存在」 |
| [BUG-3954](bugs/BUG-3954-popup-ui-text-cjk-font.md) | ✅ | ✅ | 查词弹窗「音调 · N」药丸中文字形混用 |
| [BUG-3953](bugs/BUG-3953-ai-2xx-error-body-empty-response.md) | ✅ | ✅ | 本地 LLM 回 200 错误体时 AI 助手只报「没有返回内容」 |
| [BUG-3952](bugs/BUG-3952-gal-lookup-card-middle-button-and-left-click-leak.md) | ✅ | ✅ | gal-lookup-card-middle-button-and-left-click-leak |
| [BUG-3951](bugs/BUG-3951-siglus-ninearg-harvest-festa.md) | ✅ | ✅ | Rewrite Harvest festa!（九参一代 SiglusEngine）不识别引擎：台词混入人名、内嵌查词不可用 |
| [BUG-3950](bugs/BUG-3950-ext-external-subtitle-lost-on-reload.md) | ✅ | ✅ | 扩展「查字幕」/ 外挂字幕装上后刷新网页即消失 |
| [BUG-3949](bugs/BUG-3949-interconnect-forwarded-mine-dict-media.md) | ✅ | ✅ | 经互联主机制卡，词典插图变空框 |
| [BUG-3948](bugs/BUG-3948-floating-chrome-collapsed-top-band.md) | ✅ | ✅ | 顶栏收起后顶部留一条页面底色白边盖住背景 |
| [BUG-3947](bugs/BUG-3947-srs-sync-conflicts-reads-note-content.md) | ✅ | ✅ | 牌组列表的冲突角标把整库笔记正文读回来，大库同步 / 导入后原生内存分配失败闪退 |
| [BUG-3946](bugs/BUG-3946-gal-unity-text-flood-freezes-ui.md) | ✅ | ✅ | gal-unity-text-flood-freezes-ui |
| [BUG-3945](bugs/BUG-3945-update-exit-false-crash-report.md) | ✅ | ✅ | 应用内更新 / 安装新版本后误报「意外退出」 |
| [BUG-3944](bugs/BUG-3944-siglus-enigma-plain-frame.md) | ✅ | ✅ | Rewrite+（Enigma 保护的 SiglusEngine）不识别引擎：内嵌查词要等 120 秒后才放行 Luna，且查词不可用 |
| [BUG-3943](bugs/BUG-3943-ext-subs-results-long-title-overlap.md) | ✅ | ✅ | 扩展侧边栏查字幕结果被超长番名挤压、行重叠、看不到集数 |
| [BUG-3942](bugs/BUG-3942-zh-trad-simp-lookup.md) | ✅ | ✅ | 中文词典繁简互查失败：繁体查不到简体词头、独立查词页不开简繁回落 |
| [BUG-3941](bugs/BUG-3941-ai-lan-http-base-url.md) | ✅ | ✅ | 自定义 OpenAI 兼容地址只接受 http://localhost，不接受局域网 IP |
| [BUG-3940](bugs/BUG-3940-ai-agent-json-catalog-overflow.md) | ✅ | ✅ | AI 助手降级协议把整份工具 schema 塞进系统提示，小上下文本地模型超长 |
| [BUG-3939](bugs/BUG-3939-stat-sessions-sheet-edit-jank.md) | ✅ | ✅ | stat-sessions-sheet-edit-jank |
| [BUG-3938](bugs/BUG-3938-manga-spread-offset-ignored-after-wide-page.md) | ✅ | ✅ | manga-spread-offset-ignored-after-wide-page |
| [BUG-3937](bugs/BUG-3937-ffmpeg-remote-input-bypasses-app-proxy.md) | ✅ | ✅ | ffmpeg-remote-input-bypasses-app-proxy |
| [BUG-3936](bugs/BUG-3936-srs-panorama-materializes-all-notes.md) | ✅ | ✅ | 首页全景整批物化全部带出处的笔记，2 万卡大库启动主线程 ANR / OOM |
| [BUG-3935](bugs/BUG-3935-texthooker-custom-endpoint-url.md) | ✅ | ✅ | texthooker-custom-endpoint-url |
| [BUG-3934](bugs/BUG-3934-desktop-prefs-corrupt-startup-fail.md) | ✅ | ✅ | Windows 偏好文件断电损坏后每次启动都 FormatException 失败 |
| [BUG-3933](bugs/BUG-3933-lyrics-mesh-backdrop-lattice.md) | ✅ | ✅ | lyrics-mesh-backdrop-lattice |
| [BUG-3932](bugs/BUG-3932-web-video-page-lookup-ruby-rt.md) | ✅ | ✅ | 网页视频页取词混入 ruby 注音 <rt> |
| [BUG-3931](bugs/BUG-3931-gal-lookup-card-keyboard-reaches-game.md) | ✅ | ✅ | gal-lookup-card-keyboard-reaches-game |
| [BUG-3930](bugs/BUG-3930-stale-snackbar-after-root-remount.md) | ✅ | ✅ | 根树重挂后闪退报告提示条冻结半透明、点按钮 Null check 关不掉 |
| [BUG-3929](bugs/BUG-3929-video-player-window-not-draggable.md) | ✅ | ✅ | Windows 进入视频播放器后窗口拖不动（主界面正常，上一版正常） |
| [BUG-3928](bugs/BUG-3928-secondary-subtitle-embedded-restore-lost.md) | ✅ | ✅ | 退出视频再进，内封副字幕不显示（菜单仍高亮该轨，得重选一遍） |
| [BUG-3927](bugs/BUG-3927-reader-jp-gothic-alias-theme-font.md) | ✅ | ✅ | 電書協书的章标题在换了主题字体的 Android 机上竖排叠字 |
| [BUG-3926](bugs/BUG-3926-download-subtitle-retry-drops-anilist.md) | ✅ | ✅ | download-subtitle-retry-drops-anilist |
| [BUG-3925](bugs/BUG-3925-ai-panel-tight-mode-hides-context-chip.md) | ✅ | ✅ | ai-panel-tight-mode-hides-context-chip |
| [BUG-3924](bugs/BUG-3924-srs-webview-blank-tap-needs-lookup.md) | ✅ | ✅ | srs-webview-blank-tap-needs-lookup |
| [BUG-3923](bugs/BUG-3923-reader-volume-chips-order-and-center.md) | ✅ | ✅ | 导航侧板目录页的卷 chip 行顺序错乱、当前卷不居中 |
| [BUG-3922](bugs/BUG-3922-installer-and-onboarding-localization.md) | ✅ | ✅ | 安装器只有中文、onboarding 部分文字没翻译 |
| [BUG-3921](bugs/BUG-3921-continue-card-volume-number.md) | ✅ | ✅ | continue-card-volume-number |
| [BUG-3920](bugs/BUG-3920-subtitle-search-sheet-header-scrolls-away.md) | ✅ | ✅ | subtitle-search-sheet-header-scrolls-away |
| [BUG-3919](bugs/BUG-3919-collapsible-header-dialog-intrinsics.md) | ✅ | ✅ | collapsible-header-dialog-intrinsics |
| [BUG-3918](bugs/BUG-3918-home-hero-multi-episode-still-nondeterministic.md) | ✅ | ✅ | home-hero-multi-episode-still-nondeterministic |
| [BUG-3917](bugs/BUG-3917-lyrics-choose-source-plugin-track-crash.md) | ✅ | ✅ | lyrics-choose-source-plugin-track-crash |
| [BUG-3916](bugs/BUG-3916-lyrics-plugin-merge-stale-on-parser-bump.md) | ✅ | ✅ | lyrics-plugin-merge-stale-on-parser-bump |
| [BUG-3915](bugs/BUG-3915-lyrics-plugin-cache-key-collision.md) | ✅ | ✅ | lyrics-plugin-cache-key-collision |
| [BUG-3914](bugs/BUG-3914-ort-webgpu-provider-probe.md) | ✅ | ✅ | ort-webgpu-provider-probe |
| [BUG-3913](bugs/BUG-3913-webview-resize-vram-leak.md) | ✅ | ✅ | webview-resize-vram-leak |
| [BUG-3912](bugs/BUG-3912-audio-source-refused-reported-as-dns.md) | ✅ | ✅ | 音频源「连接被拒」被报成「无法解析 host」 |
| [BUG-3911](bugs/BUG-3911-anki-sync-429-no-cooldown.md) | ✅ | ✅ | Anki 直连同步被 AnkiWeb 429 限流后无冷却，错误显示 Rust 原文 |
| [BUG-3910](bugs/BUG-3910-asr-sheet-dismiss-interrupts-transcription.md) | ✅ | ✅ | 移动端转录弹层点外部或下拉即关闭并中断转录 |
| [BUG-3909](bugs/BUG-3909-lookup-token-start-cjk-bracket.md) | ✅ | ✅ | 点〖tempering〗的 t，高亮却从〖开始 |
| [BUG-3908](bugs/BUG-3908-youtube-separated-audio-403-silent.md) | ✅ | ✅ | YouTube 分离音频流 403 后有画面无声，无回退无提示 |
| [BUG-3907](bugs/BUG-3907-remote-delete-gated-on-host-reachability.md) | ✅ | ✅ | 库页远端条目缺「从远端删除」（云盘来源没有、互联来源不看对端是否在线） |
| [BUG-3906](bugs/BUG-3906-mined-card-dialog-pops-wrong-route.md) | ✅ | ✅ | 已制过卡对话框与「未适配视频」提示叠栈后两个都关不掉 |
| [BUG-3905](bugs/BUG-3905-segmented-equal-width-truncates-longest.md) | ✅ | ✅ | 分段选择器强制等宽把最长段截成省略号 |
| [BUG-3904](bugs/BUG-3904-airing-today-blocked-by-week-fetch.md) | ✅ | ✅ | 发现页「今日放送」冷启动等整周放送表拉完才显示 |
| [BUG-3903](bugs/BUG-3903-popup-entry-nav-scroll-to-entry-start.md) | ✅ | ✅ | 查词弹窗 Alt+滚轮切词停在释义中间、切回第一条不回顶 |
| [BUG-3902](bugs/BUG-3902-video-keyboard-prev-cue-degrades.md) | ✅ | ✅ | 桌面键盘「上一句」几乎总退化成回退 3 秒 |
| [BUG-3901](bugs/BUG-3901-delete-scope-subtitle-contradiction.md) | ✅ | ✅ | 「从所有设备删除」不勾时副标题写「其他设备保留」，读成自相矛盾 |
| [BUG-3900](bugs/BUG-3900-srs-trusted-clock-ahead-rwkv-fallback.md) | ✅ | ✅ | srs-trusted-clock-ahead-rwkv-fallback |
| [BUG-3899](bugs/BUG-3899-pending-send-all-skips-failed.md) | ✅ | ✅ | 待发卡片「全部发送」跳过失败卡，提示 0/0/0 |
| [BUG-3898](bugs/BUG-3898-browser-ext-shift-keydown-lookup.md) | ✅ | ✅ | 浏览器扩展 Shift 悬停查词要晃一下鼠标才触发 |
| [BUG-3897](bugs/BUG-3897-toolbar-disabled-icon-not-dimmed.md) | ✅ | ✅ | 顶栏禁用按钮外观与可用态相同 |
| [BUG-3896](bugs/BUG-3896-home-stats-stale-after-profile-switch.md) | ✅ | ✅ | 切换配置后首页统计不刷新，仍显示上一个配置的数据 |
| [BUG-3895](bugs/BUG-3895-log-upload-body-over-limit.md) | ✅ | ✅ | 日志上传截断只截日志原文，请求体仍超接收端上限 →「日志过大，无法上传」 |
| [BUG-3894](bugs/BUG-3894-macos-storage-shared-caches.md) | ✅ | ✅ | macos-storage-shared-caches |
| [BUG-3893](bugs/BUG-3893-download-keepalive-no-wakelock.md) | ✅ | ✅ | download-keepalive-no-wakelock |
| [BUG-3892](bugs/BUG-3892-android-white-screen-srs-upgrade-on-ui-thread.md) | ✅ | ✅ | android-white-screen-srs-upgrade-on-ui-thread |
| [BUG-3891](bugs/BUG-3891-vn-sentence-mode-image-pause.md) | ✅ | ✅ | VN 按句分屏时有声书跨插图不停留；图片停留秒数不能自定义 |
| [BUG-3890](bugs/BUG-3890-apkg-reimport-deleted-notes-changed-notetype.md) | ✅ | ✅ | apkg-reimport-deleted-notes-changed-notetype |
| [BUG-3889](bugs/BUG-3889-popup-headword-drag-copy.md) | ✅ | ✅ | 查词弹窗拖选词头后 Ctrl+C 复制不了 |
| [BUG-3888](bugs/BUG-3888-video-subtitle-list-toggle-jank.md) | 🚧 | ✅ | video-subtitle-list-toggle-jank |
| [BUG-3887](bugs/BUG-3887-dictionary-download-background-keep-alive.md) | ✅ | ✅ | 推荐词典下载 / 词典自动更新切到后台就停（Android + iOS） |
| [BUG-3886](bugs/BUG-3886-eink-highlight-line-clipped-at-ruby-emphasis.md) | ✅ | ✅ | 墨水屏跟读线在注音 / 着重号处断开、字形被切（VN） |
| [BUG-3885](bugs/BUG-3885-music-player-no-volume-and-bar-close.md) | ✅ | ✅ | music-player-no-volume-and-bar-close |
| [BUG-3884](bugs/BUG-3884-maximize-button-hover-hides-caption.md) | ✅ | ✅ | maximize-button-hover-hides-caption |
| [BUG-3883](bugs/BUG-3883-media-pages-caption-bar-wastes-space.md) | ✅ | ✅ | media-pages-caption-bar-wastes-space |
| [BUG-3882](bugs/BUG-3882-video-continue-card-hover-clipped.md) | ✅ | ✅ | video-continue-card-hover-clipped |
| [BUG-3881](bugs/BUG-3881-music-library-top-bar-inconsistent.md) | ✅ | ✅ | music-library-top-bar-inconsistent |
| [BUG-3880](bugs/BUG-3880-music-source-cannot-remove.md) | ✅ | ✅ | music-source-cannot-remove |
| [BUG-3879](bugs/BUG-3879-web-mine-replay-cover-only.md) | ✅ | ✅ | web-mine-replay-cover-only |
| [BUG-3878](bugs/BUG-3878-video-remote-web-video-uncontrollable.md) | ✅ | ✅ | video-remote-web-video-uncontrollable |
| [BUG-3877](bugs/BUG-3877-srs-sync-review-lag.md) | ✅ | ✅ | srs-sync-review-lag |
| [BUG-3876](bugs/BUG-3876-srs-webview-card-lookup-gate-never-sent.md) | ✅ | ✅ | srs-webview-card-lookup-gate-never-sent |
| [BUG-3875](bugs/BUG-3875-interconnect-lists-unstreamable-videos.md) | ✅ | ✅ | interconnect-lists-unstreamable-videos |
| [BUG-3874](bugs/BUG-3874-android-debug-apk-extra-abis.md) | ✅ | ✅ | android-debug-apk-extra-abis |
| [BUG-3873](bugs/BUG-3873-kavita-pull-ignored-after-push.md) | ✅ | ✅ | Kavita→Fushi 进度拉取失效（时间基线 + 容差吞掉服务器改动） |
| [BUG-3872](bugs/BUG-3872-lyrics-narrow-illustration-entry.md) | ✅ | ✅ | lyrics-narrow-illustration-entry |
| [BUG-3871](bugs/BUG-3871-webview2-host-toplevel-steals-activation.md) | ✅ | ✅ | 应用内浏览器真鼠标点 YouTube 设置二级项仍打不开（WebView2 宿主是 owned 顶层窗口，抢走激活） |
| [BUG-3870](bugs/BUG-3870-reader-floating-leading-overflow.md) | ✅ | ✅ | reader-floating-leading-overflow |
| [BUG-3869](bugs/BUG-3869-sync-stuck-preparing-drive-listing.md) | ✅ | ✅ | sync-stuck-preparing-drive-listing |
| [BUG-3868](bugs/BUG-3868-sync-progress-stuck-on-pending-mines.md) | ✅ | ✅ | sync-progress-stuck-on-pending-mines |
| [BUG-3867](bugs/BUG-3867-host-shelf-progress-stale-after-peer-push.md) | ✅ | ✅ | host-shelf-progress-stale-after-peer-push |
| [BUG-3866](bugs/BUG-3866-bluray-menu-aacs-win-file-callback-size.md) | ✅ | ✅ | Windows 加密原盘菜单又打不开（fushi_aacs 文件回调把 seek 返回值当文件大小） |
| [BUG-3865](bugs/BUG-3865-srs-media-sync-sync-stat-freezes-ui.md) | ✅ | ✅ | 复习同步「同步卡片媒体」阶段逐个同步 stat 本机文件，UI 卡死到 ANR |
| [BUG-3864](bugs/BUG-3864-srs-review-space-dead-on-reveal.md) | 🚧 | 🚧 | 复习页空格翻到答案面后键盘失灵（Windows，未复现） |
| [BUG-3863](bugs/BUG-3863-srs-auto-reposition-freeze.md) | ✅ | ✅ | 制卡后自动重排卡死白屏、同步也卡 |
| [BUG-3862](bugs/BUG-3862-srs-profile-link-silent-keep.md) | ✅ | ✅ | 多台设备同名 profile 静默不关联、冲突只闪 toast |
| [BUG-3861](bugs/BUG-3861-srs-media-sync-full-reconcile-every-round.md) | ✅ | ✅ | 复习媒体同步每轮全量对账（媒体同步慢） |
| [BUG-3860](bugs/BUG-3860-srs-sync-self-wake-loop.md) | ✅ | ✅ | 复习同步自己唤醒自己无限循环（同步时卡顿、一直在重载） |
| [BUG-3859](bugs/BUG-3859-superseded-navigation-error-covers-page.md) | ✅ | ✅ | superseded-navigation-error-covers-page |
| [BUG-3858](bugs/BUG-3858-webview2-click-steals-focus-closes-yt-menu.md) | ✅ | ✅ | Windows 应用内浏览器点网页会把焦点抢回 Flutter，YouTube 设置菜单的二级项打不开 |
| [BUG-3857](bugs/BUG-3857-collection-long-press-waits-release.md) | ✅ | ✅ | collection-long-press-waits-release |
| [BUG-3856](bugs/BUG-3856-macos-appdelegate-super-selectors.md) | ✅ | ✅ | macOS 导入时打开访达面板后切到别的 app 再切回来必崩（AppDelegate 对 FlutterAppDelegate 没实现的 NSApplicationDelegate 方法调 super） |
| [BUG-3855](bugs/BUG-3855-emby-waf-dart-user-agent-404.md) | ✅ | ✅ | 部分 Emby 服务器的 CDN/WAF 前置按 UA 拦 Dart 默认 UA，全站回裸 404，添加服务器与登录必失败 |
| [BUG-3854](bugs/BUG-3854-ai-cannot-link-works.md) | ✅ | ✅ | 内置 AI 助手怎么都做不到「关联作品」 |
| [BUG-3853](bugs/BUG-3853-collection-longpress-haptic.md) | ✅ | ✅ | collection-longpress-haptic |
| [BUG-3852](bugs/BUG-3852-web-browser-tab-strip-caption-row-and-exit.md) | ✅ | ✅ | web-browser-tab-strip-caption-row-and-exit |
| [BUG-3851](bugs/BUG-3851-qbittorrent-52-session-cookie.md) | ✅ | ✅ | qBittorrent 5.2+ 会话 cookie 改名后外接登录失败 |
| [BUG-3850](bugs/BUG-3850-video-theme-song-hints-removed.md) | ✅ | ✅ | 已删的「跳过片头」按钮换了个实现又回来了，外加 OP 期间「♪ 曲名 · 在音乐库打开」角标，按用户决定两个提示都删 |
| [BUG-3849](bugs/BUG-3849-srs-outbox-batched-resume.md) | ✅ | ✅ | SRS 同步 v2 发件一次性全量进内存、断点整份重传、推送失败不退避 |
| [BUG-3848](bugs/BUG-3848-srs-apkg-reimport-after-delete.md) | ✅ | ✅ | 删牌组与笔记类型后重导 apkg：0 new / restored / updated 但浏览、复习、笔记类型页全为空 |
| [BUG-3847](bugs/BUG-3847-srs-rate-next-card-frame-drops.md) | ✅ | ✅ | SRS 评分后下一张卡掉帧：评分叫醒被盖住的牌组列表 + 卡面无关重建 |
| [BUG-3846](bugs/BUG-3846-desktop-drop-forbidden-after-video.md) | 🚧 | ✅ | Windows 看完视频后拖书进窗口显示禁止光标 |
| [BUG-3845](bugs/BUG-3845-manga-epub-import-rejection-silent.md) | ✅ | ✅ | 漫画导入 EPUB 失败且不留原因 |
| [BUG-3844](bugs/BUG-3844-epub-svg-cover-page.md) | ✅ | ✅ | EPUB 封面声明指向 XHTML / SVG 封面页时书架没有封面 |
| [BUG-3843](bugs/BUG-3843-torrent-ratio-limit-lifetime.md) | ✅ | ✅ | BT 分享率上限只在做种阶段截停，下载中上传不受限 |
| [BUG-3842](bugs/BUG-3842-video-loop-current-line-toggle.md) | ✅ | ✅ | 视频页没有「循环当前句」开关，精听只能反复按重播 |
| [BUG-3841](bugs/BUG-3841-video-copy-current-line-shortcut.md) | ✅ | ✅ | 视频页没有「复制当前台词」快捷键，只能开字幕列表逐行点 |
| [BUG-3840](bugs/BUG-3840-video-subtitle-list-remember-tab.md) | ✅ | ✅ | 视频字幕栏每次都从「全部」页签打开，不记得上次停在「收藏」 |
| [BUG-3839](bugs/BUG-3839-video-replay-cue-autoplay.md) | ✅ | ✅ | 视频暂停时「重播当前句 / 重播上一句」只跳到句首不起播 |
| [BUG-3838](bugs/BUG-3838-video-jump-pill-hover-flicker.md) | ✅ | ✅ | Windows 视频页「返回跳转前位置」胶囊在鼠标停在边缘时持续闪烁、上下抖动 |
| [BUG-3837](bugs/BUG-3837-video-seek-thumbnail-under-subtitle.md) | ✅ | ✅ | 进度条悬停缩略图被字幕挡住 |
| [BUG-3836](bugs/BUG-3836-video-long-press-speed-badge-stuck.md) | ✅ | ✅ | 长按倍速后徽章一直停在画面上，直到重开视频 |
| [BUG-3835](bugs/BUG-3835-leaderboard-avatar-blank-on-cold-start.md) | ✅ | ✅ | iOS 冷启动首页左上头像空白，打开排行榜 / 反馈页后才出现 |
| [BUG-3834](bugs/BUG-3834-mine-notice-switch-bypassed.md) | ✅ | ✅ | 关掉制卡成功 / 重复提示后，阅读器、弹窗就地提示与视频 OSD 仍在弹 |
| [BUG-3833](bugs/BUG-3833-lookup-page-pull-clear-and-keyboard-toggles.md) | ✅ | ✅ | 查词页：结果顶部下拉回到历史、进入自动弹键盘不可关，键盘无收起手段 |
| [BUG-3832](bugs/BUG-3832-srs-interconnect-sync-crash.md) | ✅ | ✅ | 小米设备 SRS 互联同步 / 复习记录 / 导入卡片时闪退（Dart 日志无栈） |
| [BUG-3831](bugs/BUG-3831-native-exit-reason-logging.md) | ✅ | ✅ | 原生崩溃 / 被系统杀的进程没有任何日志（反馈分诊约一半闪退卡在 Dart 日志无栈） |
| [BUG-3830](bugs/BUG-3830-audiobook-paused-explicit-skip-no-follow.md) | ✅ | ✅ | 有声书暂停时显式跳句阅读器视口不跟随 |
| [BUG-3829](bugs/BUG-3829-audiobook-jump-pill-threshold-and-lyrics-placement.md) | ✅ | ✅ | 有声书返回原位置胶囊阈值过小且歌词模式压住歌词 |
| [BUG-3828](bugs/BUG-3828-srs-macos-space-after-card-click.md) | ✅ | ✅ | macOS 点过卡面后空格不翻面（键盘桥可被卡片脚本截走 + 加取证） |
| [BUG-3827](bugs/BUG-3827-srs-card-face-webview-recreated-per-flip.md) | ✅ | ✅ | macOS 复习每次翻面 / 换卡都重建卡面 WebView（installLookup 打进死通道、卡顿） |
| [BUG-3826](bugs/BUG-3826-srs-native-audio-queue-blocks-stop.md) | ✅ | ✅ | 复习换卡后上一张音频不停（原生 just_audio play() 占住串行队列） |
| [BUG-3825](bugs/BUG-3825-lyrics-follow-breaks-without-touch.md) | ✅ | ✅ | 歌词模式没碰屏幕也会自动对齐中断、弹出「跟随音频」 |
| [BUG-3824](bugs/BUG-3824-srs-auto-sync-toggle.md) | ✅ | ✅ | 设置 › 同步加「自动同步复习数据」开关（复习数据后台同步无法单独关闭） |
| [BUG-3823](bugs/BUG-3823-srs-sync-pull-triggers-push.md) | ✅ | ✅ | 复习同步拉入的变更又触发一轮本机推送，库页横幅反复弹出、内容上下挪 |
| [BUG-3822](bugs/BUG-3822-emby-auth-header-legacy-brand.md) | ✅ | ✅ | Emby/Jellyfin 认证头仍报旧品牌 Hibiki，添加服务器失败日志无请求轨迹 |
| [BUG-3821](bugs/BUG-3821-media-server-episode-version-pick.md) | ✅ | ✅ | 媒体服务器：继续观看卡要能去详情，非续播集播放前要能选版本 |
| [BUG-3820](bugs/BUG-3820-english-ordinal-season-dirs.md) | ✅ | ✅ | 视频解析器不认 Second Season / Season Two 等英文序数季名，合集包续季目录判不出季号 |
| [BUG-3819](bugs/BUG-3819-cloud-tombstone-per-marker-round-trips.md) | ✅ | ✅ | 云同步删除墓碑阶段逐条 GET 全部远端标记，单阶段 200 s+ |
| [BUG-3818](bugs/BUG-3818-profile-delete-srs-cascade.md) | ✅ | ✅ | 删 Profile 后 srs.db 里该 uid 的复习数据与媒体目录残留（无主副本） |
| [BUG-3817](bugs/BUG-3817-video-delete-work-leaves-extras.md) | ✅ | ✅ | 删除动漫只删正片：特典与其余下载资源残留在目录 |
| [BUG-3816](bugs/BUG-3816-download-organize-multi-work-pack-collision.md) | ✅ | ✅ | 下载整理：多作品合集包续作目录无季号撞名整任务失败 |
| [BUG-3815](bugs/BUG-3815-interconnect-push-resurrects-host-deleted-book.md) | ✅ | ✅ | 互联客户端把主机「从所有设备删除」的书推回主机并清掉删除墓碑 |
| [BUG-3814](bugs/BUG-3814-advanced-mining-preview-button-stuck-after-end.md) | ✅ | ✅ | 高级制卡试听播完后按钮停在「停止」，下一次点击只是停止 |
| [BUG-3813](bugs/BUG-3813-cloud-audiobook-sync-iterates-all-books.md) | ✅ | ✅ | 云同步有声书阶段逐本遍历全部书（含漫画）且收尾阶段无进度，最后一本像卡死 |
| [BUG-3812](bugs/BUG-3812-feedback-attach-shot-shows-failed-while-uploading.md) | ✅ | ✅ | 反馈详情追加截图上传中就显示「没上传成功+重试」，反馈人以为第一下必定失败 |
| [BUG-3811](bugs/BUG-3811-cross-platform-merge-audiobook-backslash-paths.md) | ✅ | ✅ | Windows 备份合并到 Android 后，EPUB 配对有声书不跟字幕、进度归零 |
| [BUG-3810](bugs/BUG-3810-remote-audio-direct-url-treated-as-json.md) | ✅ | ✅ | 英语查词时直接返回音频的自定义 URL 音源（uapis.cn / GPT-SoVITS /tts）没有声音 |
| [BUG-3809](bugs/BUG-3809-srs-cross-profile-field-edit-id-collision.md) | ✅ | ✅ | 空 Profile 导入 APKG 撞 srs_field_edits.id 主键；删 Profile 后 SRS 数据残留 |
| [BUG-3808](bugs/BUG-3808-mdx-placeholder-title-collision.md) | ✅ | ✅ | 无标题 mdx 都被当成同一本「Title (No HTML code allowed)」 |
| [BUG-3807](bugs/BUG-3807-stale-ctrl-wheel-zoom.md) | ✅ | ✅ | Ctrl 抬起落在 WebView2 后字幕列表滚轮变成缩放字号 |
| [BUG-3806](bugs/BUG-3806-settings-textfield-stale-after-profile-switch.md) | ✅ | ✅ | 切换 Profile 后设置输入框仍显示上一个 Profile 的值 |
| [BUG-3805](bugs/BUG-3805-reader-arrow-reversed-binding-overridden.md) | ✅ | ✅ | 方向键改绑成相反翻页方向仍被阅读方向校正覆盖 |
| [BUG-3804](bugs/BUG-3804-remote-collection-subtitle-episode-index.md) | ✅ | ✅ | 互联合集连播第 2 集起拿不到主机选定的外挂字幕 |
| [BUG-3803](bugs/BUG-3803-browser-ext-popup-wheel-bubbles.md) | ✅ | ✅ | 扩展查词弹窗里滚轮冒泡到宿主页（b 站调音量） |
| [BUG-3802](bugs/BUG-3802-feedback-reply-notice-persists.md) | ✅ | ✅ | 反馈回复提示条常驻不消失、遮挡提交按钮 |
| [BUG-3801](bugs/BUG-3801-netflix-browser-blackscreen-relogin.md) | ✅ | ✅ | Windows 浏览器里看 Netflix 黑屏卡顿，「用 Fushi 播放」要重新登录且要点两次 |
| [BUG-3800](bugs/BUG-3800-floating-ball-switch-profile-label.md) | ✅ | ✅ | 悬浮球切换配置按钮文案被换成配置名 |
| [BUG-3799](bugs/BUG-3799-kavita-cache-download-semantics-empty.md) | ✅ | ✅ | Kavita 缓存 / 下载两态是空的：阅读即永久入库、移除下载只翻标记 |
| [BUG-3798](bugs/BUG-3798-audiobook-chapter-transition-receipt-lost.md) | ✅ | ✅ | audiobook-chapter-transition-receipt-lost |
| [BUG-3797](bugs/BUG-3797-srs-deleted-tagged-note-stuck-pending.md) | ✅ | ✅ | 带标签的已删笔记一直挂在「等你决定的笔记」里，确认删除也消不掉 |
| [BUG-3796](bugs/BUG-3796-windows-nav-switch-freeze-a11y-reparent.md) | ✅ | ✅ | windows-nav-switch-freeze-a11y-reparent |
| [BUG-3795](bugs/BUG-3795-web-browser-overflow-menu-gap.md) | ✅ | ✅ | web-browser-overflow-menu-gap |
| [BUG-3794](bugs/BUG-3794-web-video-site-floating-ball-unclickable.md) | ✅ | ✅ | web-video-site-floating-ball-unclickable |
| [BUG-3793](bugs/BUG-3793-web-video-site-backdrop-covers-underlay.md) | ✅ | ✅ | web-video-site-backdrop-covers-underlay |
| [BUG-3792](bugs/BUG-3792-reader-shrinks-under-ui-scale-below-1.md) | ✅ | ✅ | reader-shrinks-under-ui-scale-below-1 |
| [BUG-3791](bugs/BUG-3791-audiobook-prev-cue-restarts-long-cue.md) | ✅ | ✅ | 有声书「上一句」在长句中后段只回到本句开头 |
| [BUG-3790](bugs/BUG-3790-mined-card-viewer-anki-label-on-fushi-review.md) | ✅ | ✅ | mined-card-viewer-anki-label-on-fushi-review |
| [BUG-3789](bugs/BUG-3789-srs-card-frequency-not-aggregated.md) | ✅ | ✅ | srs-card-frequency-not-aggregated |
| [BUG-3788](bugs/BUG-3788-srs-template-preview-slow.md) | ✅ | ✅ | srs-template-preview-slow |
| [BUG-3787](bugs/BUG-3787-srs-two-pane-header-back-lost.md) | ✅ | ✅ | srs-two-pane-header-back-lost |
| [BUG-3786](bugs/BUG-3786-lnreader-uninstall-wipes-plugin-storage.md) | ✅ | ✅ | lnreader-uninstall-wipes-plugin-storage |
| [BUG-3785](bugs/BUG-3785-remove-source-orphans-music-tracks.md) | ✅ | ✅ | remove-source-orphans-music-tracks |
| [BUG-3784](bugs/BUG-3784-profile-default-ensure-race.md) | ✅ | ✅ | profile-default-ensure-race |
| [BUG-3783](bugs/BUG-3783-subtitle-backfill-race-reports-installed.md) | ✅ | ✅ | subtitle-backfill-race-reports-installed |
| [BUG-3782](bugs/BUG-3782-popup-headword-clipped-eink.md) | ✅ | ✅ | 墨水屏 / Apple 设计系统窄弹窗词头右侧被裁 |
| [BUG-3781](bugs/BUG-3781-floating-ball-tap-leaks-to-reader.md) | ✅ | ✅ | 小说阅读器里点应用内悬浮球会唤出顶栏 / 底栏 |
| [BUG-3780](bugs/BUG-3780-tts-emphasis-dot-ruby-reads-dots.md) | ✅ | ✅ | TTS 朗读把傍点 ruby（`・・` / `﹅`）当读音，着重的词整个读丢 |
| [BUG-3779](bugs/BUG-3779-chrome-harness-fushi-local-mdns-stall.md) | ✅ | ✅ | chrome-harness-fushi-local-mdns-stall |
| [BUG-3778](bugs/BUG-3778-vn-reveal-ruby-jitter.md) | ✅ | ✅ | VN 逐字显现推进到注音词时整屏抖动 |
| [BUG-3777](bugs/BUG-3777-audiobook-background-stop-and-lyrics-desync.md) | ✅ | ✅ | 有声书后台久播会停；歌词模式后台播放回前台歌词与声音对不上 |
| [BUG-3776](bugs/BUG-3776-vn-highlight-clips-emphasis-marks.md) | ✅ | ✅ | vn-highlight-clips-emphasis-marks |
| [BUG-3775](bugs/BUG-3775-popup-header-layout-flicker.md) | ✅ | ✅ | 查词弹窗词头区在两种布局之间每帧来回切（一直闪） |
| [BUG-3774](bugs/BUG-3774-epub-import-title-shows-filename.md) | ✅ | ✅ | epub-import-title-shows-filename |
| [BUG-3773](bugs/BUG-3773-subtitle-delay-float-bar-blank-panel.md) | ✅ | ✅ | subtitle-delay-float-bar-blank-panel |
| [BUG-3772](bugs/BUG-3772-srs-stats-full-log-decode.md) | ✅ | ✅ | SRS 统计页每次全量读复习日志逐条 jsonDecode，随日志量线性变慢 |
| [BUG-3771](bugs/BUG-3771-stats-overview-missing-srs-review-time.md) | ✅ | ✅ | 统计中心总览看不到 SRS 复习时长（含导入的 Anki 复习时长） |
| [BUG-3770](bugs/BUG-3770-srs-clock-skew-false-alarm-long-sync.md) | ✅ | ✅ | srs-clock-skew-false-alarm-long-sync |
| [BUG-3769](bugs/BUG-3769-browser-windows-cert-error-interstitial.md) | ✅ | ✅ | Windows 浏览器证书错误停在 WebView2 自带拦截页，app 失败页不出现 |
| [BUG-3768](bugs/BUG-3768-win-hidden-test-window-pulled-onscreen.md) | ✅ | ✅ | Windows 隐藏测试模式（FUSHI_TEST_HIDDEN）的主窗口被 Dart 启动定位挪回屏内 |
| [BUG-3767](bugs/BUG-3767-video-audio-output-lost-never-recovers.md) | ✅ | ✅ | 播放中音频设备失效后视频永久没声音，只能重启 app |
| [BUG-3766](bugs/BUG-3766-scrape-summary-hides-pending-backlog.md) | ✅ | ✅ | scrape-summary-hides-pending-backlog |
| [BUG-3765](bugs/BUG-3765-dictionary-content-network-egress.md) | ✅ | ✅ | dictionary-content-network-egress |
| [BUG-3764](bugs/BUG-3764-tmdb-parent-series-year-leaks.md) | ✅ | ✅ | tmdb-parent-series-year-leaks |
| [BUG-3763](bugs/BUG-3763-android-youtube-system-proxy.md) | ✅ | ✅ | Android 上 YouTube「用 Fushi 播放」报无法获取视频流（Dart 出站没走 Wi-Fi 系统代理） |
| [BUG-3762](bugs/BUG-3762-dictionary-content-runs-js-with-native-bridge.md) | ✅ | ✅ | dictionary-content-runs-js-with-native-bridge |
| [BUG-3761](bugs/BUG-3761-anidb-catalog-only-auto-matches-wrong-kind.md) | ✅ | ✅ | anidb-catalog-only-auto-matches-wrong-kind |
| [BUG-3760](bugs/BUG-3760-srs-backup-holds-db-connection.md) | ✅ | ✅ | SRS 自动备份读快照时占着主数据库连接；备份媒体池整份复制 |
| [BUG-3759](bugs/BUG-3759-browser-android-fullscreen-frozen.md) | ✅ | ✅ | 应用内浏览器 Android 上网页全屏冻结、退不出（YouTube 画质菜单点不开） |
| [BUG-3758](bugs/BUG-3758-recommended-pack-fallback-unverified.md) | ✅ | ✅ | recommended-pack-fallback-unverified |
| [BUG-3757](bugs/BUG-3757-movie-keyword-single-file-scraped-as-tv.md) | ✅ | ✅ | movie-keyword-single-file-scraped-as-tv |
| [BUG-3756](bugs/BUG-3756-host-list-videos-sync-stat-blocks-isolate.md) | ✅ | ✅ | 网络盘上的视频让 Fushi 主 isolate 卡数秒（互联 host 列表与 UI 一起冻结） |
| [BUG-3755](bugs/BUG-3755-srs-review-card-images-too-small.md) | ✅ | ✅ | 复习卡里的图片太小（Anki 导入卡没有任何放大手段） |
| [BUG-3754](bugs/BUG-3754-lapis-reminder-dismiss-pruned-by-profile-switch.md) | ✅ | ✅ | lapis-reminder-dismiss-pruned-by-profile-switch |
| [BUG-3753](bugs/BUG-3753-system-tts-engine-invisible.md) | ✅ | ✅ | system-tts-engine-invisible |
| [BUG-3752](bugs/BUG-3752-browser-new-window-blank.md) | ✅ | ✅ | 应用内浏览器里新窗口（target=_blank / window.open）打不开 |
| [BUG-3751](bugs/BUG-3751-macos-hidden-test-mode-engine-never-starts.md) | ✅ | ✅ | macOS 设了 FUSHI_TEST_HIDDEN 后主窗口从不入屏，Flutter 引擎不启动 |
| [BUG-3750](bugs/BUG-3750-tts-read-along-drops-on-online-voice-hiccup.md) | ✅ | ✅ | TTS 朗读用微软 / 谷歌在线语音经常中断 |
| [BUG-3749](bugs/BUG-3749-manga-webtoon-seam-and-scroll-jank.md) | ✅ | ✅ | manga-webtoon-seam-and-scroll-jank |
| [BUG-3748](bugs/BUG-3748-sync-package-manifest-name-path-escape.md) | ✅ | ✅ | sync-package-manifest-name-path-escape |
| [BUG-3747](bugs/BUG-3747-jimaku-movie-subtitle-search-429.md) | ✅ | ✅ | jimaku-movie-subtitle-search-429 |
| [BUG-3746](bugs/BUG-3746-srs-ankiconnect-whole-library-per-request.md) | ✅ | ✅ | Fushi SRS 的 AnkiConnect 兼容层每个请求都整库处理，大库下加卡 / 查重 / 搜索秒级 |
| [BUG-3745](bugs/BUG-3745-srs-optimizer-prefix-json-quadratic.md) | ✅ | ✅ | srs-optimizer-prefix-json-quadratic |
| [BUG-3744](bugs/BUG-3744-cli-candidates-provider-only-filters.md) | ✅ | ✅ | cli-candidates-provider-only-filters |
| [BUG-3743](bugs/BUG-3743-interconnect-sync-slow.md) | ✅ | ✅ | 互联同步一轮要几分钟（局域网 / 全部客户端） |
| [BUG-3742](bugs/BUG-3742-host-mining-ignores-srs-target.md) | ✅ | ✅ | 互联主机替对端制卡仍写 Anki，不遵守 Fushi 复习挖词目标 |
| [BUG-3741](bugs/BUG-3741-vn-audiobook-highlight-relayout.md) | ✅ | ✅ | VN 模式有声书高亮推进时排版变化 |
| [BUG-3740](bugs/BUG-3740-local-audio-menu-one-subsource.md) | ✅ | ✅ | 「选择音频源」菜单里本地音频库（android.db）只露出一个子来源 |
| [BUG-3739](bugs/BUG-3739-srs-starter-decks-kaishi.md) | ✅ | ✅ | srs-starter-decks-kaishi |
| [BUG-3738](bugs/BUG-3738-vn-middle-click-seek-sentence.md) | ✅ | ✅ | VN 模式中键跳到点击句无反应 |
| [BUG-3737](bugs/BUG-3737-lookup-audio-ignores-tts-fallback.md) | ✅ | ✅ | 查词 ♪ 不走已配置的 TTS 兜底，制卡却走 |
| [BUG-3736](bugs/BUG-3736-lyrics-mode-ball-theme-and-frame-rate.md) | ✅ | ✅ | lyrics-mode-ball-theme-and-frame-rate |
| [BUG-3735](bugs/BUG-3735-macos-coreaudio-no-sound.md) | ✅ | ✅ | macos-coreaudio-no-sound |
| [BUG-3734](bugs/BUG-3734-srs-apkg-export-memory-reimport-batching.md) | ✅ | ✅ | srs-apkg-export-memory-reimport-batching |
| [BUG-3733](bugs/BUG-3733-srs-expanded-clip-error-box-covers-video.md) | ✅ | ✅ | 复习卡片段「放大查看」被错误盒整块盖住，关闭键缺失 |
| [BUG-3732](bugs/BUG-3732-srs-note-editor-preview-not-native-fushi-card.md) | ✅ | ✅ | 笔记编辑页实时预览与复习页不是同一张卡（Fushi 卡片退回整面 WebView，片段 / 图片画法不同） |
| [BUG-3731](bugs/BUG-3731-popup-mining-target-switch-hidden-on-base-layer.md) | ✅ | ✅ | 应用外查词窗基础层不显示「制卡目标」切换按钮 |
| [BUG-3730](bugs/BUG-3730-srs-anki-import-drops-new-card-position.md) | ✅ | ✅ | 从 Anki 迁移 / 导入不带新卡位置，新卡按笔记创建时刻出、丢了 Anki 里排好的顺序 |
| [BUG-3729](bugs/BUG-3729-srs-stats-miss-inherited-history-after-type-change.md) | ✅ | ✅ | 旧 Lapis 迁到 Fushi 卡片（或换笔记类型）后，牌组统计里复习记录全空 |
| [BUG-3728](bugs/BUG-3728-srs-rwkv-purged-card-scores-not-evicted.md) | ✅ | ✅ | 永久清除的卡仍留在 RWKV 常驻分数表里 |
| [BUG-3727](bugs/BUG-3727-srs-rwkv-score-requery-counts-cache-hits.md) | ✅ | ✅ | RWKV 分数表「每 50 次」刷新数的是部分命中的查询，不是作答 |
| [BUG-3726](bugs/BUG-3726-srs-purge-media-delete-race.md) | ✅ | ✅ | 墓碑清除回收媒体时，扫描与删除之间新加的引用照样被删 |
| [BUG-3725](bugs/BUG-3725-srs-sync-snapshot-freezes-ui.md) | ✅ | ✅ | 复习模块开着时大库同步快照与媒体引用在主线程整库处理，全 app 卡死 |
| [BUG-3724](bugs/BUG-3724-anki-settings-stale-in-popup-process.md) | ✅ | ✅ | 应用外查词制卡用旧牌组/配置，且无法在应用外切换 |
| [BUG-3723](bugs/BUG-3723-anki-non-lapis-note-type-empty-mappings.md) | ✅ | ✅ | 选非 Lapis 笔记类型后字段映射为空，制卡全部被拒为空卡 |
| [BUG-3722](bugs/BUG-3722-srs-anki-migration-no-switch-to-srs.md) | ✅ | ✅ | 从 Anki 迁移后制卡仍走 Anki，无切换到 Fushi SRS 选项 |
| [BUG-3721](bugs/BUG-3721-srs-editor-no-preview-visual-ai.md) | ✅ | ✅ | 编辑卡片缺预览与可视化编辑，字段名无翻译说明，编辑与模板无 AI |
| [BUG-3720](bugs/BUG-3720-srs-deck-delete-never-purged.md) | ✅ | ✅ | 删除牌组（含连卡片删除）只写墓碑，永不物理清除 |
| [BUG-3719](bugs/BUG-3719-srs-undo-slow-and-downgrades-fsrs7.md) | ✅ | ✅ | Ctrl+Z 撤回极慢且撤回后降级成 FSRS-7 |
| [BUG-3718](bugs/BUG-3718-srs-rwkv-full-rescore-per-answer.md) | ✅ | ✅ | RWKV 每评一张卡全量重算分数 |
| [BUG-3717](bugs/BUG-3717-srs-browse-loads-all-fields.md) | ✅ | ✅ | SRS 浏览把整个集合所有卡全部字段加载进内存 |
| [BUG-3716](bugs/BUG-3716-srs-host-remote-mining-ignores-srs-target.md) | ✅ | 🚧 | 互联主机替其它设备制卡时无视「制卡目标 = Fushi 复习」 |
| [BUG-3715](bugs/BUG-3715-srs-colpkg-import-out-of-memory.md) | ✅ | ✅ | Android 导入 .colpkg 报 Out of Memory |
| [BUG-3714](bugs/BUG-3714-srs-interconnect-sync-not-shared.md) | ✅ | ✅ | Fushi SRS 通过互联同步不互通 |
| [BUG-3713](bugs/BUG-3713-srs-card-fonts-need-toggle.md) | ✅ | ✅ | SRS 卡片字体需关掉再打开字体设置才生效 |
| [BUG-3712](bugs/BUG-3712-srs-open-note-editor-no-lock-slow.md) | ✅ | ✅ | 跳转卡片无防重入锁且加载慢、编辑页无法删卡 |
| [BUG-3711](bugs/BUG-3711-srs-popup-duplicate-open-card-buttons.md) | ✅ | ✅ | 查词弹窗「新卡」与「跳转」去同一页面 |
| [BUG-3710](bugs/BUG-3710-srs-jump-to-card-autoplays-video.md) | ✅ | ✅ | 从查词弹窗跳转到卡片视频自动播放 |
| [BUG-3709](bugs/BUG-3709-srs-replay-buttons-same-row-as-grades.md) | ✅ | ✅ | 复习页音频按钮与评分按钮同一行 |
| [BUG-3708](bugs/BUG-3708-srs-card-links-not-clickable.md) | ✅ | ✅ | 卡片内超链接无法点击 |
| [BUG-3707](bugs/BUG-3707-srs-review-extra-audio-buttons.md) | ✅ | ✅ | 只有一句例句却出 5 个音频按钮、未开自动播放全播 |
| [BUG-3706](bugs/BUG-3706-srs-clip-and-sentence-double-audio.md) | ✅ | ✅ | 卡上视频不能放大、与例句按钮重复出声，重播导致重音 |
| [BUG-3705](bugs/BUG-3705-srs-sentence-target-word-not-highlighted.md) | ✅ | ✅ | 例句中目标词不高亮 |
| [BUG-3704](bugs/BUG-3704-srs-review-space-dead-after-grading.md) | ✅ | ✅ | 评分后下一张卡「显示答案」空格失灵 |
| [BUG-3703](bugs/BUG-3703-srs-review-gif-not-synced-with-sentence.md) | ✅ | ✅ | 复习卡动图不与例句音频联动 |
| [BUG-3702](bugs/BUG-3702-local-audio-dangling-after-profile-import.md) | ✅ | ✅ | 导入别的设备的配置方案后，本地发音库成了悬空引用，互联同步也修不好 |
| [BUG-3701](bugs/BUG-3701-manga-series-volume-folders-flattened.md) | ✅ | ✅ | manga-series-volume-folders-flattened |
| [BUG-3700](bugs/BUG-3700-moved-seeds-hidden-from-download-list.md) | ✅ | ✅ | 整理后挪到来源根的做种种子从下载页消失，总速度上传恒为 0、「做种中」恒空 |
| [BUG-3699](bugs/BUG-3699-nested-popup-occluder-see-through.md) | ✅ | ✅ | nested-popup-occluder-see-through |
| [BUG-3698](bugs/BUG-3698-interconnect-download-unmanageable-without-browse.md) | ✅ | ✅ | interconnect-download-unmanageable-without-browse |
| [BUG-3697](bugs/BUG-3697-ios-source-folder-bookmark.md) | ✅ | ✅ | ios-source-folder-bookmark |
| [BUG-3696](bugs/BUG-3696-mokuro-legacy-html-import-dropped-ocr.md) | ✅ | ✅ | mokuro-legacy-html-import-dropped-ocr |
| [BUG-3695](bugs/BUG-3695-video-subtitle-kana-kanji-baseline.md) | ✅ | ✅ | video-subtitle-kana-kanji-baseline |
| [BUG-3694](bugs/BUG-3694-remote-collection-continue-duplicate-cards.md) | ✅ | ✅ | 首页「继续」远端合集每集一张同名卡 |
| [BUG-3693](bugs/BUG-3693-model-download-concurrent-writers-416.md) | ✅ | ✅ | 识别模型 / MOSS 下载挂在弹层上：关掉再开会起第二条写者，`.part` 写坏后永远 HTTP 416 |
| [BUG-3692](bugs/BUG-3692-aniyomi-extensions-lib-17-refused.md) | ✅ | ✅ | 视频源扩展（Aniyomi extensions-lib 17）装不上：Unsupported extension-lib version |
| [BUG-3691](bugs/BUG-3691-video-lookup-highlight-multi-layer-ass.md) | ✅ | ✅ | 视频字幕查词高亮在多层 ASS 同文本事件上重复画、压住下层字形 |
| [BUG-3690](bugs/BUG-3690-onedrive-large-upload-restarts-every-sync.md) | ✅ | ✅ | onedrive-large-upload-restarts-every-sync |
| [BUG-3689](bugs/BUG-3689-paginated-audio-lane-drops-wrapped-lines.md) | ✅ | ✅ | 翻页模式当前句高亮只亮第一行，折行部分全丢 |
| [BUG-3688](bugs/BUG-3688-book-series-trailing-label-dropped.md) | ✅ | ✅ | 结尾 `<系列名>` 被当出版标签丢掉，日文轻小说整套散在书架上 |
| [BUG-3687](bugs/BUG-3687-system-ball-yields-to-in-app-ball-without-buttons.md) | ✅ | ✅ | 本场景按钮全取消时应用外球仍给（不画的）应用内球让位，Fushi 里一颗球都没有 |
| [BUG-3686](bugs/BUG-3686-browser-address-bar-local-hosts-searched.md) | ✅ | ✅ | 应用内浏览器地址栏把本机 / 局域网网址当成搜索，站点也不能手动添加编辑 |
| [BUG-3685](bugs/BUG-3685-video-lookup-overlay-over-later-routes.md) | ✅ | ✅ | 视频页查词浮层压在之后推入的页面之上，点击被 barrier 吃掉并续播 |
| [BUG-3684](bugs/BUG-3684-interconnect-repair-leaves-sibling-addresses-revoked-token.md) | ✅ | ✅ | interconnect-repair-leaves-sibling-addresses-revoked-token |
| [BUG-3683](bugs/BUG-3683-video-home-filtered-by-hidden-tag.md) | ✅ | ✅ | video-home-filtered-by-hidden-tag |
| [BUG-3682](bugs/BUG-3682-manga-double-tap-zoom-window-measured-on-up.md) | ✅ | ✅ | 漫画双击缩放很难触发，总是切出悬浮栏（只有快速三击偶尔成功） |
| [BUG-3681](bugs/BUG-3681-bilibili-mining-412-anonymous-api.md) | ✅ | ✅ | bilibili-mining-412-anonymous-api |
| [BUG-3680](bugs/BUG-3680-recommended-fonts-unreachable-in-china.md) | ✅ | ✅ | 中国大陆网络下推荐字体下载失败，且失败时不说原因 |
| [BUG-3679](bugs/BUG-3679-source-root-unreadable-scans-silently-empty.md) | ✅ | ✅ | 常驻来源的扫描根读不到时静默记成「0 个媒体、无错误」 |
| [BUG-3678](bugs/BUG-3678-android-system-ball-ignores-show-labels.md) | ✅ | ✅ | Android 应用外悬浮球不认「显示按钮文字」，「打开 Fushi」关不掉 |
| [BUG-3677](bugs/BUG-3677-emby-public-endpoints-all-404.md) | ✅ | ✅ | 部分 Emby 服务器公开端点全 404，添加服务器失败 |
| [BUG-3676](bugs/BUG-3676-video-generated-subtitle-not-applied-after-leaving-page.md) | ✅ | ✅ | video-generated-subtitle-not-applied-after-leaving-page |
| [BUG-3675](bugs/BUG-3675-interconnect-session-pinned-on-dead-address.md) | ✅ | ✅ | interconnect-session-pinned-on-dead-address |
| [BUG-3674](bugs/BUG-3674-button-group-squeeze-wraps-neighbour.md) | ✅ | ✅ | button-group-squeeze-wraps-neighbour |
| [BUG-3673](bugs/BUG-3673-manga-chrome-clipped-into-ios-popup.md) | ✅ | ✅ | 漫画 chrome 开着时查词，chrome 被「画进」查词弹窗（iOS）且弹窗开着仍能点到 chrome |
| [BUG-3672](bugs/BUG-3672-batch-mining-auto-flush.md) | ✅ | ✅ | batch-mining-auto-flush |
| [BUG-3671](bugs/BUG-3671-asr-unpunctuated-card-sentence-whole-paragraph.md) | ✅ | ✅ | asr-unpunctuated-card-sentence-whole-paragraph |
| [BUG-3670](bugs/BUG-3670-srt-book-cannot-attach-epub.md) | ✅ | ✅ | 下载并自动转录的有声书无法再配上对应的 EPUB |
| [BUG-3669](bugs/BUG-3669-system-tts-japanese-only-silent.md) | ✅ | ✅ | 系统语音写死日语，失败时静默无音频 |
| [BUG-3668](bugs/BUG-3668-interconnect-auto-sync-default-off.md) | ✅ | ✅ | interconnect-auto-sync-default-off |
| [BUG-3667](bugs/BUG-3667-extension-grammar-tooltip-no-background.md) | ✅ | ✅ | extension-grammar-tooltip-no-background |
| [BUG-3666](bugs/BUG-3666-extension-popup-columns-use-page-width.md) | ✅ | ✅ | extension-popup-columns-use-page-width |
| [BUG-3665](bugs/BUG-3665-lookup-anchor-spans-split-word-fragments.md) | ✅ | ✅ | lookup-anchor-spans-split-word-fragments |
| [BUG-3664](bugs/BUG-3664-hyphen-compound-tap-looks-up-front-half.md) | ✅ | ✅ | hyphen-compound-tap-looks-up-front-half |
| [BUG-3663](bugs/BUG-3663-popup-local-audio-channel-missing.md) | ✅ | ✅ | popup-local-audio-channel-missing |
| [BUG-3662](bugs/BUG-3662-popup-dictionary-metadata-stale.md) | ✅ | ✅ | popup-dictionary-metadata-stale |
| [BUG-3661](bugs/BUG-3661-leaderboard-deploy-red-on-zone-routes-permission.md) | ✅ | ✅ | leaderboard-deploy-red-on-zone-routes-permission |
| [BUG-3660](bugs/BUG-3660-popup-window-double-empty-state.md) | ✅ | ✅ | popup-window-double-empty-state |
| [BUG-3659](bugs/BUG-3659-srs-rwkv-rebuild-loop-while-reviewing.md) | ✅ | ✅ | srs-rwkv-rebuild-loop-while-reviewing |
| [BUG-3658](bugs/BUG-3658-srs-subdecks-not-inheriting-parent-settings.md) | ✅ | ✅ | srs-subdecks-not-inheriting-parent-settings |
| [BUG-3657](bugs/BUG-3657-dashboard-volume-badge-uses-collection-position.md) | ✅ | ✅ | dashboard-volume-badge-uses-collection-position |
| [BUG-3656](bugs/BUG-3656-android-notification-small-icon-headset.md) | ✅ | ✅ | android-notification-small-icon-headset |
| [BUG-3655](bugs/BUG-3655-srs-reimport-deleted-notes-not-restored.md) | ✅ | ✅ | srs-reimport-deleted-notes-not-restored |
| [BUG-3654](bugs/BUG-3654-video-dissolved-series-cannot-regroup.md) | ✅ | ✅ | 整批解散合集后系列永久散成单集，重扫无法恢复 |
| [BUG-3653](bugs/BUG-3653-srs-anki-migration-silent-options.md) | ✅ | ✅ | srs-anki-migration-silent-options |
| [BUG-3652](bugs/BUG-3652-anki-mine-all-fields-empty-reported-twice-clipped.md) | ✅ | ✅ | anki-mine-all-fields-empty-reported-twice-clipped |
| [BUG-3651](bugs/BUG-3651-paged-restore-page-first-after-stop-previous-page.md) | ✅ | ✅ | 页首字紧跟上一页末行的「。」时，存→取退回前一页（学习单位逆映射停在分隔符上） |
| [BUG-3650](bugs/BUG-3650-paged-restore-page-first-caret-previous-page.md) | ✅ | ✅ | 翻页模式页首字在禁则换行处时重开退一页（分页 scrollToCharOffset 用塌缩光标锚） |
| [BUG-3649](bugs/BUG-3649-manga-detected-epub-no-force-book-import.md) | ✅ | ✅ | manga-detected-epub-no-force-book-import |
| [BUG-3648](bugs/BUG-3648-subscription-ops-split-ui-ctl.md) | ✅ | ✅ | 视频订阅操作在订阅页与 host 各写一份、语义分叉；经 host 重新启用已完成 oneShot 撞 CHECK；CLI 没有订阅命令 |
| [BUG-3647](bugs/BUG-3647-srs-deck-delete-no-delete-cards-option.md) | ✅ | ✅ | srs-deck-delete-no-delete-cards-option |
| [BUG-3646](bugs/BUG-3646-epub-manga-duplicate-pages-kcc-panel-view.md) | ✅ | ✅ | 纯图 EPUB 转漫画重页（KCC Panel View 每页出 5 份） |
| [BUG-3645](bugs/BUG-3645-pause-ocr-resume-delay.md) | ✅ | ✅ | 开了暂停 OCR 后，暂停 → 继续播放有明显延迟 |
| [BUG-3644](bugs/BUG-3644-study-tombstone-profile-mismatch-diverges.md) | ✅ | ✅ | study-tombstone-profile-mismatch-diverges |
| [BUG-3643](bugs/BUG-3643-manga-cbz-avif-pages.md) | ✅ | ✅ | CBZ 漫画内含 AVIF 页图时导入失败（Manga archive has no images） |
| [BUG-3642](bugs/BUG-3642-epub-zip-extra-field-padding-range-error.md) | ✅ | ✅ | EPUB 导入报 RangeError (length) 0..36: 37（zip extra field 尾部填充越界读） |
| [BUG-3641](bugs/BUG-3641-unread-epub-content-sync.md) | ✅ | ✅ | 未读 EPUB 因无阅读进度被同步跳过，云端只有元数据 |
| [BUG-3640](bugs/BUG-3640-scrape-ledger-plaintext-credentials.md) | ✅ | ✅ | 补刮账本把含凭据的配置指纹明文落盘 |
| [BUG-3639](bugs/BUG-3639-interconnect-online-manga-undownloaded-hidden.md) | ✅ | ✅ | interconnect-online-manga-undownloaded-hidden |
| [BUG-3638](bugs/BUG-3638-collection-hero-cover-dangling-path.md) | ✅ | ✅ | 系列封面路径悬空时详情页 hero 不回落到刮削封面 |
| [BUG-3637](bugs/BUG-3637-pdf-manga-text-layer-drift.md) | ✅ | ✅ | pdf-manga-text-layer-drift |
| [BUG-3636](bugs/BUG-3636-android-ort-sme2-sigill.md) | ✅ | ✅ | Android 本地推理在骁龙 8 Elite Gen 5 上 SIGILL 闪退（ORT 1.23 误用 KleidiAI SME2 内核） |
| [BUG-3635](bugs/BUG-3635-gal-text-process-quotes-drops-narration.md) | ✅ | ✅ | gal-text-process-quotes-drops-narration |
| [BUG-3634](bugs/BUG-3634-manga-zoomed-tap-zone-turns-page.md) | ✅ | ✅ | manga-zoomed-tap-zone-turns-page |
| [BUG-3633](bugs/BUG-3633-manga-spread-last-page-not-completed.md) | ✅ | ✅ | 漫画双页展开读到最后一页不标读完，卷一直留在首页继续阅读 |
| [BUG-3632](bugs/BUG-3632-waveform-probe-tail-overrun-shifts-waveform.md) | ✅ | ✅ | waveform-probe-tail-overrun-shifts-waveform |
| [BUG-3631](bugs/BUG-3631-apple-segmented-overflow.md) | ✅ | ✅ | iPhone 上 Apple 分段条放不下时右侧被裁、横拖滚不动 |
| [BUG-3630](bugs/BUG-3630-mining-sentence-truncated.md) | ✅ | ✅ | 视觉小说模式制卡句子被切屏截断成半句 |
| [BUG-3624](bugs/BUG-3624-manga-swipe-follow-bound-to-page-animation.md) | ✅ | ✅ | manga-swipe-follow-bound-to-page-animation |
| [BUG-3623](bugs/BUG-3623-manga-turn-queue-silent-stall.md) | 🚧 | 🚧 | manga-turn-queue-silent-stall |
| [BUG-3622](bugs/BUG-3622-airing-calendar-romaji-and-empty-related.md) | ✅ | ✅ | 放送日历标题全是罗马字 + 关掉「显示本季全部」后为空 |
| [BUG-3621](bugs/BUG-3621-shortcut-row-hides-other-device-bindings.md) | ✅ | ✅ | 快捷键列表当前设备无绑定时只显示点按分配，隐藏其它设备上的绑定 |
| [BUG-3619](bugs/BUG-3619-gamepad-press-recorded-as-keyboard.md) | ✅ | ✅ | Android 手柄按键在键盘分段录成键盘绑定，绕过手柄冲突检测 |
| [BUG-3618](bugs/BUG-3618-online-video-hls-backward-seek-lands-late.md) | ✅ | ✅ | 在线源视频往回跳（上一句 / 固定秒数后退）有时跳不动 |
| [BUG-3617](bugs/BUG-3617-srs-browse-orphan-deck-cards.md) | ✅ | ✅ | 复习卡片浏览：牌组已不存在的卡不归默认牌组，deck:Default 筛不到 |
| [BUG-3616](bugs/BUG-3616-game-stream-study-duration.md) | ✅ | ✅ | 串流游玩时游戏留在主机后台，游玩时长整场记 0 |
| [BUG-3615](bugs/BUG-3615-interconnect-remote-host-downloaded-subtitle.md) | ✅ | ✅ | iPad 经互联流播用不了电脑上已下载的字幕 |
| [BUG-3614](bugs/BUG-3614-interconnect-remote-danmaku.md) | ✅ | ✅ | iPad 经互联流播没有弹幕，下载到本机才有 |
| [BUG-3613](bugs/BUG-3613-interconnect-remote-season-and-detail.md) | ✅ | ✅ | iPad 经互联：刮削后剧集不分季、独立作品点开直接播放无资料页 |
| [BUG-3612](bugs/BUG-3612-remote-lookup-card-missing-host-dict-styles.md) | ✅ | ✅ | 瘦客户端经远端查词制卡缺少 host 词典自带样式（看电脑媒体库视频） |
| [BUG-3611](bugs/BUG-3611-interconnect-continue-watching-collection.md) | ✅ | ✅ | 互联子端「继续观看」远端视频不按合集归并、看完的集仍在 |
| [BUG-3610](bugs/BUG-3610-video-library-progress-refresh.md) | ✅ | ✅ | 视频媒体库页从详情页退回后观看进度不刷新 |
| [BUG-3609](bugs/BUG-3609-ass-bilingual-overlap-width.md) | 🚧 | 🚧 | 简日内封双语 ASS 重叠、纯日字幕字宽不对（缺原片未定根因） |
| [BUG-3608](bugs/BUG-3608-ass-plain-mode-pos-order.md) | ✅ | ✅ | 纯字幕模式下 \pos 排成上下的同时间戳 ASS 两行被上下颠倒 |
| [BUG-3606](bugs/BUG-3606-vertical-quote-orientation-mixed.md) | ✅ | ✅ | 竖排引号方向不一致（有的竖有的横） |
| [BUG-3605](bugs/BUG-3605-ocr-progress-double-run.md) | ✅ | ✅ | 漫画远程 OCR 右上角进度走两遍（上传段与识别段共用一条进度） |
| [BUG-3604](bugs/BUG-3604-manga-lookup-popup-offscreen.md) | ✅ | ✅ | 漫画查词弹窗在整句并集放不下时被压成 0 高挤出屏幕 |
| [BUG-3603](bugs/BUG-3603-floating-ball-screen-ocr-launch-dropped.md) | ✅ | ✅ | Android 应用外悬浮球截屏查词点了没反应（宿主 Activity 被 ROM 静默拦下） |
| [BUG-3602](bugs/BUG-3602-floating-ball-in-app-hidden-after-screen-ocr.md) | ✅ | ✅ | Android 应用内悬浮球不显示（截屏 OCR 回调丢失后一直藏着） |
| [BUG-3601](bugs/BUG-3601-app-icon-switch-crash.md) | ✅ | ✅ | Android 换应用图标（自定义图标）闪退 |
| [BUG-3581](bugs/BUG-3581-srs-sync-now-failure-says-unconfigured.md) | ✅ | ✅ | 复习「立即同步」失败时提示「还没有配置同步服务」 |
| [BUG-3580](bugs/BUG-3580-srs-new-card-reposition.md) | ✅ | ✅ | 制卡目标为「Fushi 复习」时「新卡按词频重排」（手动 + 制卡后自动）不可用 |
| [BUG-3579](bugs/BUG-3579-srs-deck-open-slow.md) | ✅ | ✅ | SRS 打开大牌组很慢（eggrolls 首张卡要等十几秒），首张卡出来前退出复习页时 State 卡成僵尸 |
| [BUG-3578](bugs/BUG-3578-ios-stroke-sweep-last-line-sliver.md) | ✅ | ✅ | iOS 竖排笔触高亮落笔动画：跨三栏的句子最后一栏只剩右侧一窄条 |
| [BUG-3577](bugs/BUG-3577-embedded-torrent-ui-isolate-hang.md) | ✅ | ✅ | embedded-torrent-ui-isolate-hang |
| [BUG-3576](bugs/BUG-3576-interconnect-srs-writer-dir-hash-propfind-404.md) | ✅ | ✅ | 互联客户端复习同步第二轮起 PROPFIND 404（写入者目录名带 `#`） |
| [BUG-3575](bugs/BUG-3575-gal-long-line-voice-truncated.md) | ✅ | ✅ | gal-long-line-voice-truncated |
| [BUG-3574](bugs/BUG-3574-manga-source-scan-skips-cbz-zip.md) | ✅ | ✅ | 漫画来源扫描跳过 .cbz / .zip 卷（显示 0 卷），漫画来源里的 .epub / .pdf 卷也被丢掉 |
| [BUG-3573](bugs/BUG-3573-mixed-dict-kanji-section-missing.md) | ✅ | ✅ | mixed-dict-kanji-section-missing |
| [BUG-3572](bugs/BUG-3572-extension-asb-anki-dialog-no-lookup.md) | ✅ | ✅ | 浏览器扩展：asbplayer Mining History「Export to Anki」对话框的字段里查不了词 |
| [BUG-3571](bugs/BUG-3571-extension-netflix-no-subtitle-tracks.md) | ✅ | ✅ | 浏览器扩展：网飞播放页「字幕轨」显示「这个视频还没有字幕轨」，同页 asbplayer 能拿到轨 |
| [BUG-3570](bugs/BUG-3570-web-browser-embedded-under-nav.md) | ✅ | ✅ | 浏览器嵌在模块页里：主导航底栏与「阅读本章」FAB 叠在网页上互相遮挡，顶部还有「浏览器」标题 |
| [BUG-3569](bugs/BUG-3569-lookup-shell-title-md3-compact.md) | ✅ | ✅ | 查词页（MD3 手机）顶部仍有一整行「查词」大标题 |
| [BUG-3568](bugs/BUG-3568-root-page-back-button-on-popup.md) | ✅ | ✅ | 根页打开弹出菜单 / 对话框后重建会凭空长出返回键（浏览器页点「⋯」左上角出现返回） |
| [BUG-3567](bugs/BUG-3567-update-install-dir-needs-elevation.md) | ✅ | ✅ | update-install-dir-needs-elevation |
| [BUG-3566](bugs/BUG-3566-srs-host-not-in-srs-sync.md) | ✅ | ✅ | 互联 host 自己不参与复习（SRS）同步：立即同步提示没配置、对端看不到它的卡 |
| [BUG-3565](bugs/BUG-3565-srs-multi-channel-shared-state.md) | ✅ | ✅ | 云盘 + 互联同时开着时复习同步状态全局一份：批次只到先跑的目录、另一个目录每轮换化身 |
| [BUG-3564](bugs/BUG-3564-srs-template-preview-field-name-unescaped.md) | ✅ | ✅ | 复习模板预览：没有样例时的占位值 `(字段名)` 未转义，字段名里的 HTML 会在卡面 WebView 里生效 |
| [BUG-3563](bugs/BUG-3563-srs-delete-field-visual-rewrite-not-atomic.md) | ✅ | ✅ | 复习笔记类型：删字段时可视化模板的改写与字段删除分两次写入，删不掉时模板已被改 |
| [BUG-3562](bugs/BUG-3562-srs-review-top-band-and-phone-dict-tabs.md) | ✅ | ✅ | srs-review-top-band-and-phone-dict-tabs |
| [BUG-3561](bugs/BUG-3561-video-pause-ocr-capture-null-never-retried.md) | ✅ | ✅ | video-pause-ocr-capture-null-never-retried |
| [BUG-3560](bugs/BUG-3560-video-pause-ocr-all-skips-when-text-subtitle-on-screen.md) | ✅ | ✅ | video-pause-ocr-all-skips-when-text-subtitle-on-screen |
| [BUG-3559](bugs/BUG-3559-srs-lapis-backfill-count-full-scan.md) | ✅ | ✅ | 复习：旧 Lapis 补迁角标每次全量物化 Fushi 卡片笔记且逐条重建内置笔记类型，1 万条笔记打开笔记类型页要 60 秒以上 |
| [BUG-3558](bugs/BUG-3558-node-test-missing-runtime-inconsistent.md) | ✅ | ✅ | 测试：真跑 node / Chrome 的测试缺运行时时行为不一致，srs_card_design_skin_test 在 CI 上缺依赖静默跳过 |
| [BUG-3557](bugs/BUG-3557-srs-card-autoplay-gate-bypass.md) | ✅ | ✅ | 复习：牌组关了自动播放，卡面脚本插入后再设 autoplay / 不进页面的 Audio / shadow DOM / iframe 的 play 仍会出声（BUG-3546 修得不完整） |
| [BUG-3556](bugs/BUG-3556-srs-anki-media-sync-io-on-ui-isolate.md) | ✅ | ✅ | 复习：从本机 Anki 迁移时媒体目录枚举与媒体文件在 UI isolate 上同步读，卡帧 |
| [BUG-3555](bugs/BUG-3555-srs-anki-snapshot-size-mtime-fingerprint.md) | ✅ | ✅ | 复习：本机 Anki 集合快照的一致性只看大小 + 修改时刻，拷贝期间原位覆盖可能检测不出 |
| [BUG-3554](bugs/BUG-3554-srs-reimport-reverts-user-card-moves.md) | ✅ | ✅ | 复习：重新导入 / 迁移 Anki 把用户在 Fushi 里挪过牌组 / 暂停过的卡改回 Anki 的状态 |
| [BUG-3553](bugs/BUG-3553-srs-import-report-counts-unlanded-notes.md) | ✅ | ✅ | 复习：导入报告把落库时已存在的笔记也算作新增 |
| [BUG-3552](bugs/BUG-3552-srs-import-deck-preset-not-atomic.md) | ✅ | ✅ | 复习：导入 Anki 包时牌组与牌组设置分两轮写，中途失败或被杀后设置永远不写 |
| [BUG-3551](bugs/BUG-3551-srs-delete-deck-late-cards-left-in-deleted-deck.md) | ✅ | ✅ | 复习：删牌组期间放进来的卡 / 新建的子牌组留在已删除的牌组下 |
| [BUG-3550](bugs/BUG-3550-srs-legacy-lapis-migration-drops-fields.md) | ✅ | ✅ | 旧 Lapis 迁到 Fushi 卡片时部分字段内容没跟过去，导入 / 改名的 Lapis 无法一键迁移 |
| [BUG-3549](bugs/BUG-3549-srs-apkg-import-slow-blocking.md) | ✅ | ✅ | 复习：Anki 包导入慢且阻塞在模态对话框里，不能后台导入 |
| [BUG-3548](bugs/BUG-3548-srs-deck-create-slow-list-stale.md) | ✅ | ✅ | 复习：新建牌组慢、列表不立即出现新牌组 |
| [BUG-3547](bugs/BUG-3547-srs-review-deck-settings-not-live.md) | ✅ | ✅ | 复习中改牌组设置返回后不立即生效（间隔预览/计数/下一张仍按旧设置） |
| [BUG-3546](bugs/BUG-3546-srs-autoplay-off-inline-media-still-plays.md) | ✅ | ✅ | SRS 牌组关了自动播放音频，卡面内嵌片段/音频仍自己播放，且时播时不播 |
| [BUG-3545](bugs/BUG-3545-srs-local-seq-allocated-before-landing.md) | ✅ | ✅ | 复习：本机修改记录的序号在落库前分配，并发写入时发件箱乱序、因果上下文声称看见了不存在的记录 |
| [BUG-3544](bugs/BUG-3544-srs-bulk-ops-per-item-roundtrips.md) | ✅ | ✅ | 复习：作用于多张卡 / 多条笔记的批量操作逐条往返，规模一大就慢（批量改卡、重置、换类型、导出、同步、恢复…） |
| [BUG-3543](bugs/BUG-3543-srs-deck-delete-slow.md) | ✅ | ✅ | 复习：删除牌组奇慢无比（几千张卡几十秒），删除期间无任何反馈 |
| [BUG-3542](bugs/BUG-3542-data-root-move-job-observed-save-path-stale.md) | ✅ | ✅ | 数据根迁移后下载任务 observed_save_path 仍指向旧默认下载根 |
| [BUG-3541](bugs/BUG-3541-data-root-move-embedded-fast-resume-stale-save-path.md) | ✅ | ✅ | 数据根迁移后内置引擎 fast-resume 里的 save_path 仍指向旧目录，种子指向已搬空的位置 |
| [BUG-3540](bugs/BUG-3540-download-job-records-stale-after-move.md) | ✅ | ✅ | 移动/改名/整理后下载任务行的保存位置与相对路径不跟着更新 |
| [BUG-3539](bugs/BUG-3539-download-remote-qb-backend-path-as-local.md) | ✅ | ✅ | 外接远端 qBittorrent：改名/移动、任务删除与打开位置把后端坐标的保存路径当本机路径用 |
| [BUG-3538](bugs/BUG-3538-download-relocate-subtitle-remapped-not-moved.md) | ✅ | ✅ | 移动下载后库里外挂字幕路径被改到没有字幕文件的新位置 |
| [BUG-3537](bugs/BUG-3537-outbound-progress-landing-overwrites-host-put.md) | ✅ | ✅ | 出站同步落地无条件写本地进度，盖掉刚到的互联对端 PUT（进度倒退） |
| [BUG-3536](bugs/BUG-3536-subtitle-null-text-color-follows-theme.md) | ✅ | ✅ | 关掉「尊重字幕自带样式」后字幕文字色随 App 主题忽白忽黑 |
| [BUG-3535](bugs/BUG-3535-opds-cover-401-missing-headers.md) | ✅ | ✅ | OPDS：私有目录（Komga）封面无凭据请求回 401，发现页封面全是占位 |
| [BUG-3534](bugs/BUG-3534-signin-bad-code-error-off-screen.md) | ✅ | ✅ | signin-bad-code-error-off-screen |
| [BUG-3533](bugs/BUG-3533-reader-lazy-illustrations-premature-chapter-advance.md) | ✅ | ✅ | reader-lazy-illustrations-premature-chapter-advance |
| [BUG-3532](bugs/BUG-3532-srt-vtt-multiline-merged-one-row.md) | ✅ | ✅ | 双语 SRT / VTT 多行字幕在屏上并成一排 |
| [BUG-3531](bugs/BUG-3531-lyrics-mode-drops-dashes.md) | ✅ | ✅ | lyrics-mode-drops-dashes |
| [BUG-3530](bugs/BUG-3530-matcher-short-cue-far-jump.md) | ✅ | ✅ | matcher-short-cue-far-jump |
| [BUG-3529](bugs/BUG-3529-host-progress-put-waits-whole-sync-lock.md) | ✅ | ✅ | 互联 host 的书进度 PUT 排在本机整轮自动同步后面，对端超时却已落库 → 下一轮误报进度冲突 |
| [BUG-3528](bugs/BUG-3528-interconnect-lost-ack-phantom-conflict.md) | ✅ | ✅ | 互联进度推送「写入落地、确认丢失」被误判成冲突（远端是本机自己的旧写入） |
| [BUG-3527](bugs/BUG-3527-pdf-reader-chrome-cannot-hide.md) | ✅ | ✅ | pdf-reader-chrome-cannot-hide |
| [BUG-3526](bugs/BUG-3526-opds-catalog-url-root-or-html.md) | ✅ | ✅ | OPDS：填服务器根地址/网页地址/带结尾斜杠时报「不是可读的 OPDS 目录」或 404，Komga 只认 /opds/v2/catalog |
| [BUG-3525](bugs/BUG-3525-popup-trackpad-scroll-no-inertia.md) | ✅ | ✅ | Windows 触控板滚动查词弹窗松手即停（无惯性） |
| [BUG-3524](bugs/BUG-3524-updater-same-build-picks-stable-for-debug.md) | ✅ | ✅ | updater-same-build-picks-stable-for-debug |
| [BUG-3523](bugs/BUG-3523-email-code-digits-run-together.md) | ✅ | ✅ | email-code-digits-run-together |
| [BUG-3522](bugs/BUG-3522-mihon-sidecar-java6-interface-static-verifyerror.md) | ✅ | ✅ | 桌面 sidecar 加载 keiyoushi Komga 扩展 VerifyError（dex2jar 产出 Java 6 类不能 invokestatic 接口方法），整个扩展装不上 |
| [BUG-3521](bugs/BUG-3521-opds-komga-api-key.md) | ✅ | ✅ | OPDS：Komga 只认 X-API-Key 头，配置只有用户名/密码；Basic 用户名须为登录邮箱 |
| [BUG-3520](bugs/BUG-3520-mihon-sidecar-prefs-root-tachidesk.md) | ✅ | ✅ | 桌面 sidecar 来源偏好写到 %LOCALAPPDATA%\Tachidesk\settings，不在 Fushi 数据根；已有值永远盖不过 Drift 快照 |
| [BUG-3519](bugs/BUG-3519-epub-image-index-cache-windows-replace-race.md) | ✅ | ✅ | Windows 上多个 isolate 同时读写同一本书的插图表缓存：读撞 errno 32、替换撞 errno 5 |
| [BUG-3518](bugs/BUG-3518-ios-audio-lane-page-bleed.md) | ✅ | ✅ | iOS 竖排翻页：有声书当前句窄条越出页尾、画进下一页页顶 |
| [BUG-3517](bugs/BUG-3517-video-chrome-double-click-fullscreen.md) | ✅ | ✅ | video-chrome-double-click-fullscreen |
| [BUG-3516](bugs/BUG-3516-collection-member-touch-longpress-no-menu.md) | ✅ | ✅ | 合集详情页触屏长按成员只进多选，拿不到库页同一份卡片菜单 |
| [BUG-3515](bugs/BUG-3515-collection-episode-menu-download-on-local-file.md) | ✅ | ✅ | 合集详情集卡菜单对本机已有文件的集仍显示「下载本集」 |
| [BUG-3514](bugs/BUG-3514-manga-ipad-pinch-zoom-broken.md) | ✅ | ✅ | iPad 漫画阅读器双指缩放失灵、大滑动后突然放大到上限并卡死 |
| [BUG-3513](bugs/BUG-3513-collection-detail-duplicate-tag-button.md) | ✅ | ✅ | 合集详情页顶栏标签按钮与 hero「编辑标签」功能重复 |
| [BUG-3512](bugs/BUG-3512-collection-overall-progress-and-continue-target.md) | ✅ | ✅ | 合集「整体进度」2/4 读完显示 100%，读完第二卷「继续」回到第一卷 |
| [BUG-3511](bugs/BUG-3511-video-mining-audio-follows-stale-track.md) | ✅ | ✅ | video-mining-audio-follows-stale-track |
| [BUG-3510](bugs/BUG-3510-manga-local-ocr-boxes-misaligned.md) | ✅ | ✅ | manga-local-ocr-boxes-misaligned |
| [BUG-3509](bugs/BUG-3509-manga-volume-opens-other-volume-cached-pages.md) | ✅ | ✅ | manga-volume-opens-other-volume-cached-pages |
| [BUG-3508](bugs/BUG-3508-deleted-book-returns-as-remote-placeholder.md) | ✅ | ✅ | deleted-book-returns-as-remote-placeholder |
| [BUG-3507](bugs/BUG-3507-video-mpv-sync-getproperty-ui-stall.md) | ✅ | ✅ | Windows 视频播放偶发冻帧：UI 线程同步读写 mpv 排内核锁 |
| [BUG-3506](bugs/BUG-3506-ios-stroke-highlight-stall.md) | ✅ | ✅ | iOS 笔触样式高亮停住不跟随、查词无高亮 |
| [BUG-3505](bugs/BUG-3505-anki-crossref-deeplink-includes-furigana.md) | ✅ | ✅ | anki-crossref-deeplink-includes-furigana |
| [BUG-3504](bugs/BUG-3504-ffmpeg-min-missing-decoders-tls-pin.md) | ✅ | ✅ | 桌面捆绑 ffmpeg-min 缺一批可导入格式的解码器 / muxer，且没打证书钉扎补丁（-tls_pin_sha256 不认） |
| [BUG-3503](bugs/BUG-3503-dash-mpd-mining-demuxer.md) | ✅ | ✅ | 在线视频源给 DASH 清单（manifest.mpd）时制卡失败：捆绑 ffmpeg 缺 dash demuxer（required audio missing / Invalid data） |
| [BUG-3502](bugs/BUG-3502-srs-deck-count-rollup.md) | ✅ | ✅ | 复习牌组列表：父牌组新卡/到期数没按子牌组截断后自底向上汇总 |
| [BUG-3501](bugs/BUG-3501-settings-row-dialog-intrinsic-layout.md) | ✅ | ✅ | settings-row-dialog-intrinsic-layout |
| [BUG-3500](bugs/BUG-3500-snapshot-mkv-video-missing-dts.md) | ✅ | ✅ | 在线视频同步片段画面花屏（缓冲副本丢掉 Matroska B 帧视频包） |
| [BUG-3499](bugs/BUG-3499-snapshot-laced-opus-audio-truncated.md) | ✅ | ✅ | 在线视频同步片段的音频只剩 0.2～0.4 秒且断续（缓冲副本丢音频包） |
| [BUG-3498](bugs/BUG-3498-seekbar-click-toggles-pause.md) | ✅ | ✅ | seekbar-click-toggles-pause |
| [BUG-3497](bugs/BUG-3497-reader-open-fushi-local-dns.md) | ✅ | ✅ | Windows 开书/跨章白屏约 2 秒：WebView2 每次导航解析 fushi.local 走组播名称解析 |
| [BUG-3496](bugs/BUG-3496-audio-first-play-jumps-book-start.md) | ✅ | ✅ | 有声书首次播放载入窗口位置为 0 致正文跳回书首 |
| [BUG-3495](bugs/BUG-3495-video-remote-row-toggle-tint.md) | ✅ | ✅ | 视频遥控：开关类按钮放进主控制行时没有着色 |
| [BUG-3494](bugs/BUG-3494-goldens-windows-red-triage.md) | ✅ | ✅ | Windows 本机 test/goldens 18 张基准图过期（CI 排除 golden，M3E 改版后无人重生成） |
| [BUG-3493](bugs/BUG-3493-srs-deck-list-names-hidden.md) | ✅ | ✅ | 复习牌组列表：子牌组名字被行首图标与整格缩进挤没、空默认牌组删不掉又常驻 |
| [BUG-3492](bugs/BUG-3492-mining-overwrite-same-popup.md) | ✅ | ✅ | 在线视频后台制卡后，同一查词弹窗里点 ✓ / 高级制卡确认没反应、不覆盖 |
| [BUG-3491](bugs/BUG-3491-video-episode-progress-refresh.md) | ✅ | ✅ | 视频剧集进度返回不刷新、重看已看集续播跳下一集、自动标记看完判定不一致 |
| [BUG-3490](bugs/BUG-3490-card-clip-review-stream.md) | ✅ | ✅ | 卡片片段回看远端视频被要求先下载 |
| [BUG-3489](bugs/BUG-3489-feedback-video-compress-locks-form.md) | ✅ | ✅ | 反馈视频压缩中附件 × 与文字框都点不动 |
| [BUG-3488](bugs/BUG-3488-video-paused-sentence-skip-stuck.md) | ✅ | ✅ | 视频暂停时上/下一句跳不动，字幕约 2 秒后弹回原句 |
| [BUG-3487](bugs/BUG-3487-screen-ocr-mine-full-sentence.md) | ✅ | ✅ | 截屏识字制卡句子只有被点字所在一行，竖排/折行长句只剩半句 |
| [BUG-3485](bugs/BUG-3485-android-gamepad-b-focus-ring.md) | ✅ | ✅ | Android 手柄 B 在触摸模式下变系统返回 + 屏幕外缘系统焦点框 |
| [BUG-3484](bugs/BUG-3484-reader-text-justify.md) | ✅ | ✅ | 两端对齐开关开启时正文不对齐（Standard Ebooks EPUB） |
| [BUG-3483](bugs/BUG-3483-detail-section-header-trailing-misaligned.md) | ✅ | ✅ | 详情页分区头 trailing 按钮不贴右缘（剧集多选 ✕ 位置歪） |
| [BUG-3482](bugs/BUG-3482-ios-continuous-cross-axis-drag.md) | ✅ | ✅ | iOS 滚动模式交叉轴能被拖动（竖排上下 / 横排左右） |
| [BUG-3481](bugs/BUG-3481-audiobook-gap-fill-skipped-text.md) | ✅ | ✅ | 有声书 ASR 漏转后半句时合缝切点落空、整句无人认领 |
| [BUG-3480](bugs/BUG-3480-screen-ocr-hdr-capture.md) | ✅ | ✅ | Windows 截屏识字在系统开 HDR 时截图发白过曝 |
| [BUG-3455](bugs/BUG-3455-srs-apkg-proto3-zero-defaults.md) | ✅ | ✅ | srs-apkg-proto3-zero-defaults |
| [BUG-3454](bugs/BUG-3454-hidden-term-dict-still-in-lookup-engine.md) | ✅ | ✅ | hidden-term-dict-still-in-lookup-engine |
| [BUG-3453](bugs/BUG-3453-reader-cue-gap-glues-last-word.md) | ✅ | ✅ | reader-cue-gap-glues-last-word |
| [BUG-3452](bugs/BUG-3452-peer-book-download-followups.md) | ✅ | ✅ | 对端书下载后多出未下载卡、合集册数翻倍、跳回顶部、最近阅读排序错位 |
| [BUG-3451](bugs/BUG-3451-video-bar-menu-hides-controls.md) | ✅ | ✅ | 视频控制条「⋯」只有一项仍弹菜单、点开菜单时控制条消失 |
| [BUG-3450](bugs/BUG-3450-browser-ext-subtitle-positioning.md) | ✅ | ✅ | 浏览器扩展字幕底板在全屏下与屏幕同高、缩放后整块上移飞出屏幕 |
| [BUG-3449](bugs/BUG-3449-video-fullscreen-esc-skips-panel-ladder.md) | ✅ | ✅ | video-fullscreen-esc-skips-panel-ladder |
| [BUG-3448](bugs/BUG-3448-popup-nowrap-group-overflows-card.md) | ✅ | ✅ | 查词卡里词典 nowrap 词组整组画到卡片外 |
| [BUG-3447](bugs/BUG-3447-rail-toggle-right-edge-flicker.md) | ✅ | ✅ | rail-toggle-right-edge-flicker |
| [BUG-3446](bugs/BUG-3446-reader-background-transient-position-persisted.md) | ✅ | ✅ | 安卓切后台时临时排版的页首字被落库，进程被回收后重开退一页 |
| [BUG-3445](bugs/BUG-3445-subtitle-color-picker-compact.md) | ✅ | ✅ | 手机字幕取色器被裁且描边关不掉、全局设置缺颜色项 |
| [BUG-3444](bugs/BUG-3444-book-collection-continue-next-volume.md) | ✅ | ✅ | book-collection-continue-next-volume |
| [BUG-3443](bugs/BUG-3443-adopted-online-manga-delete-not-propagated.md) | ✅ | ✅ | 互联收下的在线漫画收不到对端从所有设备删除 |
| [BUG-3442](bugs/BUG-3442-inline-video-word-audio-overlap.md) | ✅ | ✅ | 视频片段（WebM 内嵌）制卡翻面时单词音频与句子片段同时播放 |
| [BUG-3441](bugs/BUG-3441-remote-series-volumes-not-in-collection.md) | ✅ | ✅ | 远端占位分卷不进本地同系列合集 |
| [BUG-3440](bugs/BUG-3440-subtitle-delay-readout-focus-ring.md) | ✅ | ✅ | 字幕调轴读数胶囊的焦点环四角残缺 |
| [BUG-3439](bugs/BUG-3439-android-local-audio-lost-after-activity-recreate.md) | ✅ | ✅ | Android 查词本地音频库「某时起」失效，重启才恢复 |
| [BUG-3438](bugs/BUG-3438-watermelon-avatar-blurry.md) | ✅ | ✅ | 「超级大西瓜」页头像清晰度太低 |
| [BUG-3437](bugs/BUG-3437-remote-download-delete-files-ignored.md) | ✅ | ✅ | 远端代下载任务删除时「同时删除已下载文件」勾选被丢弃 |
| [BUG-3436](bugs/BUG-3436-galgame-skip-backlog-chars-counted.md) | ✅ | ✅ | galgame-skip-backlog-chars-counted |
| [BUG-3435](bugs/BUG-3435-reader-highlight-lane-latin-ink.md) | ✅ | ✅ | 小说高亮条瘦身后西文上伸 / 下延字母没被包住 |
| [BUG-3434](bugs/BUG-3434-lyrics-mining-context-sentences.md) | ✅ | ✅ | 歌词模式高级制卡无法前后加句 |
| [BUG-3433](bugs/BUG-3433-lyrics-illustrations-scan-on-ui-isolate.md) | ✅ | ✅ | 歌词模式 / 插图册每次打开都在 UI isolate 上整书扫插图 |
| [BUG-3432](bugs/BUG-3432-audiobook-long-chapter-open-timeout.md) | ✅ | ✅ | 长章有声书开书白屏、「内容加载超时」 |
| [BUG-3431](bugs/BUG-3431-continuous-reopen-column-drift-and-follow-zero-save.md) | ✅ | ✅ | 滚动模式每次重开回退一列 + 跟读时视口首字 0 与句位交替落库 |
| [BUG-3430](bugs/BUG-3430-reader-open-audio-live-position-and-play-before-seek.md) | ✅ | ✅ | 带有声书开书只信播放器实时位置 + 播放不等恢复 seek：先跳到书首句再跳回 |
| [BUG-3429](bugs/BUG-3429-downloaded-book-key-mismatch-delete-lost.md) | ✅ | ✅ | 从对端下载的书落地键不同导致跨设备删除丢失 |
| [BUG-3428](bugs/BUG-3428-srs-apkg-unicase.md) | ✅ | ✅ | 安卓导入新格式 Anki 包报 no such collation sequence: unicase |
| [BUG-3427](bugs/BUG-3427-srs-ios-kernel-unlinked.md) | ✅ | ✅ | iOS 复习页报排程内核不可用：Runner 未链入 fushi_fsrs |
| [BUG-3426](bugs/BUG-3426-nav-order-move-buttons-hit-area-below-48dp.md) | ✅ | ✅ | nav-order-move-buttons-hit-area-below-48dp |
| [BUG-3425](bugs/BUG-3425-game-stream-card-missing-host-dict-styles.md) | ✅ | ✅ | game-stream-card-missing-host-dict-styles |
| [BUG-3424](bugs/BUG-3424-feedback-ticket-store-concurrent-write-tmp-race.md) | ✅ | ✅ | feedback-ticket-store-concurrent-write-tmp-race |
| [BUG-3423](bugs/BUG-3423-stream-subtitle-align-probe-too-long.md) | ✅ | ✅ | 媒体服务器 / 在线源视频字幕波形调轴要等太久（流只需前 3 分钟） |
| [BUG-3422](bugs/BUG-3422-anime-download-seed-year-suffix.md) | ✅ | ✅ | anime-download-seed-year-suffix |
| [BUG-3421](bugs/BUG-3421-reader-highlight-lanes-under-book-paragraph-background.md) | ✅ | ✅ | 书自带段落底色盖住高亮窄条 |
| [BUG-3420](bugs/BUG-3420-reader-font-baseline-flag-uncached-ui-isolate.md) | ✅ | ✅ | 阅读器字体请求每次都在 UI isolate 上同步清竖排基线位、无缓存 |
| [BUG-3419](bugs/BUG-3419-manga-failed-page-tap-swallows-paging.md) | ✅ | ✅ | 在线漫画失败页吞掉点击翻页，读者卡在失败页翻不走 |
| [BUG-3418](bugs/BUG-3418-anki-jump-remote-video-not-found.md) | ✅ | ✅ | 从 Anki 卡片跳回视频提示「此设备没有对应来源」，但互联 host / 服务端上有 |
| [BUG-3417](bugs/BUG-3417-recommended-pack-schema.md) | ✅ | ✅ | 推荐包重新导出抬高schema导致旧版强制更新 |
| [BUG-3416](bugs/BUG-3416-ios-lyrics-vertical-first-blank.md) | ✅ | ✅ | iOS竖排进入歌词模式不显示且切横排无法恢复 |
| [BUG-3415](bugs/BUG-3415-lyrics-popup-dict-header-tap-closes.md) | 🚧 | 🚧 | 歌词模式点查词弹窗词典折叠标题后弹窗整个关闭 |
| [BUG-3414](bugs/BUG-3414-lyrics-speed-chip-press-wrap.md) | ✅ | ✅ | 歌词模式倍速键点击时文字折行跳动 |
| [BUG-3413](bugs/BUG-3413-video-chrome-brightness.md) | ✅ | ✅ | 视频播放器 chrome 与面板不跟随日间/深色模式 |
| [BUG-3412](bugs/BUG-3412-lookup-toolbar-size.md) | ✅ | ✅ | 阅读器查词框顶栏三组按钮尺寸不统一 |
| [BUG-3411](bugs/BUG-3411-ios-landscape-subtitle-list-safe-area.md) | ✅ | ✅ | iOS 横屏视频字幕列表侧栏右侧整条安全区空着 |
| [BUG-3410](bugs/BUG-3410-manga-crop-done-capsule.md) | ✅ | ✅ | 手机漫画高级制卡全屏框选页右上角「完成」在动作胶囊里偏左 |
| [BUG-3395](bugs/BUG-3395-vn-merged-image-hides-sentence.md) | ✅ | ✅ | VN 图文合并屏插图铺满整屏，同屏句子被挤出屏外 |
| [BUG-3389](bugs/BUG-3389-floating-lyric-quick-font-size-resets-style.md) | ✅ | ✅ | 阅读器快捷设置改悬浮字幕字号会清空圆角与窗宽 |
| [BUG-3388](bugs/BUG-3388-floating-lyric-context-outline-dim.md) | ✅ | ✅ | 悬浮字幕多句时上下文行描边被降亮字色覆盖 |
| [BUG-3387](bugs/BUG-3387-manga-ai-ocr-drops-lens-columns.md) | ✅ | ✅ | 大模型OCR回写丢失Lens列几何致查词错位 |
| [BUG-3386](bugs/BUG-3386-android-mihon-image-url-unresolved.md) | ✅ | 🚧 | Android在线漫画不解析逐页图片地址 |
| [BUG-3385](bugs/BUG-3385-manga-online-failed-page-never-retried.md) | ✅ | ✅ | 在线直读取页失败后该页永久白屏 |
| [BUG-3371](bugs/BUG-3371-sync-compare-manga-zero-progress.md) | ✅ | ✅ | sync-compare-manga-zero-progress |
| [BUG-3370](bugs/BUG-3370-video-home-next-up-skips-open-only-episode.md) | ✅ | ✅ | video-home-next-up-skips-open-only-episode |
| [BUG-3369](bugs/BUG-3369-reader-highlight-one-em-lanes.md) | ✅ | ✅ | 阅读器高亮条太粗：所有字体都要一个字高 |
| [BUG-3368](bugs/BUG-3368-lyrics-ruby-selection-highlight.md) | ✅ | ✅ | 歌词模式查词高亮漏掉带注音的字 |
| [BUG-3367](bugs/BUG-3367-interconnect-playback-position-lww-no-conflict.md) | ✅ | ✅ | 互联视频/有声书播放位置纯 LWW 无冲突判定：两端各自看过后晚同步的一端被静默覆盖 |
| [BUG-3366](bugs/BUG-3366-ios-lyrics-vertical-sweep-column-order.md) | ✅ | ✅ | iOS 竖排歌词扫过高亮不按阅读顺序跨列 |
| [BUG-3365](bugs/BUG-3365-floating-ball-media-defaults.md) | ✅ | ✅ | 漫画等媒体页悬浮球出厂带一长列应用外按钮 |
| [BUG-3364](bugs/BUG-3364-mihon-speedbinb-grandparent-ctor.md) | ✅ | ✅ | Mihon 桌面 sidecar：SpeedBinb 系日漫源搜索报 VerifyError（R8 内联两层构造器） |
| [BUG-3363](bugs/BUG-3363-onboarding-back-arrow-duplicates-skip.md) | ✅ | ✅ | 新手引导左上返回箭头与「暂时跳过」重复且被误认为上一步 |
| [BUG-3362](bugs/BUG-3362-galgame-summary-not-selectable.md) | ✅ | ✅ | galgame 详情简介不能选择复制 |
| [BUG-3361](bugs/BUG-3361-collection-picker-count.md) | ✅ | ✅ | 「加入合集」弹窗的合集成员数与合集里实际显示的数量不一致 |
| [BUG-3360](bugs/BUG-3360-dashboard-video-cover-placeholder.md) | ✅ | ✅ | 首页继续区视频作品海报文件不在时直接显示占位，不回落到集封面 |
| [BUG-3359](bugs/BUG-3359-dropdown-menu-scroll-leak.md) | ✅ | ✅ | 下拉选择框（漫画源等）滚轮滚不动、页面顶栏反而跟着收起 |
| [BUG-3358](bugs/BUG-3358-webview-hwheel-sign-trackpad-page-turn.md) | ✅ | ✅ | WebView横向滚轮符号反了致触控板翻页方向反 |
| [BUG-3357](bugs/BUG-3357-persistent-snackbar-no-close.md) | ✅ | ✅ | 带动作的提示条常驻且没有关闭按钮，只能横滑关 |
| [BUG-3356](bugs/BUG-3356-ios-reader-edge-swipe-webview-history.md) | ✅ | ✅ | iOS 阅读器边缘侧滑触发 WKWebView 历史后退，正文位置被跳走 |
| [BUG-3355](bugs/BUG-3355-detail-backdrop-contained.md) | ✅ | ✅ | 两栏详情页模糊背景只画成窗口中间一块竖条（像莫名的毛玻璃） |
| [BUG-3354](bugs/BUG-3354-swipe-seek-hud-resets-on-release.md) | ✅ | ✅ | 横滑跳转松手瞬间 HUD 显示回滑动起始进度 |
| [BUG-3353](bugs/BUG-3353-ui-jank-theme-rail.md) | ✅ | ✅ | 设置开关与侧栏收展掉帧 |
| [BUG-3352](bugs/BUG-3352-wgc-pump-rate.md) | ✅ | ✅ | Windows WebView popup scroll capped near 32 fps by WGC pump timer |
| [BUG-3351](bugs/BUG-3351-home-swipe-settings-dead-end.md) | ✅ | ✅ | 移动端横滑切模块滑到设置页后滑不回去 |
| [BUG-3350](bugs/BUG-3350-video-preview-padding.md) | ✅ | ✅ | 视频句子音频试听不含首尾留白，与写卡区间不一致 |
| [BUG-3349](bugs/BUG-3349-popup-imported-font-synthetic-bold.md) | ✅ | ✅ | 查词弹窗导入字体只有常规字重时词头被合成加粗、字形中空 |
| [BUG-3348](bugs/BUG-3348-manga-drop-epub-multi.md) | ✅ | ✅ | 漫画库拖入 EPUB 先走书籍导入、多选拖入只导一本 |
| [BUG-3347](bugs/BUG-3347-shelf-name-sort-display-title.md) | ✅ | ✅ | 书架/漫画库按名称排序与显示名不一致、全角数字不按数值排 |
| [BUG-3346](bugs/BUG-3346-ios-lyrics-vertical-long-cue-sweep-vanish.md) | ✅ | ✅ | iOS 竖排歌词播放时长句整列消失（BUG-3280 修复无效） |
| [BUG-3345](bugs/BUG-3345-popup-trackpad-slow-scroll-locked-as-pinch.md) | ✅ | ✅ | 查词弹窗触控板慢滑被锁成捏合滑不动 |
| [BUG-3344](bugs/BUG-3344-online-source-bridge-error-raw.md) | ✅ | ✅ | AI 下载漫画失败时把 BRIDGE_HTTP_500 原始异常甩给用户 |
| [BUG-3343](bugs/BUG-3343-blink-vertical-highlight-misplaced.md) | ✅ | ✅ | Android 旧 WebView（Blink 105–119）竖排查词高亮错位 / 不可见 |
| [BUG-3342](bugs/BUG-3342-video-pause-ocr-opt-in.md) | ✅ | ✅ | 视频暂停 OCR 默认自动运行并弹漫画文案的 Lens 同意框 |
| [BUG-3341](bugs/BUG-3341-manga-card-menu-ocr.md) | ✅ | ✅ | 漫画卡菜单显示「导入有声书」而没有 OCR，多选也没有批量 OCR |
| [BUG-3340](bugs/BUG-3340-pill-equal-height.md) | ✅ | ✅ | 库页工具行按钮组胶囊比搜索框高 |
| [BUG-3339](bugs/BUG-3339-gamepad-prev-subtitle-degrades.md) | ✅ | ✅ | 手柄「上一句字幕」退化成固定秒数回退 |
| [BUG-3338](bugs/BUG-3338-floating-chrome-scrim-seam.md) | ✅ | ✅ | 库页外壳页签胶囊下方横穿一条细线（浮动工具区两层遮罩接缝叠加） |
| [BUG-3337](bugs/BUG-3337-peer-book-concurrent-download.md) | ✅ | ✅ | 同时下载多本对端书籍崩溃 / 合集内进度不实时 / 多选合集下载无效 / 下载完成书架跳顶 |
| [BUG-3336](bugs/BUG-3336-ext-scroll-follow.md) | ✅ | ✅ | 浏览器扩展查词后滚动页面，高亮与弹窗停在原位 |
| [BUG-3335](bugs/BUG-3335-startup-idle-wavy-ticker.md) | ✅ | ✅ | 启动后持续卡顿：静止的确定态波浪进度条常驻 ticker 每帧重绘 |
| [BUG-3334](bugs/BUG-3334-log-upload-no-retry.md) | ✅ | ✅ | 日志上传遇瞬时网络故障直接失败 |
| [BUG-3333](bugs/BUG-3333-manga-ocr-stale-regions-dropped.md) | ✅ | ✅ | 漫画 OCR 覆盖层字级区域对不上文字时逐个丢弃，部分字无可点区域 |
| [BUG-3332](bugs/BUG-3332-remote-video-mining-work-tag.md) | ✅ | ✅ | 在线视频制卡标签只有「Episode 2」，缺作品名 |
| [BUG-3331](bugs/BUG-3331-anime-source-download-mining-uid.md) | ✅ | ✅ | 扩展下载到本地的集制卡失败：Invalid library UID |
| [BUG-3330](bugs/BUG-3330-gamepad-hold-speed-toggles.md) | ✅ | ✅ | 手柄「按住临时倍速」变成点按切换，长按也只算一次点按 |
| [BUG-3329](bugs/BUG-3329-emby-movie-detail.md) | ✅ | ✅ | 媒体服务器电影点卡直接播放，没有详情页与版本选择 |
| [BUG-3328](bugs/BUG-3328-favorite-removal-drops-lookup-selection.md) | ✅ | ✅ | 阅读器删除收藏 / 标注高亮后查词选区丢失 |
| [BUG-3327](bugs/BUG-3327-plex-paused-heartbeat.md) | ✅ | ✅ | Plex心跳把已暂停条目重新标成播放中 |
| [BUG-3326](bugs/BUG-3326-ruby-sentence-highlight-joints.md) | ✅ | ✅ | 有声书当前句高亮在振假名处断开、长注音处叠色 |
| [BUG-3325](bugs/BUG-3325-lua-subtitle-scripts.md) | ✅ | ✅ | Lua 脚本读不到字幕：字幕结束自动暂停脚本在 Fushi 无效 |
| [BUG-3324](bugs/BUG-3324-reader-copy-menu-after-lookup-swipe.md) | 🚧 | 🚧 | iOS 阅读器查词关闭后滑动自动弹出复制框并卡顿（未复现） |
| [BUG-3323](bugs/BUG-3323-webkit-highlight-anonymous-block.md) | ✅ | ✅ | iOS/macOS 分页阅读器拖选与查词高亮不可见（页顶注音预留的块级 p::after 让正文进匿名块） |
| [BUG-3322](bugs/BUG-3322-jellyfin-paused-heartbeats.md) | ✅ | ✅ | Jellyfin 延迟位置心跳覆盖暂停状态 |
| [BUG-3321](bugs/BUG-3321-win-folder-picker-crash.md) | ✅ | ✅ | Windows 选文件夹后崩溃（comdlg32 CFileOpenSave 释放已释放的 IShellItem） |
| [BUG-3320](bugs/BUG-3320-lookup-header-buttons-overlap.md) | ✅ | ✅ | 查词弹窗窄宽时按钮组压住词头 |
| [BUG-3319](bugs/BUG-3319-graphic-subtitle-mining-black-frame.md) | ✅ | ✅ | 图形字幕制卡只有黑色静图、无同步视频和句子音频 |
| [BUG-3318](bugs/BUG-3318-graphic-ocr-card-no-apple-surface.md) | ✅ | ✅ | 图形字幕OCR进度卡在Apple与墨水屏下不走播放器浮层表面 |
| [BUG-3317](bugs/BUG-3317-bitmap-subtitle-oversize-oom.md) | ✅ | ✅ | 位图字幕对象声明超大尺寸时一次分配数GB平面 |
| [BUG-3316](bugs/BUG-3316-libmpv-probe-tests-release-backend.md) | ✅ | ✅ | media_kit 热重启探针预编译后实际测的是 release 后端 |
| [BUG-3315](bugs/BUG-3315-windows-hi10p-h264-software-decode.md) | ✅ | ✅ | Windows 播放 H.264 High 10 走 CPU 软解掉帧；诊断默认不采 mpv 掉帧统计 |
| [BUG-3314](bugs/BUG-3314-graphic-subtitle-ocr-ruby-tap-duplicate.md) | ✅ | ✅ | 图片字幕OCR点击位置偏移、振假名混入正文、转录出重复字幕 |
| [BUG-3313](bugs/BUG-3313-ass-seek-animation-stale-clock.md) | ✅ | ✅ | ASS 字幕跳转后位置/淡入淡出时间错乱（动画读滞后的原始播放位置） |
| [BUG-3312](bugs/BUG-3312-audio-cd-cda-import.md) | ✅ | ✅ | 音频 CD 导入视频库一条不收：需先抓轨成 FLAC（Windows .cda / macOS .aiff 挂载） |
| [BUG-3311](bugs/BUG-3311-android-lookup-audio-duck.md) | ✅ | ✅ | android-video-lookup-word-audio-ducks-video |
| [BUG-3310](bugs/BUG-3310-double-tap-pause-gated-by-synced-click-switch.md) | ✅ | ✅ | 移动端双击暂停被跨设备同步的「点击画面播放/暂停」开关静默关掉 |
| [BUG-3309](bugs/BUG-3309-ios-md3-adaptive-cupertino-leak.md) | ✅ | ✅ | iOS 上 MD3 设计系统的 .adaptive 控件仍渲染 Cupertino 外观（来源顺序对话框绿开关） |
| [BUG-3308](bugs/BUG-3308-popup-round-button-press-square.md) | ✅ | ✅ | 查词弹窗点「+」制卡按钮时闪出完全直角的方块 |
| [BUG-3307](bugs/BUG-3307-feedback-screenshot-platform-view.md) | ✅ | ✅ | 反馈自动截图缺 WebView 等平台视图（iOS 查词卡整块空白） |
| [BUG-3306](bugs/BUG-3306-lookup-clear-x-not-working.md) | 🚧 | 🚧 | 查词页搜索框 X 清不掉结果（反馈 DUiNPr1J10，未复现） |
| [BUG-3305](bugs/BUG-3305-sync-exit-warning-on-lookup-back.md) | ✅ | ✅ | 查词页有查询时侧滑返回弹出「同步进行中」（同步全关） |
| [BUG-3304](bugs/BUG-3304-feedback-attachment-no-retry.md) | ✅ | ✅ | 反馈附件上传失败后无法重试 |
| [BUG-3303](bugs/BUG-3303-leaderboard-register-forces-consent.md) | ✅ | ✅ | 排行榜注册强制同意公开且绑定启用上传 |
| [BUG-3302](bugs/BUG-3302-collection-continue-stale-snapshot.md) | ✅ | ✅ | 合集详情「继续阅读」停在进页快照，不随阅读更新 |
| [BUG-3301](bugs/BUG-3301-audiobook-panel-nested-scroll.md) | ✅ | ✅ | 有声书面板矮视口外层滚动套固定高度内层章节列表，滚不到底 |
| [BUG-3300](bugs/BUG-3300-press-scale-release-after-dispose.md) | ✅ | ✅ | FushiPressScale 松手路径读已销毁 State.context（文件选择器闪退） |
| [BUG-3299](bugs/BUG-3299-profile-binding-sticky.md) | ✅ | ✅ | 绑定配置切换后无绑定条目不回到用户自选配置 |
| [BUG-3298](bugs/BUG-3298-episode-switch-reentry.md) | ✅ | ✅ | 视频换集 _switchEpisode 无防重入 |
| [BUG-3297](bugs/BUG-3297-subtitle-list-open-remeasure.md) | ✅ | ✅ | 视频字幕列表每次打开都把当前句之前的行重新排版两遍 |
| [BUG-3296](bugs/BUG-3296-video-enhance-off-vertical-squash.md) | ✅ | ✅ | Windows 关闭画质增强后画面纵向被压扁约 0.74% |
| [BUG-3295](bugs/BUG-3295-ios-popup-m3e-color.md) | 🚧 | 🚧 | iOS 查词框没有上 M3E 着色（未复现） |
| [BUG-3294](bugs/BUG-3294-popup-mine-button-blue-box.md) | 🚧 | 🚧 | 点制卡按钮出现蓝色方框背景（未复现） |
| [BUG-3293](bugs/BUG-3293-popup-loading-spinner-lingers.md) | ✅ | ✅ | 查词加载指示器在结果出来后仍压着结果转 |
| [BUG-3292](bugs/BUG-3292-reader-popup-under-floating-chrome.md) | ✅ | ✅ | 阅读器悬浮底栏/迷你播放条盖住查词弹窗 |
| [BUG-3291](bugs/BUG-3291-clip-export-drops-ass-style.md) | ✅ | ✅ | 片段导出烧字幕丢失原字幕颜色与加粗 |
| [BUG-3290](bugs/BUG-3290-bluray-menu-unconsumed-input-error.md) | ✅ | ✅ | 原盘菜单方向键 / 点击没被原盘接收时报「未能执行菜单操作」 |
| [BUG-3289](bugs/BUG-3289-emby-short-query-zero-count.md) | ✅ | ✅ | Emby 短查询 TotalRecordCount 清零，搜索把整页命中丢弃 |
| [BUG-3288](bugs/BUG-3288-popup-headword-wheel-scroll.md) | ✅ | ✅ | 查词弹窗词头放得下仍可被滚轮纵向滚动 |
| [BUG-3287](bugs/BUG-3287-video-subtitle-highlight-stroke.md) | ✅ | ✅ | 视频字幕查词高亮底色盖不住 .ass 描边 |
| [BUG-3286](bugs/BUG-3286-video-fullscreen-file-dialog-hidden.md) | ✅ | ✅ | 视频全屏时系统文件对话框被压在全屏窗口下 |
| [BUG-3285](bugs/BUG-3285-video-skip-cue-stale-subtitle-stack.md) | ✅ | ✅ | 上/下一句跳转旧字幕残留、新句被顶高 |
| [BUG-3284](bugs/BUG-3284-android-torrent-libcxx-shared.md) | ✅ | ✅ | Android 内置下载引擎 dlopen 失败被判缺少运行库 |
| [BUG-3283](bugs/BUG-3283-floating-scrim-nested-hardedge-after-collapse.md) | ✅ | ✅ | 库页工具区收起后内容中间残留浅色横带（嵌套遮罩按恒定 inset 起画） |
| [BUG-3282](bugs/BUG-3282-lyrics-scroll-layer-explosion.md) | ✅ | ✅ | 歌词滚动帧率低 |
| [BUG-3281](bugs/BUG-3281-lyrics-punctuation-latin-font.md) | ✅ | ✅ | 歌词模式标点与引号字形与正文不一致 |
| [BUG-3280](bugs/BUG-3280-lyrics-vertical-sweep-webkit-columns-vanish.md) | ✅ | ✅ | iOS竖排歌词播放时长句后几列消失 |
| [BUG-3279](bugs/BUG-3279-lyrics-vertical-popup-squeezed.md) | ✅ | ✅ | 竖排歌词查词弹窗被压扁且上下乱跳 |
| [BUG-3278](bugs/BUG-3278-video-continue-row-hover-side-clip.md) | ✅ | ✅ | 视频库继续观看横滚行悬停放大被视口左右裁剪 |
| [BUG-3277](bugs/BUG-3277-zip-unicode-path-extra.md) | ✅ | ✅ | Yomitan zip 的 Info-ZIP Unicode Path(0x7075) 文件名被忽略，大辞林 24 张图缺失 |
| [BUG-3276](bugs/BUG-3276-bitmap-subs-remote-timing-ocr.md) | ✅ | ✅ | VobSub/DVB 图形字幕与远程播放没有逐句时间与整轨 OCR |
| [BUG-3275](bugs/BUG-3275-graphic-subtitle-ocr-duplicate-slow.md) | ✅ | ✅ | 图形字幕整轨OCR文字重复且极慢 |
| [BUG-3274](bugs/BUG-3274-popup-switch-word-false-empty.md) | ✅ | ✅ | 视频页换词时查词弹窗先闪「未找到」、滑动掉帧 |
| [BUG-3273](bugs/BUG-3273-ocr-progress-card-contrast.md) | ✅ | ✅ | 图形字幕转文字进度卡浅色主题下文字看不清且无法收起 |
| [BUG-3272](bugs/BUG-3272-anki-auto-reposition-failure-reason-lost.md) | ✅ | ✅ | 自动重排失败原因被吞且整牌组请求走交互超时 |
| [BUG-3271](bugs/BUG-3271-expansion-tile-pagestorage-collision.md) | ✅ | ✅ | 视频设置面板字幕分类下方整片灰（展开区与滚动视图 PageStorage 槽冲突） |
| [BUG-3270](bugs/BUG-3270-anki-dict-media-dangling-placeholder.md) | ✅ | ✅ | 制卡缺词典媒体时卡片残留 fushi_dict_N 占位图，AnkiDroid 报加载失败 |
| [BUG-3269](bugs/BUG-3269-local-audio-reference-internal-name.md) | ✅ | ✅ | 本地发音库引用文件名像内部副本时被重挂到不存在的路径 |
| [BUG-3268](bugs/BUG-3268-oauth-mobile-redirect-registration.md) | ✅ | ✅ | 移动端云同步改名回调未同步云端登记 |
| [BUG-3267](bugs/BUG-3267-lookup-highlight-two-colors.md) | ✅ | ✅ | 查词窗源文本条与结果卡命中高亮两种颜色 |
| [BUG-3266](bugs/BUG-3266-scrape-title-ending-in-year.md) | ✅ | ✅ | 片名以年份结尾时被当裸年份剥掉，刮削查无 |
| [BUG-3265](bugs/BUG-3265-anki-css-open-attribute-pruned.md) | ✅ | ✅ | 制卡词典 CSS 裁剪把 details[open] 等交互态属性规则裁掉 |
| [BUG-3264](bugs/BUG-3264-feedback-dev-list-stale-request.md) | ✅ | ✅ | 反馈处理台列表被取代的旧请求仍清加载中并写错误 |
| [BUG-3263](bugs/BUG-3263-pill-segmented-width-estimate.md) | ✅ | ✅ | MD3 胶囊分段估宽与绘制不同源导致段被钳窄截断 |
| [BUG-3262](bugs/BUG-3262-hdr-compositor-failure-cached.md) | ✅ | ✅ | HDR合成器一次失败就整个进程记成不支持 |
| [BUG-3261](bugs/BUG-3261-mixed-kana-idiom-lookup.md) | ✅ | ✅ | 汉字假名混写的惯用句（棚にあげる）查不到 |
| [BUG-3260](bugs/BUG-3260-emby-subtitle-player-fallback-url.md) | ✅ | ✅ | 外挂字幕解析为空时交给 libmpv 的是失效的 DeliveryUrl |
| [BUG-3259](bugs/BUG-3259-feedback-reopen-cap-race.md) | ✅ | ✅ | 反馈重新提交次数上限先 COUNT 再 INSERT 并发可超、重新提交跳过同来源判重 |
| [BUG-3258](bugs/BUG-3258-little-busters-luca-no-text.md) | ✅ | ✅ | Little Busters!（LucaSystem 引擎）连文本都抓不到 |
| [BUG-3257](bugs/BUG-3257-ctl-shortcuts-wheel-display-format.md) | ✅ | ✅ | 桌面CLI快捷键列表滚轮绑定在macOS输出显示格式 |
| [BUG-3256](bugs/BUG-3256-home-tab-notifier-stale-after-module-off.md) | ✅ | ✅ | 当前 tab 被非设置页途径关掉时外壳 tab 通知残留旧值 |
| [BUG-3255](bugs/BUG-3255-ext-offset-negative-zero.md) | ✅ | ✅ | 浏览器扩展字幕偏移绝对值小于5ms时显示-0 |
| [BUG-3254](bugs/BUG-3254-video-delay-float-bar-stale.md) | ✅ | ✅ | 视频调轴浮条开着时快捷键改延迟，读数不跟且 ± 以旧值覆盖 |
| [BUG-3253](bugs/BUG-3253-game-stream-narrow-panel-overflow.md) | ✅ | ✅ | 串流窄布局面板最小高度 200 在软键盘弹出时溢出 |
| [BUG-3252](bugs/BUG-3252-hidden-remote-books-pref-cast.md) | 🚧 | 🚧 | 远端书隐藏列表偏好读取假定一定是字符串 |
| [BUG-3251](bugs/BUG-3251-audiobook-live-cue-replace-encoding.md) | ✅ | ✅ | 播放中换字幕后周期写入仍按旧 cue 编码，被杀则断点错位 |
| [BUG-3250](bugs/BUG-3250-shell-inline-title-unbounded.md) | ✅ | ✅ | 库页宽窗标题胶囊不限宽长页面名挤压页签 |
| [BUG-3249](bugs/BUG-3249-home-avatar-profile-name-stale.md) | ✅ | ✅ | 首页头像只在初始化读一次 Profile 名且吞掉排行榜刷新异常 |
| [BUG-3248](bugs/BUG-3248-audiobook-stale-token-sidecar.md) | ✅ | ✅ | 互联更新字幕后旧逐 token sidecar 残留 |
| [BUG-3247](bugs/BUG-3247-top-bar-follow-leading-budget.md) | ✅ | ✅ | 顶栏动作紧跟返回键时自适应溢出少算 8px 提前收进溢出菜单 |
| [BUG-3246](bugs/BUG-3246-manga-direct-open-ignores-resume-target.md) | ✅ | ✅ | 首页继续等直接打开在线漫画不按重新打开位置偏好选章 |
| [BUG-3245](bugs/BUG-3245-hidden-remote-books-probe-creates-root.md) | ✅ | ✅ | 打开已从本机移除的远端书设置页会在云盘建同步根目录 |
| [BUG-3244](bugs/BUG-3244-hidden-remote-books-count-i18n.md) | ✅ | ✅ | 已从本机移除的远端书设置项副标题硬拼条数未走 i18n |
| [BUG-3243](bugs/BUG-3243-feedback-relation-chip-dead-tap.md) | ✅ | ✅ | 反馈人详情页关联 chip 对方不在本机时可点但没反应 |
| [BUG-3242](bugs/BUG-3242-feedback-reopen-shot-fail-silent.md) | ✅ | ✅ | 重新提交带原截图时单张取回失败不提示 |
| [BUG-3241](bugs/BUG-3241-feedback-draft-rewrite-on-blur.md) | ✅ | ✅ | 反馈草稿在桌面主窗每次失焦都整份重写（含截图） |
| [BUG-3240](bugs/BUG-3240-feedback-draft-restore-drops-autoshot.md) | ✅ | ✅ | 反馈提交页恢复草稿时丢掉本次打开自动截的图 |
| [BUG-3239](bugs/BUG-3239-feedback-detail-shot-no-retry.md) | ✅ | ✅ | 反馈详情页截图下载失败后本次打开期间不再重试 |
| [BUG-3238](bugs/BUG-3238-settings-slider-rejected-value.md) | ✅ | ✅ | 设置滑条松手后被拒绝的拖动值一直挂在滑块上 |
| [BUG-3237](bugs/BUG-3237-transcode-hls-seek-late-audio.md) | ✅ | ✅ | 互联转码 HLS：音轨比画面晚起的片子一 seek 就黑屏 EOF |
| [BUG-3236](bugs/BUG-3236-interconnect-bluray-title-unplayable.md) | ✅ | ✅ | 互联客户端打不开蓝光标题（host 把 .mpls 当视频直传） |
| [BUG-3235](bugs/BUG-3235-video-library-staged-first-paint.md) | ✅ | ✅ | 视频库首屏一块块加载 |
| [BUG-3234](bugs/BUG-3234-android-dict-import-oom-native-kill.md) | ✅ | ✅ | Android 导入英语大词典时原生进程被杀（low_ram 写死 false + MDX-in-zip 整条目解压进堆） |
| [BUG-3233](bugs/BUG-3233-bluray-disc-extras-missing-from-work-page.md) | ✅ | ✅ | 原盘菜单里的特典映像在作品资料页看不到 |
| [BUG-3232](bugs/BUG-3232-bluray-disc-extras-scraped-as-movie.md) | ✅ | ✅ | 电影盘上的特辑与菜单特典被各自当成整部电影刮削 |
| [BUG-3231](bugs/BUG-3231-bluray-menu-title-not-scraped.md) | ✅ | ✅ | 原盘菜单进入的标题建出无来源孤儿行，刮削永远刮不到 |
| [BUG-3230](bugs/BUG-3230-bluray-menu-hover-collapses.md) | ✅ | ✅ | 原盘菜单鼠标点击展开后移开鼠标菜单收起 |
| [BUG-3229](bugs/BUG-3229-bluray-menu-chrome-never-hides.md) | ✅ | ✅ | 原盘菜单左上角退出不自动隐藏且菜单栏不符合 M3E / Apple 规范 |
| [BUG-3228](bugs/BUG-3228-leaderboard-summary-stuck-loading.md) | ✅ | ✅ | 排行榜总字数卡加载失败后永远停在加载条 |
| [BUG-3225](bugs/BUG-3225-android-global-lookup-black-panel.md) | ✅ | ✅ | Android app 外查词窗词条区整块黑底、浅色主题文字看不见 |
| [BUG-3224](bugs/BUG-3224-anki-card-css-size.md) | ✅ | ✅ | 制卡把整份词典 CSS 内联进每个释义字段，AnkiDroid 预览 TransactionTooLargeException 打不开 |
| [BUG-3223](bugs/BUG-3223-video-fullscreen-episode-list-hang.md) | ✅ | ✅ | 全屏下从剧集列表换下一集：原生全屏中途掉线（反馈「点剧集列表就卡住了」） |
| [BUG-3222](bugs/BUG-3222-manga-prev-chapter-flash-first-page.md) | ✅ | ✅ | 翻回上一章先闪上一章开头再跳到末尾 |
| [BUG-3221](bugs/BUG-3221-manga-chapter-switch-queued-turns.md) | ✅ | ✅ | 换章装载期间多滑的几下在新章装好后被逐页消费 |
| [BUG-3220](bugs/BUG-3220-ios-ankimobile-no-return.md) | 🚧 | 🚧 | iOS 制卡后不跳回 Fushi，已制卡打勾不见 |
| [BUG-3219](bugs/BUG-3219-manga-swipe-not-following.md) | ✅ | ✅ | 漫画横滑翻页不跟手：拖动中页面不动，松手才翻 |
| [BUG-3218](bugs/BUG-3218-video-skip-intro-removed.md) | ✅ | ✅ | 跳过片头/片尾按钮无法关闭，按用户决定移除该功能 |
| [BUG-3217](bugs/BUG-3217-dict-style-radius-collapses-layout.md) | ✅ | ✅ | 词典样式开圆角后释义塌成一字一行 |
| [BUG-3216](bugs/BUG-3216-dictionary-page-mining-sentence.md) | ✅ | ✅ | 查词页制卡卡片没有句子 |
| [BUG-3215](bugs/BUG-3215-lapis-ipad-audio-buttons.md) | 🚧 | 🚧 | iPad 上 Lapis 卡片播放按钮孤零零落在左下角 |
| [BUG-3214](bugs/BUG-3214-video-graphic-ocr-mining.md) | 🚧 | 🚧 | 视频暂停 OCR 出的文字无法制卡 |
| [BUG-3213](bugs/BUG-3213-android-selection-range.md) | 🚧 | 🚧 | Android 长按选词高亮范围与实际不符 |
| [BUG-3212](bugs/BUG-3212-kansai-ta-deinflection.md) | ✅ | ✅ | もらうた 被推断成 もらう + 关西方言 -た |
| [BUG-3211](bugs/BUG-3211-dialog-hero-icon-stretched.md) | ✅ | ✅ | 对话框 hero 图标底板被撑成满宽横条（选择句子上下文顶部的 99） |
| [BUG-3210](bugs/BUG-3210-stale-popup-selection-text.md) | ✅ | ✅ | SelectionText 写入上一次查词的旧选区 |
| [BUG-3203](bugs/BUG-3203-macos-shortcut-display.md) | ✅ | ✅ | macOS 快捷键显示写死 Ctrl/Alt，引导键帽横向撑满 |
| [BUG-3202](bugs/BUG-3202-onboarding-hero-overlap.md) | ✅ | ✅ | 新手引导步骤 hero 压到页头进度条上 |
| [BUG-3201](bugs/BUG-3201-floating-ball-dedupe.md) | ✅ | ✅ | Fushi 在前台时应用内与应用外两颗悬浮球并排出现 |
| [BUG-3200](bugs/BUG-3200-feedback-reporter-attachments-hidden.md) | ✅ | ✅ | 反馈人在自己的反馈详情里看不到提交的截图和日志 |
| [BUG-3199](bugs/BUG-3199-media-server-subtitle-search-original-title.md) | ✅ | ✅ | 媒体服务器在线观看搜字幕用的是中文显示标题 |
| [BUG-3198](bugs/BUG-3198-emby-view-all-shows-folders.md) | ✅ | ✅ | Emby「查看全部」显示文件夹而不是剧 |
| [BUG-3197](bugs/BUG-3197-audiobook-reimport-keeps-progress.md) | ✅ | ✅ | 重新导入字幕后有声书音频进度被重置 |
| [BUG-3196](bugs/BUG-3196-host-tls-cn-non-ascii.md) | ✅ | ✅ | 计算机名含中文时主机服务开不起来（自签证书 CN/SAN 只收 ASCII） |
| [BUG-3195](bugs/BUG-3195-video-paused-seek-buffering-spinner.md) | ✅ | ✅ | 暂停状态下拖进度条后加载圈和 0 B/s 一直挂着 |
| [BUG-3194](bugs/BUG-3194-subtitle-list-actions-cover-text.md) | ✅ | ✅ | 字幕列表行尾动作按钮压住句尾、被压的词点不了查词 |
| [BUG-3193](bugs/BUG-3193-home-video-progress.md) | ✅ | ✅ | 首页继续栏视频缺进度显示 |
| [BUG-3192](bugs/BUG-3192-scrape-year-folder.md) | ✅ | ✅ | 带年份文件夹的番没刮上：裸年份未剥离 |
| [BUG-3191](bugs/BUG-3191-emby-external-ass-subtitle.md) | ✅ | ✅ | Emby 外挂 ASS 字幕加载失败 |
| [BUG-3190](bugs/BUG-3190-collection-detail-skeleton-dup-actions.md) | ✅ | ✅ | 作品资料页骨架旧样式、背景海报看不见、右上角与左侧按钮重复 |
| [BUG-3176](bugs/BUG-3176-ios-appbar-scroll-edge-line.md) | ✅ | ✅ | iOS详情页下拉时顶栏下沿露出一条线 |
| [BUG-3175](bugs/BUG-3175-page-header-scroll-jitter.md) | ✅ | ✅ | 页头随滚动收起来回跳 |
| [BUG-3174](bugs/BUG-3174-settings-slider-not-tracking.md) | ✅ | ✅ | 设置数值滑条拖动不跟手松手才变 |
| [BUG-3173](bugs/BUG-3173-theme-switch-window-flash.md) | ✅ | ✅ | 切主题或切深色时整页连闪 |
| [BUG-3149](bugs/BUG-3149-settings-jump-bar-follow.md) | ✅ | ✅ | 设置页分组跳转条不跟随当前分组横向滚动 |
| [BUG-3148](bugs/BUG-3148-profile-list-stale-after-import.md) | ✅ | ✅ | 互联下载/入站配置后配置管理列表不刷新，需重启才看到 |
| [BUG-3147](bugs/BUG-3147-interconnect-profile-stale-session.md) | ✅ | ✅ | 互联配置传输复用未重载的会话，重新配对后仍报「配对凭据被拒」 |
| [BUG-3146](bugs/BUG-3146-browser-ext-fullscreen-lookup-offline.md) | ✅ | ✅ | 浏览器扩展切全屏后查词连不上并误报 API 未开启 |
| [BUG-3145](bugs/BUG-3145-browser-ext-import-gate.md) | ✅ | ✅ | 浏览器扩展导入本地字幕后不显示，要拨一下 Fushi 字幕开关 |
| [BUG-3144](bugs/BUG-3144-browser-ext-floating-button.md) | ✅ | ✅ | 浏览器扩展悬浮按钮在非 YouTube 站点乱飞 |
| [BUG-3143](bugs/BUG-3143-browser-ext-fullscreen-subtitle.md) | ✅ | ✅ | 浏览器扩展全屏下字幕拖动贴底、把手点不着、切全屏后飞出屏幕 |
| [BUG-3142](bugs/BUG-3142-browser-ext-resize-relayout.md) | ✅ | ✅ | 浏览器扩展拖右下角改弹窗大小后词条不重排 |
| [BUG-3141](bugs/BUG-3141-browser-ext-favorite.md) | ✅ | ✅ | 浏览器扩展查词弹窗收藏按钮无反应 |
| [BUG-3140](bugs/BUG-3140-ext-min-downloads-any-label.md) | ✅ | ✅ | 扩展页最低下载量首档显示成「全部语言」 |
| [BUG-3139](bugs/BUG-3139-popup-columns-coarse-landscape.md) | ✅ | ✅ | 安卓横屏视频查词设最多三列也只出一列 |
| [BUG-3138](bugs/BUG-3138-asr-sheet-finished-locked.md) | ✅ | ✅ | 转录完成状态下选项锁死、加速按钮点了没反应 |
| [BUG-3137](bugs/BUG-3137-emby-probe-404-system-info.md) | ✅ | ✅ | 部分 Emby 服务器添加失败 404 System/Info/Public |
| [BUG-3133](bugs/BUG-3133-video-chrome-lost-after-shrink.md) | ✅ | ✅ | 删视频后列表缩短，收起的顶部工具区回不来 |
| [BUG-3132](bugs/BUG-3132-video-chrome-scrim-nested.md) | ✅ | ✅ | 视频库页滚动时内容透到顶栏与页签下面 |
| [BUG-3131](bugs/BUG-3131-mac-lookup-input-focus-loss.md) | 🚧 | 🚧 | macOS 查词页手动输入框查到词后退出输入框、清空后再触发（未复现） |
| [BUG-3105](bugs/BUG-3105-lyrics-vertical-sweep.md) | ✅ | ✅ | 歌词模式竖排不逐字推进、暂停或查词时当前句被纯色块盖住 |
| [BUG-3104](bugs/BUG-3104-graphic-subtitle-seek-mid-cue.md) | ✅ | ✅ | 往回跳到图形字幕一句中间时不显示，要等下一句 |
| [BUG-3103](bugs/BUG-3103-graphic-subtitle-restore-lost.md) | ✅ | ✅ | 选中图形字幕后重开视频被取消选中（库里残留文本 cue 时恢复分支丢掉图形轨） |
| [BUG-3102](bugs/BUG-3102-graphic-subtitle-extract-timeout.md) | ✅ | ✅ | 图形字幕整轨转文字抽轨按体积估总超时，慢盘上误杀仍在推进的 ffmpeg |
| [BUG-3101](bugs/BUG-3101-srt-book-delete-false-error.md) | ✅ | ✅ | 有声书书架条目删除总提示删除书籍失败 |
| [BUG-3100](bugs/BUG-3100-reader-first-page-uncounted.md) | ✅ | ✅ | 翻页后开始计时模式下打开时那一页不计字数 |
| [BUG-3099](bugs/BUG-3099-mihon-update-no-uninstall.md) | ✅ | ✅ | 扩展页「有更新」状态没有卸载按钮 |
| [BUG-3098](bugs/BUG-3098-audiobook-reimport-unique-uid.md) | ✅ | ✅ | 重复导入同一有声书包撞 SrtBooks UNIQUE uid |
| [BUG-3097](bugs/BUG-3097-feedback-shot-mid-transition.md) | ✅ | ✅ | 反馈自动截图截到页面转场中途的半透明叠画 |
| [BUG-3096](bugs/BUG-3096-popup-android-expand-blue-flash.md) | ✅ | ✅ | 安卓展开词典先闪一下蓝光 |
| [BUG-3095](bugs/BUG-3095-popup-zoom-columns-overflow.md) | ✅ | ✅ | 弹窗缩放后词典条目横向溢出 |
| [BUG-3094](bugs/BUG-3094-popup-pitch-tooltip-residue.md) | ✅ | ✅ | 视频查词弹窗词典名提示框残留关不掉 |
| [BUG-3093](bugs/BUG-3093-feedback-snackbar-transition-race.md) | ✅ | ✅ | 反馈提交测试在提交页退场动画中断言提示条数，CI 慢时数到两条 |
| [BUG-3092](bugs/BUG-3092-espeak-kana-only-symbols.md) | ✅ | ✅ | isKanaOnlyText 拒收〜…等读音常见符号、却放行 espeak-ng 读不了的・与小片假名扩展 |
| [BUG-3091](bugs/BUG-3091-linux-tts-real-engine-test-skip.md) | ✅ | ✅ | Linux 真引擎 TTS 测试只判 open_jtalk 在 PATH，缺辞书或声音时误红 |
| [BUG-3090](bugs/BUG-3090-source-open-folder-symlink-silent.md) | ✅ | ✅ | 来源「打开文件夹」：根目录是符号链接/联接点时被当文件选中，打不开时无提示 |
| [BUG-3089](bugs/BUG-3089-linux-external-open-before-handler.md) | ✅ | ✅ | Linux 二次启动参数在 Dart 处理器注册前到达被静默丢弃、首帧前 present 出黑窗 |
| [BUG-3088](bugs/BUG-3088-linux-tts-process-hang.md) | ✅ | ✅ | Linux 制卡 TTS 子进程卡住无上界、stdin EPIPE 跳过 espeak-ng 兜底 |
| [BUG-3087](bugs/BUG-3087-linux-second-launch-during-exit.md) | ✅ | ✅ | Linux 首实例退出途中二次启动：参数转交给将死进程、隐藏窗口被重新显示，文件丢失 |
| [BUG-3086](bugs/BUG-3086-video-word-sweep-grapheme-misalign.md) | ✅ | ✅ | 视频整句扫词：分词碎片劈开代理对/组合字符导致后续词首字下标整体错位 |
| [BUG-3085](bugs/BUG-3085-scrape-sweep-deferred-depends-on-page.md) | ✅ | ✅ | 补刮被挡下的请求只靠视频页忙到闲兑现，页面未挂载或在飞闸门时丢失 |
| [BUG-3084](bugs/BUG-3084-subtitle-anidb-movie-english-release.md) | 🚧 | 🚧 | AniDB 主源电影无 tmdb/imdb 时 OpenSubtitles 英文发布名被拒（核查别名是否带英文名） |
| [BUG-3083](bugs/BUG-3083-subtitle-backfill-global-default-hard-filter.md) | ✅ | ✅ | 补字幕在无作品语言证据时把全局默认内容语言当硬过滤，英语片的英文字幕被拒 |
| [BUG-3082](bugs/BUG-3082-subtitle-id-confirmed-edition-suffix.md) | ✅ | ✅ | OpenSubtitles 候选 id 已确认、发布名带 Extended Cut 等版本修饰时被判别作 |
| [BUG-3081](bugs/BUG-3081-settings-jank.md) | ✅ | ✅ | 设置页多处掉帧 |
| [BUG-3080](bugs/BUG-3080-subtitle-preview-overlap.md) | ✅ | ✅ | 字幕样式预览字号调大后主副字幕串行 |
| [BUG-3079](bugs/BUG-3079-online-hls-nonstandard-mime-split.md) | ✅ | ✅ | 在线视频源进度条被切成三四秒一段（HLS 播放列表被当普通列表逐分片播放） |
| [BUG-3078](bugs/BUG-3078-video-tab-visible.md) | ✅ | ✅ | 视频库导入动作挤窄页签条后选中项不可见 |
| [BUG-3077](bugs/BUG-3077-android-reader-system-bars-flutter347.md) | ✅ | ✅ | Android 阅读器顶部留白变大：Flutter 3.47 的 edgeToEdge 清掉沉浸标志，状态栏回来并计入正文顶部 inset |
| [BUG-3076](bugs/BUG-3076-audiobook-sheet-open-top.md) | ✅ | ✅ | 有声书面板打开时滚离顶部且底部进场过冲 |
| [BUG-3075](bugs/BUG-3075-floating-appbar-scrim-cuts-shadow.md) | ✅ | ✅ | M3E 悬浮顶栏的栏下沿遮罩盖住胶囊投影 |
| [BUG-3074](bugs/BUG-3074-bluray-menu-aacs-black.md) | ✅ | ✅ | 加密原盘进入原盘菜单纯黑（libbluray 找不到 libaacs） |
| [BUG-3073](bugs/BUG-3073-download-identity-locks-unreachable-provider.md) | ✅ | ✅ | 下载任务身份被当用户锁定：那家资料源连不上就永远providerUnavailable，不换任务里的TMDB id |
| [BUG-3072](bugs/BUG-3072-sweep-retry-storm.md) | ✅ | ✅ | 补刮批次自己的写入触发下一轮+临时失败清账，同一作品每分钟重刮十几次 |
| [BUG-3071](bugs/BUG-3071-stored-tmdb-tv-id-rescrape.md) | ✅ | ✅ | BUG-2828存量未修：重刮仍复用存成movie的TMDB tv id，リズと青い鳥仍是挪威电影 |
| [BUG-3070](bugs/BUG-3070-devconsole-bad-origin.md) | ✅ | ✅ | 反馈处理台网页登录一律 403 bad_origin |
| [BUG-3069](bugs/BUG-3069-subtitle-backfill-other-language.md) | ✅ | ✅ | 自动补字幕在原语言无候选时装上其它语言的字幕 |
| [BUG-3068](bugs/BUG-3068-subtitle-backfill-wrong-work.md) | ✅ | ✅ | 自动补字幕把重制版/TV集/无关剧集的字幕装到电影上 |
| [BUG-3067](bugs/BUG-3067-acquisition-quality-fallback-upscale.md) | ✅ | ✅ | AI video download quality fallback prefers upscales and DVD over the requested 1080p tier |
| [BUG-3066](bugs/BUG-3066-acquisition-ignores-original-language.md) | ✅ | ✅ | AI video download picks dubbed or hardsubbed releases when original language was requested |
| [BUG-3065](bugs/BUG-3065-acquisition-sibling-work-releases.md) | ✅ | ✅ | AI video download picks remake or sequel releases as the target work |
| [BUG-3064](bugs/BUG-3064-lookup-bottom-bar-scroll.md) | ✅ | ✅ | 移动端查词页往下滑底部栏不收起 |
| [BUG-3063](bugs/BUG-3063-collection-continue-btn-overflow.md) | ✅ | ✅ | 合集详情 hero「继续」按钮图标溢出左边缘、内边距不对称 |
| [BUG-3062](bugs/BUG-3062-video-chapter-markers-off-track.md) | ✅ | ✅ | 移动端视频章节刻度没落在进度条轨道上 |
| [BUG-3061](bugs/BUG-3061-ctx-remove-middle-sentence.md) | ✅ | ✅ | 制卡上下文无法删除中间的旁白句 |
| [BUG-3060](bugs/BUG-3060-apple-button-group-overflow.md) | ✅ | ✅ | Apple 设计下标准按钮组窄屏横向溢出（自定义主题 hero） |
| [BUG-3059](bugs/BUG-3059-fab-menu-keyboard-focus.md) | ✅ | ✅ | FushiFabMenu 键盘展开后焦点留在 FAB：首帧菜单项不在树里，后帧回调 requestFocus 落空 |
| [BUG-3058](bugs/BUG-3058-press-morph-deactivated-lookup.md) | ✅ | ✅ | FushiPressMorph 停用后仍响应按钮状态回调，在已停用元素上查 Theme 断言 |
| [BUG-3057](bugs/BUG-3057-vertical-slider-fills-width.md) | ✅ | ✅ | 竖直 FushiSlider（MD3）横向吃满父级宽度：Slider 在有界高度下撑满、旋转后成一大块 |
| [BUG-3056](bugs/BUG-3056-fushi-spring-no-snap.md) | ✅ | ✅ | FushiSpring 弹簧落定不吸附终值：浮动工具条停在离目标约 1e-3 处（亚像素偏移） |
| [BUG-3055](bugs/BUG-3055-glass-menu-over-webview.md) | ✅ | ✅ | 有声书歌词模式「⋯」菜单玻璃背景压在 WebView 上成灰块与白斑 |
| [BUG-3054](bugs/BUG-3054-search-capsule-symbol-icon.md) | ✅ | ✅ | 搜索框图标迁到 FushiIcons.search 后不再被认成搜索框：MD3 丢全胶囊、Apple 丢 36 高胶囊 |
| [BUG-3053](bugs/BUG-3053-theme-compact-preview-too-tall.md) | ✅ | ✅ | MD3 窄屏自定义主题吸顶预览超过视口三分之一（示意开关挤成三行） |
| [BUG-3052](bugs/BUG-3052-theme-role-picker-sheet-overflow.md) | ✅ | ✅ | 自定义主题角色选色 sheet 在矮窗口底部溢出、推荐色点不到 |
| [BUG-3051](bugs/BUG-3051-collection-menu-binding.md) | ✅ | ✅ | 合集详情非拖排网格和列表右键菜单绕过快捷键绑定 |
| [BUG-3050](bugs/BUG-3050-reader-selection-toolbar-grip-overlap.md) | ✅ | ✅ | 竖排选择操作条遮挡选择球，视口边缘手柄难以抓取 |
| [BUG-3049](bugs/BUG-3049-reader-selection-overlay-lifecycle.md) | ✅ | ✅ | 阅读器选中时打开导航、插图、统计或有声书，选择控件残留在覆盖页面上 |
| [BUG-3048](bugs/BUG-3048-reader-selection-persists-across-page-turn.md) | ✅ | ✅ | 移动端划词后翻页，选择高亮与两端手柄留在新页面上 |
| [BUG-3047](bugs/BUG-3047-reader-selection-drag-gap-freeze.md) | ✅ | ✅ | 移动端 EPUB 拖选/拖手柄落到字缝·行尾·行距·段间空白就卡住 |
| [BUG-3046](bugs/BUG-3046-reader-selection-handle-covers-glyph.md) | 🚧 | 🚧 | 页边缘选择手柄避让回归：触控盒和选择球遮挡选中字 |
| [BUG-3045](bugs/BUG-3045-asr-truncated-audio-finished.md) | ✅ | ✅ | ASR 转录把解不完的音频当文件末尾，残卷标成完成 |
| [BUG-3044](bugs/BUG-3044-video-cover-black-frame.md) | ✅ | ✅ | 视频自动抽帧封面落在黑场，首页「继续」卡显示纯黑块 |
| [BUG-3042](bugs/BUG-3042-library-blur-scroll-jank.md) | ✅ | ✅ | 游戏库/视频库滚动掉帧：卡片封面背景渲染期实时模糊 |
| [BUG-3041](bugs/BUG-3041-manga-page-full-decode-per-request.md) | ✅ | ✅ | 漫画阅读器每次页图请求都整张解码取宽高，大图页拖慢阅读与查词 |
| [BUG-3040](bugs/BUG-3040-reader-shortcut-hint-raw-token.md) | ✅ | ✅ | 阅读器工具栏/溢出菜单快捷键提示显示原始键名 Ctrl+KeyF，触屏也显示 |
| [BUG-3039](bugs/BUG-3039-md3-large-app-bar-title.md) | ✅ | ✅ | MD3 大标题顶栏展开态被主题钉成 titleLarge 小字（设置页标题上方大片空白） |
| [BUG-3038](bugs/BUG-3038-md3-settings-search-capsule.md) | ✅ | ✅ | MD3 设置页搜索栏被压成 12 圆角方框（胶囊判据认不出包了 Padding 的放大镜） |
| [BUG-3037](bugs/BUG-3037-shared-animated-size-zero-duration.md) | ✅ | ✅ | 共享尺寸动画在减弱动态效果下布局重入且切换偏好可能丢子树状态 |
| [BUG-3035](bugs/BUG-3035-destructive-confirm-footer.md) | ✅ | ✅ | 通用删除确认框勾选披露后动作区滚出矮窗口 |
| [BUG-3034](bugs/BUG-3034-home-first-load-slow.md) | ✅ | ✅ | 首页首屏加载慢：合集成员表全表物化 + 串行读 |
| [BUG-3033](bugs/BUG-3033-pending-ai-outcome-scroll.md) | ✅ | ✅ | AI识别长结论在待确认清空或刷新时溢出 |
| [BUG-3032](bugs/BUG-3032-control-layout-chip-overflow.md) | ✅ | ✅ | 阅读器按钮布局编辑器长文案胶囊撑破窄槽 |
| [BUG-3031](bugs/BUG-3031-manual-download-reduced-motion.md) | ✅ | ✅ | 手动下载切换输入时零时长尺寸动画在布局中触发重入 |
| [BUG-3029](bugs/BUG-3029-settings-search-reveal-floating-header.md) | ✅ | ✅ | 设置搜索跳转定位被浮动页头首帧后让位推偏、高亮被重建拆掉 |
| [BUG-3028](bugs/BUG-3028-delete-confirm-footer-scrolls.md) | ✅ | ✅ | 删除确认框的「删除」按钮在矮窗口里被滚出可视区 |
| [BUG-3027](bugs/BUG-3027-indexedstack-keyboard-scroll-hidden-pane.md) | ✅ | ✅ | 键盘翻页滚到 IndexedStack 隐藏子区（Flutter 3.47 IndexedStack 不再包 Visibility） |
| [BUG-3026](bugs/BUG-3026-gal-capture-empty-state-overflow.md) | ✅ | ✅ | 采集设置线程栏 M3E 空态在 1400x900 窗口溢出 |
| [BUG-3025](bugs/BUG-3025-manga-settings-zero-duration-animated-size.md) | ✅ | ✅ | 漫画阅读设置面板减弱动效下切换作用域断言 RenderAnimatedSize |
| [BUG-3024](bugs/BUG-3024-settings-reset-narrow-row.md) | ✅ | ✅ | 设置恢复默认按钮挤压窄面板标题导致溢出 |
| [BUG-3023](bugs/BUG-3023-audio-missing-notice-squeezed.md) | ✅ | ✅ | 音频来源弹窗：丢失文件提示把说明挤成一列字、重新选择按钮被推出视口 |
| [BUG-3022](bugs/BUG-3022-ocr-settings-zero-duration-animated-size.md) | ✅ | ✅ | 漫画 OCR 设置在减弱动态效果下 AnimatedSize 零时长断言 |
| [BUG-3021](bugs/BUG-3021-tag-picker-video-counter.md) | ✅ | ✅ | 统一标签面板对视频批量操作仍显示本书 |
| [BUG-3020](bugs/BUG-3020-placeholder-short-viewport.md) | ✅ | ✅ | 紧凑错误状态图标与说明高度超过可用视口 |
| [BUG-3019](bugs/BUG-3019-settings-stepper-touch-width.md) | ✅ | ✅ | 设置步进器迁移后声明宽度少算触控区导致标题挤压 |
| [BUG-3018](bugs/BUG-3018-smoke-navigation-destinations.md) | ✅ | ✅ | 桌面 smoke 把侧栏菜单图标算成首个导航目的地 |
| [BUG-3015](bugs/BUG-3015-reorder-feedback-entrance-replay.md) | ✅ | ✅ | 开页进场期间拖动列表行时反馈副本重新变透明 |
| [BUG-3014](bugs/BUG-3014-isolated-startup-legacy-support-migration.md) | ✅ | ✅ | 隔离集成测试启动仍可能迁移用户真实支持目录 |
| [BUG-3013](bugs/BUG-3013-dictionary-popup-route-residue.md) | ✅ | ✅ | 首页查词浮层跨不透明路由持续残留 |
| [BUG-3012](bugs/BUG-3012-apple-empty-tooltip-bubble.md) | ✅ | ✅ | 共享Tooltip在Apple分支把空消息变成可显示的空玻璃气泡 |
| [BUG-3011](bugs/BUG-3011-horizontal-filter-mouse-drag.md) | ✅ | ✅ | 新增横向筛选与导航区未启用桌面鼠标拖动 |
| [BUG-3010](bugs/BUG-3010-tag-reorder-scaled-handle.md) | ✅ | ✅ | 标签管理重排使用SDK浮层导致非默认界面缩放下拖拽错位 |
| [BUG-3009](bugs/BUG-3009-raw-component-guard-empty-scan.md) | ✅ | ✅ | 组件棘轮守卫路径替换空串导致零文件扫描并静默通过 |
| [BUG-3008](bugs/BUG-3008-reader-settings-live-theme.md) | ✅ | ✅ | 阅读设置侧栏保持打开切换主题后仍显示旧颜色 |
| [BUG-3007](bugs/BUG-3007-jimaku-archive-language.md) | ✅ | ✅ | Jimaku 混合语言字幕包忽略请求语言与批量语言偏好 |
| [BUG-3006](bugs/BUG-3006-jimaku-single-archive-episode.md) | ✅ | ✅ | Jimaku 单文件字幕包忽略明确集号冲突，给其他集安装错误字幕 |
| [BUG-3005](bugs/BUG-3005-nav-more-spring-range.md) | ✅ | ✅ | 导航底栏更多菜单弹簧过冲导致打开时断言 |
| [BUG-3003](bugs/BUG-3003-windows-media-hot-restart.md) | ✅ | ✅ | Windows 视频页热重启调用已销毁的 Dart 回调导致原生崩溃 |
| [BUG-3002](bugs/BUG-3002-popup-document-reload-blank.md) | ✅ | ✅ | 视频查词弹窗文档重载后保留旧渲染账本导致内容空白 |
| [BUG-3001](bugs/BUG-3001-reader-live-hooks-cleared.md) | ✅ | ✅ | 阅读器按钮布局等实时设置在切卷/叠开阅读器后改了不生效，须退出重进 |
| [BUG-3000](bugs/BUG-3000-jimaku-key-not-found.md) | ✅ | ✅ | Jimaku 字幕搜索：已填 key 仍报未填、取文件失败被显示成找不到字幕 |
| [BUG-2999](bugs/BUG-2999-video-cover-online-search.md) | ✅ | ✅ | 视频设置封面只能选本地文件，在线搜索封面入口丢失 |
| [BUG-2998](bugs/BUG-2998-popup-dictionary-disclosure-reflow.md) | ✅ | ✅ | 查词同词条展开收起辞典后不按当前空间重新分列 |
| [BUG-2997](bugs/BUG-2997-lookup-hidden-dict-empty-popup.md) | ✅ | ✅ | 查词只命中已隐藏词典时弹窗画页面自己的 emoji「未找到」并铺满最大尺寸 |
| [BUG-2996](bugs/BUG-2996-pending-mines-load-error-skeleton.md) | ✅ | ✅ | 待发卡片页首次读表失败时骨架屏永不结束且无重试 |
| [BUG-2995](bugs/BUG-2995-yomitan-nested-root-empty-zip.md) | ✅ | ✅ | 整合包父目录与嵌套 Yomitan 根同时存在时子词典被重打包为空 |
| [BUG-2994](bugs/BUG-2994-import-dialog-busy-dismiss.md) | ✅ | ✅ | 漫画/视频导入进行中对话框可被返回键/点遮罩关闭 |
| [BUG-2993](bugs/BUG-2993-download-menu-stale-index.md) | ✅ | ✅ | 下载任务菜单实时刷新后旧「删除」被重映射成「补对齐」 |
| [BUG-2992](bugs/BUG-2992-lyrics-more-settings-tab.md) | ✅ | ✅ | 歌词更多设置入口被上次标签页记忆覆盖 |
| [BUG-2991](bugs/BUG-2991-navigation-semantics-tap.md) | ✅ | ✅ | 自适应导航按钮未提供读屏激活动作 |
| [BUG-2990](bugs/BUG-2990-audiobook-mini-follow-action.md) | ✅ | ✅ | MD3 迷你播放条缺失跟随音频入口 |
| [BUG-2989](bugs/BUG-2989-reader-panel-session-lifetime.md) | ✅ | ✅ | 阅读器设置面板换侧及宽窄切换销毁会话 |
| [BUG-2988](bugs/BUG-2988-custom-theme-preview-consistency.md) | ✅ | ✅ | 自定义主题色卡及编辑预览与实际应用配色不一致 |
| [BUG-2987](bugs/BUG-2987-custom-theme-system-accent-notify.md) | ✅ | ✅ | 自定义主题跟随系统强调色后不通知界面 |
| [BUG-2986](bugs/BUG-2986-md3-search-autofocus.md) | ✅ | ✅ | MD3 默认尺寸搜索框忽略自动聚焦 |
| [BUG-2985](bugs/BUG-2985-apple-search-leading-action.md) | ✅ | ✅ | Apple 搜索框丢弃显式前缀操作按钮 |
| [BUG-2984](bugs/BUG-2984-apple-menu-route-order.md) | ✅ | ✅ | Apple 菜单回调打开的新路由被随后关闭 |
| [BUG-2983](bugs/BUG-2983-ext-popup-empty-glass-first.md) | ✅ | ✅ | 浏览器扩展查词先露空毛玻璃底板、内容晚到 |
| [BUG-2982](bugs/BUG-2982-style-redesign-contracts.md) | ✅ | ✅ | 漫画章节列表以下载状态作身份导致重复 sibling key |
| [BUG-2981](bugs/BUG-2981-settings-search-local-width.md) | ✅ | ✅ | 设置搜索回车使用全窗宽度导致窄内容区无法打开结果 |
| [BUG-2980](bugs/BUG-2980-scroll-away-first-drag.md) | ✅ | ✅ | 悬浮页头从顶部连续拖动越过阈值仍不收起 |
| [BUG-2979](bugs/BUG-2979-video-moved-file-duplicate-row.md) | ✅ | ✅ | 视频文件搬家后重扫来源再建一行致分集重复 |
| [BUG-2978](bugs/BUG-2978-collection-episode-local-remote-duplicate.md) | ✅ | ✅ | 视频作品详情页同一集本地与远端成员各出一张卡 |
| [BUG-2977](bugs/BUG-2977-floating-title-capsule-clipped.md) | ✅ | ✅ | M3E 浮动页头标题胶囊下半截被裁、返回圆底部被切 |
| [BUG-2976](bugs/BUG-2976-home-tab-switch-jank.md) | ✅ | ✅ | 切到视频首页与回到 app 首页卡顿 |
| [BUG-2975](bugs/BUG-2975-floating-chrome-scroll-bounce.md) | ✅ | ✅ | 视频库滚轮上下滚动回弹滚不动 |
| [BUG-2974](bugs/BUG-2974-collection-picker-cross-domain.md) | ✅ | ✅ | 书的加入合集列表里出现视频合集（合集未按媒体库隔离） |
| [BUG-2973](bugs/BUG-2973-text-field-vertical-center.md) | ✅ | ✅ | 输入框文字垂直不居中（自定义主题页 AI 输入框与名称框） |
| [BUG-2972](bugs/BUG-2972-lyrics-highlight-color.md) | ✅ | ✅ | 歌词模式高亮颜色无法修改 |
| [BUG-2971](bugs/BUG-2971-subtitle-blur-respect-ass-off.md) | 🚧 | ✅ | 视频字幕遮蔽模糊在关闭尊重ASS样式时不生效 |
| [BUG-2970](bugs/BUG-2970-emby-short-query-search.md) | ✅ | ✅ | Emby 媒体服务器搜索少于四个字搜不到 |
| [BUG-2969](bugs/BUG-2969-collection-member-menu-mismatch.md) | ✅ | ✅ | 合集详情页成员右键菜单与书架不一致且没有标签 |
| [BUG-2968](bugs/BUG-2968-tag-filter-hides-collection-members.md) | ✅ | ✅ | 标签筛选时合集内打了标签的书找不到 |
| [BUG-2967](bugs/BUG-2967-android-first-lookup-after-idle-anki-main-thread.md) | ✅ | ✅ | Android 空闲后首次查词卡顿：AnkiDroid 制卡态探测在主线程冷启动 AnkiDroid |
| [BUG-2966](bugs/BUG-2966-home-ja-untranslated.md) | ✅ | ✅ | 日文 UI 首页 Daily Goal / Set Goal / Nothing to continue yet 漏翻译 |
| [BUG-2965](bugs/BUG-2965-movie-pack-numbered-files-become-extras.md) | ✅ | ✅ | 剧场版合集包Movie 01…25被误判带集号，只入库一部其余进Extras |
| [BUG-2964](bugs/BUG-2964-hdr-passthrough-top-line.md) | ✅ | ✅ | HDR 直通全屏顶部一条主题色横线 + 底色叠加到视频上 |
| [BUG-2963](bugs/BUG-2963-ai-acquire-anime-movie-category-movie.md) | ✅ | ✅ | 全部哆啦A梦剧场版被解析成category=movie，作品搜索只剩TMDB直接失败 |
| [BUG-2962](bugs/BUG-2962-mal-unreachable-every-request-full-retries.md) | ✅ | ✅ | Jikan停摆时每条MAL请求都吃满3次超时，整套下载核对卡一两个小时 |
| [BUG-2961](bugs/BUG-2961-audiobook-background-desync-and-stall.md) | ✅ | ✅ | 后台挂有声书：切回来高亮/视口与音频不同步，挂久了音频断掉且点不起来 |
| [BUG-2960](bugs/BUG-2960-franchise-web-fallback-anchor-title.md) | ✅ | ✅ | 整套下载资料源不可用时联网补全拿单部剧场版标题搜维基列不出系列 |
| [BUG-2959](bugs/BUG-2959-server-port-conflict-masked.md) | ✅ | ✅ | 服务端端口被占时只报drift Bad state No element |
| [BUG-2958](bugs/BUG-2958-ai-acquire-alt-version-details.md) | ✅ | ✅ | AI下视频备选版本chip缺做种来源集数编码 |
| [BUG-2957](bugs/BUG-2957-android-liquid-glass-bar.md) | ✅ | ✅ | Android 设计系统 Apple（液态玻璃）底栏渲染成灰色矩形 |
| [BUG-2956](bugs/BUG-2956-game-stream-rejection-shown-as-outdated.md) | ✅ | ✅ | 串流主机拒绝原因一律显示成主机版本过旧 |
| [BUG-2955](bugs/BUG-2955-game-stream-library-lost-after-restart.md) | ✅ | ✅ | 主机重启互联服务后串流显示主机版本过旧并且离开报未能通知主机 |
| [BUG-2954](bugs/BUG-2954-game-stream-call-audio-channel.md) | ✅ | ✅ | 串流音频走通话通道而不是媒体通道 |
| [BUG-2953](bugs/BUG-2953-video-context-menu-behind-popup.md) | ✅ | ✅ | 视频页右键菜单被查词弹窗遮挡 |
| [BUG-2952](bugs/BUG-2952-dict-import-native-crash.md) | ✅ | ✅ | 词典导入导致 native 崩溃（磁盘写满 SIGBUS / 汉字词典 / 整合包） |
| [BUG-2951](bugs/BUG-2951-hdr-subtitle-white.md) | ✅ | ✅ | HDR直通下字幕比画面白更亮颜色发怪 |
| [BUG-2950](bugs/BUG-2950-torrent-fakeip-udp.md) | ✅ | ✅ | 内置 torrent 在 Clash TUN fake-ip 下 DHT 零节点、UDP tracker 不通，任务永远 0 peer 且无任何提示 |
| [BUG-2949](bugs/BUG-2949-download-delete-slow.md) | ✅ | ✅ | 下载任务删除文件极慢 |
| [BUG-2948](bugs/BUG-2948-macos-shortcut-key-identity.md) | ✅ | ✅ | macOS 上 Shift+符号键与系统保留默认键导致快捷键无法识别 |
| [BUG-2947](bugs/BUG-2947-mobile-ffmpeg-kit-av1-hwaccel-only.md) | ✅ | ✅ | 移动端 AV1 视频制卡截帧/动图失败：ffmpeg-kit 缺 libdav1d |
| [BUG-2946](bugs/BUG-2946-youtube-watchpage-spof.md) | ✅ | ✅ | YouTube 制卡/播放：watch 页被降级时 5 个 client 全部报「视频不可用」 |
| [BUG-2945](bugs/BUG-2945-host-delete-book-no-tombstone.md) | ✅ | ✅ | 互联「从所有设备删除」对书/有声书不生效：host 删除不写墓碑 |
| [BUG-2944](bugs/BUG-2944-interconnect-download-progress-jank.md) | ✅ | ✅ | 下载互联书时 iOS 掉帧：进度回报每次整页重建书架/媒体库 |
| [BUG-2943](bugs/BUG-2943-reader-lock-inset-page-hint.md) | ✅ | ✅ | 阅读器 inset 往返重锚丢失原字符锚 |
| [BUG-2942](bugs/BUG-2942-collection-delete-orphans-subscriptions.md) | ✅ | ✅ | 删除合集后下载订阅仍启用并继续下载；任务页无法整组删除 |
| [BUG-2941](bugs/BUG-2941-download-collection-sync-order.md) | ✅ | ✅ | 下载合集选集乱序：同步平手取远端冲掉按集号排序 |
| [BUG-2940](bugs/BUG-2940-synced-clip-silent-audio.md) | ✅ | ✅ | 同步片段导出放过 0 音频包的 webm（#1951） |
| [BUG-2939](bugs/BUG-2939-mobile-libmpv-no-muxer.md) | ✅ | ✅ | Android/iOS/macOS 随包 libmpv 无 muxer，dump-cache 恒失败（#1953） |
| [BUG-2938](bugs/BUG-2938-desktop-ffmpeg-filters-probe-stdout.md) | ✅ | ✅ | 桌面端片段导出滤镜探测丢 stdout，硬字幕恒不烧 |
| [BUG-2937](bugs/BUG-2937-franchise-walk-batched.md) | ✅ | ✅ | AI下视频整套：系列查不完时按预算截断交半张清单·应分批续查到走完 |
| [BUG-2936](bugs/BUG-2936-franchise-movies-silent-truncation.md) | ✅ | ✅ | AI下视频「全部哆啦A梦大电影」MAL系列遍历静默截断丢新剧场版·失败时静默降级成下单部TV·短片混进剧场版 |
| [BUG-2935](bugs/BUG-2935-mal-franchise-silent-truncation.md) | ✅ | ✅ | 「整套下载」MAL 关联链走到上限静默截断，哆啦A梦等长寿系列可能漏收作品 |
| [BUG-2934](bugs/BUG-2934-coreaudio-release-date-hidden.md) | ✅ | ✅ | CoreAudio 发现页把纸书初版日期当有声书日期展示 |
| [BUG-2933](bugs/BUG-2933-ai-acquire-which-is-best.md) | ✅ | ✅ | AI下视频问「哪个最好」被判没听懂（意图缺候选上下文） |
| [BUG-2932](bugs/BUG-2932-cmvs-voice-sfx-paired-as-voice.md) | ✅ | ✅ | CMVS 语音只走通用 PCM：点击音效被配成台词语音、真实语音丢失 |
| [BUG-2931](bugs/BUG-2931-catsystem2-2016-voice-sites.md) | ✅ | ✅ | CatSystem2 2016 版语音站点因编译形态不同而全部未解析 |
| [BUG-2930](bugs/BUG-2930-catsystem2-bootmenu-launcher-handoff.md) | ✅ | ✅ | CatSystem2 体验版启动器（WCBOOTMENU）被当成游戏，data\cs2.exe 不被跟随 |
| [BUG-2929](bugs/BUG-2929-linebreak-strict-pushes-char.md) | ✅ | ✅ | 正文 line-break strict 让「たった」「コート」把前一个字推到下一列 |
| [BUG-2928](bugs/BUG-2928-vn-ruby-small-kana-skip.md) | ✅ | ✅ | 有声书 VN 模式跳过三段正文：ruby 並字读音让 cue 匹配越过中间句子 |
| [BUG-2927](bugs/BUG-2927-kogado-hy-row-split.md) | ✅ | ✅ | Symphonic Rain（工画堂 Hy 引擎）一句台词按画面行被拆成多条 |
| [BUG-2926](bugs/BUG-2926-leaderboard-sync-timeout-local-network.md) | ✅ | ✅ | 排行榜后台同步 GET /v1/me 30 秒超时（本机网络间歇丢新 TCP 连接） |
| [BUG-2925](bugs/BUG-2925-android-video-exit-system-bars.md) | ✅ | ✅ | Android 视频退出后沉浸模式残留，启动状态栏被隐藏 |
| [BUG-2924](bugs/BUG-2924-sync-compare-dict-local-presence.md) | ✅ | ✅ | 同步对比词典行不显示本地是否存在 |
| [BUG-2923](bugs/BUG-2923-kiku-release-template-probe.md) | ✅ | ✅ | Kiku 发布模板预渲染字段导致同步视频兼容探测误判 |
| [BUG-2922](bugs/BUG-2922-gal-mine-card-flicker.md) | ✅ | ✅ | 游戏内查词卡点制卡时卡片消失一下 |
| [BUG-2921](bugs/BUG-2921-gal-nested-card-root-jump.md) | ✅ | ✅ | 游戏内查词卡嵌套查词时根卡跳位、子卡标题被裁 |
| [BUG-2920](bugs/BUG-2920-shelf-read-status-filter-reset.md) | ✅ | ✅ | 书架阅读状态筛选每次打开软件都重置 |
| [BUG-2919](bugs/BUG-2919-reader-longpress-steals-swipe.md) | ✅ | ✅ | 阅读器长按选择太容易触发，慢滑翻页被抢成选区 |
| [BUG-2918](bugs/BUG-2918-dashboard-continue-shows-completed-book.md) | ✅ | ✅ | 首页继续面板仍显示已读完的书 |
| [BUG-2917](bugs/BUG-2917-vn-audio-highlight-ruby-gap.md) | ✅ | ✅ | 视觉小说模式有声书逐句高亮在注音字处断开 |
| [BUG-2916](bugs/BUG-2916-ios-reader-open-codec-oom-crash.md) | ✅ | ✅ | iOS 打开/阅读书时主线程 CFAutorelease(NULL) 崩溃（解码超大方法调用字符串失败） |
| [BUG-2915](bugs/BUG-2915-ios-video-connect-chunked-crash.md) | ✅ | ✅ | iOS 播放 WebDAV/Emby 等 https 视频必崩：本地中继对 CONNECT 回了 transfer-encoding: chunked |
| [BUG-2914](bugs/BUG-2914-ios-scene-super-crash.md) | ✅ | ✅ | iOS 2.9.0 crashes on launch: SceneDelegate calls super for a scene callback FlutterSceneDelegate does not implement |
| [BUG-2913](bugs/BUG-2913-fullscreen-episode-list-switch-exit.md) | ✅ | ✅ | 全屏下从剧集列表换集会退出原生全屏 |
| [BUG-2912](bugs/BUG-2912-manga-settings-sheet-clipped.md) | ✅ | ✅ | 漫画阅读设置侧栏显示不全 |
| [BUG-2911](bugs/BUG-2911-ios-landscape-ball-edge.md) | ✅ | ✅ | iOS 横屏应用内悬浮球不吸附屏幕侧边 |
| [BUG-2910](bugs/BUG-2910-aacs-relay-orphan-readers.md) | ✅ | ✅ | AACS 解密中继：客户端放弃的 Range 请求继续读盘到文件尾，光驱被抢读导致只能播开头 |
| [BUG-2909](bugs/BUG-2909-game-stream-wgc-lock-order.md) | ✅ | ✅ | 游戏串流停止时主线程 join 捕获线程死锁（WGC 设备锁与 frame_mutex_ 锁序反转） |
| [BUG-2908](bugs/BUG-2908-manga-zoom-reset.md) | ✅ | ✅ | 漫画缩小后无法回到正常比例 |
| [BUG-2907](bugs/BUG-2907-sentence-audio-punct-ownership.md) | ✅ | ✅ | 有声书当前句高亮不含句末标点与句首括号 |
| [BUG-2906](bugs/BUG-2906-system-ocr-model-setup.md) | ✅ | ✅ | 系统 OCR 模型未就绪时只弹提示、没有配置入口 |
| [BUG-2905](bugs/BUG-2905-vn-paragraph-split.md) | ✅ | ✅ | VN 模式同一段落被切成两屏（悬挂标点 / 切点禁则） |
| [BUG-2904](bugs/BUG-2904-library-continue-hero-uid.md) | ✅ | ✅ | 书架「继续阅读」不随最近阅读更新 |
| [BUG-2903](bugs/BUG-2903-continuous-scroll-progress-stall.md) | ✅ | ✅ | 滚动模式往下滚会卡在某处停一会 |
| [BUG-2902](bugs/BUG-2902-manga-ocr-missed-text.md) | ✅ | ✅ | 漫画本地 OCR 漏识别：稀疏装饰标题整块没检出、斜体并排两列丢一列 |
| [BUG-2901](bugs/BUG-2901-screen-ocr-one-shot-selection.md) | ✅ | ✅ | 截屏识字选取层一次性：查一个词就销毁，下个词要重新截屏重新授权 |
| [BUG-2900](bugs/BUG-2900-external-lookup-mine-empty-sentence.md) | ✅ | ✅ | 外部查词窗制卡句子字段为空 |
| [BUG-2899](bugs/BUG-2899-external-lookup-loses-source-line.md) | ✅ | ✅ | 外部查词窗（截屏识字/悬浮字幕点字）原句条只剩切出的词，整行上下文丢失 |
| [BUG-2898](bugs/BUG-2898-catsystem2-2016-lookup-layout.md) | ✅ | ✅ | CatSystem2 2016 版内嵌查词从不安装（result=3，「定向渲染」代码布局未识别） |
| [BUG-2897](bugs/BUG-2897-luna-ellipsis-line-artifact.md) | ✅ | ✅ | 省略号台词被 Luna 伪影过滤器当逐字双写丢弃 |
| [BUG-2896](bugs/BUG-2896-catsystem2-voice-reread-republished.md) | ✅ | ✅ | CatSystem2 2016 版同一次播放的二次读取被当成新语音重复发布 |
| [BUG-2893](bugs/BUG-2893-kirikiri-kag-page-swap-anchor.md) | ✅ | ✅ | KiriKiri KAG 换页 backlay+trans 后查词锚点失效 |
| [BUG-2892](bugs/BUG-2892-sgre-typewriter-prefix-lines.md) | ✅ | ✅ | SGRE 打字机逐字显示的半句被当成独立台词 |
| [BUG-2891](bugs/BUG-2891-x64-locale-claimed-applied.md) | ✅ | ✅ | 64位游戏转区落空仍报已转日文区 |
| [BUG-2890](bugs/BUG-2890-launch-window-binding-dead-dialog.md) | ✅ | ✅ | 启动会话绑定启动设置对话框后永不改绑主窗口 |
| [BUG-2889](bugs/BUG-2889-overlay-touch-activation.md) | ✅ | ✅ | 悬浮划词条与工具条被触摸点按抢走游戏前台 |
| [BUG-2888](bugs/BUG-2888-kirikiri-silent-stop-voice-paired.md) | ✅ | ✅ | KiriKiri 掐断用的静音语音被配给下一句旁白 |
| [BUG-2887](bugs/BUG-2887-kirikiri2-tcwf-voice.md) | ✅ | ✅ | KiriKiri2 TCWF 语音（TSS 解码插件取流）整局抓不到，全部降级 loopback |
| [BUG-2886](bugs/BUG-2886-lookup-parked-window-on-screen.md) | ✅ | ✅ | 显示拓扑变化后，离屏停放的查词覆盖窗落进屏幕右上角吞点击 |
| [BUG-2885](bugs/BUG-2885-kirikiri-nvl-page-lookup.md) | ✅ | ✅ | KiriKiri NVL 版式整页累积，游戏内点字查词恒被注册表拒绝 |
| [BUG-2884](bugs/BUG-2884-manga-cross-chapter-stale-doc.md) | ✅ | ✅ | 漫画跨章翻页后正文仍是旧章 |
| [BUG-2878](bugs/BUG-2878-manga-lens-char-offset.md) | ✅ | ✅ | 漫画 Lens OCR 逐字命中区相对原图字形漂移（竖排高亮压前字、切后字） |
| [BUG-2877](bugs/BUG-2877-popup-touchmove-blocks-scroll.md) | ✅ | ✅ | 查词弹窗常驻非 passive touchmove 让词典滑动卡顿 |
| [BUG-2875](bugs/BUG-2875-manga-zoomed-swipe-dead.md) | ✅ | ✅ | 漫画放大态（含捏合残留 101%~105%）左右滑永远翻不了页 |
| [BUG-2874](bugs/BUG-2874-manga-topbar-chip-overlap.md) | ✅ | ✅ | 漫画顶栏窄屏翻页方向按钮压住页码胶囊 |
| [BUG-2871](bugs/BUG-2871-macos-popup-white-scrollbar-gutter.md) | ✅ | ✅ | macOS 查词浮层右侧出现白色竖条（WKWebView 透明背景只透了一半） |
| [BUG-2870](bugs/BUG-2870-leaderboard-hoshi-incomplete.md) | ✅ | ✅ | 排行榜书架漏书：Hoshi 导入的读完书没标读完 + 多 Profile 时无记录的书被丢 |
| [BUG-2869](bugs/BUG-2869-synced-clip-non-lapis-template.md) | ✅ | ✅ | 视频片段制卡写进不原样渲染图片字段的模板（Kiku）后动图和音频都不显示 |
| [BUG-2868](bugs/BUG-2868-pixiv-dict-link-overlay.md) | ✅ | ✅ | app 外查词窗（含 galgame 内嵌卡）点词典外链没反应 |
| [BUG-2867](bugs/BUG-2867-hidpi-wheel-not-smooth.md) | ✅ | ✅ | 高 DPI 下鼠标滚轮补间从不生效：粗细判据按逻辑像素 |
| [BUG-2866](bugs/BUG-2866-smb-unc-video-open.md) | ✅ | ✅ | Windows 上 SMB/NAS 共享（UNC 路径）里的视频打不开 |
| [BUG-2865](bugs/BUG-2865-macos-embedded-torrent-engine-missing.md) | ✅ | ✅ | macOS 下载的内置 torrent 引擎不可用 |
| [BUG-2864](bugs/BUG-2864-gal-lookup-cursor-flicker.md) | ✅ | ✅ | galgame 内嵌查词卡上光标在系统指针与游戏自定义指针之间来回闪 |
| [BUG-2863](bugs/BUG-2863-ios-video-delete-keeps-picker-copy.md) | ✅ | ✅ | iPad 删除视频后仍占用储存（选择器副本未回收） |
| [BUG-2861](bugs/BUG-2861-mac-video-washed-out.md) | ✅ | ✅ | macOS 视频画面发灰 |
| [BUG-2859](bugs/BUG-2859-lookup-bridge-reply-dropped.md) | ✅ | ✅ | 查词卡路由作废后丢弃晚到的 bridge 应答，该词条整个会话无法制卡 |
| [BUG-2858](bugs/BUG-2858-gal-thread-history-order.md) | ✅ | ✅ | 选定线程后的历史回捞与轮询抢先后，当前台词变成旧句 |
| [BUG-2857](bugs/BUG-2857-artemis-hover-tooltip-joins-line.md) | ✅ | ✅ | Artemis hover tooltip text is appended to the current line |
| [BUG-2856](bugs/BUG-2856-artemis-touch-tap-ignored.md) | ✅ | ✅ | Artemis 触屏点按：引擎不认触摸提升的单击，游戏内点字查词与推进都不响应 |
| [BUG-2855](bugs/BUG-2855-update-prerelease-r2-candidate-always-404.md) | ✅ | ✅ | 预发布自动更新每次先撞 fushi.moe 404 再换 GitHub |
| [BUG-2854](bugs/BUG-2854-ai-acquire-latin-aliases.md) | ✅ | ✅ | AI 下视频只用搜索列表项身份搜资源，漏掉详情里的罗马字/英文名致 Nyaa 0 条 |
| [BUG-2853](bugs/BUG-2853-en-yomitan-redirect-phrase.md) | ✅ | ✅ | 英语短语（instead of / in fact / brush off）命中词典重定向记录后不跟随，弹窗只剩单词 |
| [BUG-2852](bugs/BUG-2852-popup-visible-viewport-helper-overwritten.md) | ✅ | ✅ | 查词弹窗悬停按钮报 __fushiVisibleViewportHeight is not a function |
| [BUG-2851](bugs/BUG-2851-leaderboard-401-test-fixed-rounds.md) | ✅ | ✅ | 排行榜「账户已在别处删除」用例按固定轮数等真 IO，CI 忙时偶发红 |
| [BUG-2850](bugs/BUG-2850-ci-pdfium-hook-download.md) | ✅ | ✅ | CI 构建期实时从 GitHub 下载 PDFium（pdfium_dart 构建钩子），下载一抖 develop 的 Windows / macOS / Android 发布同时红 |
| [BUG-2849](bugs/BUG-2849-aacs-playback-input.md) | ✅ | ✅ | AACS 蓝光原盘缺少解密读取链路 |
| [BUG-2848](bugs/BUG-2848-emby-client-whitelist-403.md) | ✅ | ✅ | Emby 公益服按 Client 白名单回 403 被报成连不上 |
| [BUG-2847](bugs/BUG-2847-floating-ball-english-word.md) | ✅ | ✅ | 悬浮球查词取词未适配英语 |
| [BUG-2846](bugs/BUG-2846-floating-ball-video-fullscreen.md) | ✅ | ✅ | 视频全屏时悬浮球退回其它页面按钮 |
| [BUG-2845](bugs/BUG-2845-manga-polluted-default-zoom.md) | ✅ | ✅ | 漫画默认缩放存量坏值与改缩放方式不重置会话缩放 |
| [BUG-2839](bugs/BUG-2839-windows-a11y-orphan-semantics-crash.md) | ✅ | ✅ | Windows 外部 UIA 查询打到 AX 树失效节点崩溃（孤儿语义节点致桥失步） |
| [BUG-2838](bugs/BUG-2838-windows-toast-ffi-exception-crash.md) | ✅ | ✅ | Windows 更新通知 WinRT 代理过期抛 C++ 异常穿 FFI 崩溃 |
| [BUG-2837](bugs/BUG-2837-inline-video-autoplay-stripped-by-anki-editor.md) | ✅ | ✅ | 制卡视频（WebM 内嵌片段）翻面不自动播放，须手动点击 |
| [BUG-2836](bugs/BUG-2836-ocr-model-download-stall.md) | ✅ | ✅ | 模型下载在劣化或卡死的连接上龟速或停住 |
| [BUG-2835](bugs/BUG-2835-bd-pack-audio-floods-all-videos.md) | ✅ | ✅ | BD 整包 CDs 曲目在全部视频里逐条铺满 |
| [BUG-2834](bugs/BUG-2834-global-smooth-wheel.md) | ✅ | ✅ | 全 app 鼠标滚轮一格一跳：除正文阅读器外的列表 / 查词弹窗都不是无极滚动 |
| [BUG-2833](bugs/BUG-2833-desktop-title-bar-reader-paper-color.md) | ✅ | ✅ | 桌面自绘顶栏不跟阅读器纸色，正文顶上一条白带 |
| [BUG-2832](bugs/BUG-2832-video-bar-overflow.md) | ✅ | ✅ | 视频控制条空间不够时按钮被等比缩小或裁成半个图标 |
| [BUG-2831](bugs/BUG-2831-mac-trackpad-fling-skips-chapters.md) | ✅ | ✅ | Mac触控板滚动模式乱跳章节 |
| [BUG-2830](bugs/BUG-2830-continuous-wheel-stepless.md) | ✅ | ✅ | 滚动模式滚轮一格一格硬跳且触控板方向与手机不一致 |
| [BUG-2829](bugs/BUG-2829-ai-scrape-not-acting.md) | ✅ | ✅ | 配了 AI 也不代劳视频身份识别，AI 设置多处失效 |
| [BUG-2828](bugs/BUG-2828-fribb-movie-tv-namespace.md) | ✅ | ✅ | 剧场版的 Fribb TMDB tv id 被当成 movie id 拉取，TMDB 补充绑成无关电影 |
| [BUG-2827](bugs/BUG-2827-gallery-inline-glyphs.md) | ✅ | ✅ | 插图册把外字与章节号小图当插图展示 |
| [BUG-2826](bugs/BUG-2826-mihon-continuation-allocation-swap.md) | ✅ | ✅ | 桌面 Mihon 扩展取页报 w1 cannot be cast to y1 |
| [BUG-2825](bugs/BUG-2825-anki-glossary-export-yomitan-structure.md) | ✅ | ✅ | 制卡导出释义 HTML 与 Yomitan 结构不一致（图片外层非 a、class 未转内联样式） |
| [BUG-2824](bugs/BUG-2824-anki-dedup-full-text-search-timeout.md) | ✅ | ✅ | 大库 Anki 媒体去重扫描阶段超时（每个副本一次全库 findNotes + 统一 10 秒超时） |
| [BUG-2823](bugs/BUG-2823-update-relaunch-startup-stall.md) | ✅ | ✅ | 自动更新后新版本启动卡顿一两秒 |
| [BUG-2822](bugs/BUG-2822-manga-stream-chapter-ocr.md) | ✅ | ✅ | 在线直读章完全不做 OCR，手机上只能下载后等整章识别完 |
| [BUG-2821](bugs/BUG-2821-manga-ocr-follow-reader.md) | ✅ | ✅ | 移动端整卷 OCR 不跟读者翻页，翻到的页要等整卷识别完 |
| [BUG-2820](bugs/BUG-2820-bdmv-drop-ignored.md) | ✅ | ✅ | 视频页拖入 .bdmv / BDMV 目录无反应 |
| [BUG-2819](bugs/BUG-2819-webkit-paginated-last-page-shift.md) | ✅ | ✅ | Mac/iOS 翻页每章最后一页整体错开一个边距、行尾被切（WebKit 滚动范围不含分栏容器末端 padding） |
| [BUG-2818](bugs/BUG-2818-nyaa-romanized-spelling-and-torznab-skipped.md) | ✅ | ✅ | 资源搜索只查第一个罗马字拼写致 Nyaa 0 条；Torznab 未配索引器误报为无法搜索查询词 |
| [BUG-2817](bugs/BUG-2817-release-asset-tag-app-build.md) | ✅ | ✅ | 发布模型资产 release 触发整套应用构建并把安装包挂到该 release |
| [BUG-2816](bugs/BUG-2816-server-book-manga-prune.md) | ✅ | ✅ | 无头服务端书/漫画根不对账：删掉源 EPUB/漫画卷后条目永远残留 |
| [BUG-2815](bugs/BUG-2815-server-local-audio-host.md) | ✅ | ✅ | 无头服务端不托管本地音频库：列表恒空、上传传完才报 UnsupportedError |
| [BUG-2814](bugs/BUG-2814-libtorrent-mse-mask-padding.md) | ✅ | ✅ | libtorrent 2.0.11 MSE 握手掩码未补齐，约 1/256 次加密连接被对端以 invalid info-hash 拒绝 |
| [BUG-2813](bugs/BUG-2813-manga-local-ocr-tap-column.md) | ✅ | ✅ | 漫画本地 OCR 点字命中错列：整块文本沿整块均铺 |
| [BUG-2812](bugs/BUG-2812-headless-scan-never-scraped.md) | ✅ | ✅ | 无头服务端扫描入库的视频从不刮削 |
| [BUG-2811](bugs/BUG-2811-vn-ruby-pull-never-measured.md) | ✅ | ✅ | VN 模式注音拉力从未量成功（首屏无注音、换屏不重量），Klee One 注音离基字远 |
| [BUG-2810](bugs/BUG-2810-webkit-ruby-pull-fragmented-rt.md) | ✅ | ✅ | iOS 分页打开书振假名压进基字（度量脚本量到跨栏被切开的注音盒，拉力顶到 1.5） |
| [BUG-2809](bugs/BUG-2809-headless-scan-stale-rows.md) | ✅ | ✅ | 无头服务端删掉视频文件后条目与刮削资料残留 |
| [BUG-2808](bugs/BUG-2808-reader-focus-mode-exit.md) | ✅ | ✅ | 专注模式下触屏拿不到退出通道 |
| [BUG-2807](bugs/BUG-2807-leaderboard-share-period.md) | ✅ | ✅ | 排行榜分享只能分享本月且无法只分享链接 |
| [BUG-2806](bugs/BUG-2806-ios-ruby-overhang-audio-wrap.md) | ✅ | ✅ | iOS 翻进新章节后振假名词突然撑开（有声书跟随高亮把 ruby 移进 span，WebKit 取消注音悬挂） |
| [BUG-2805](bugs/BUG-2805-discover-nyaa-missing-tmdb-no-genre.md) | ✅ | ✅ | 发现页搜索资源有时只剩一个源、没有 Nyaa |
| [BUG-2804](bugs/BUG-2804-p2p-apk-verify-sigpipe.md) | ✅ | ✅ | 发布校验 fushi_p2p 是否进 APK 时 pipefail + grep -q 触发 SIGPIPE 假红 |
| [BUG-2803](bugs/BUG-2803-flaky-cdp-devtools-port.md) | ✅ | ✅ | 真 Chrome 守卫在满载 CI 上偶发 DevToolsActivePort 8s 超时 |
| [BUG-2802](bugs/BUG-2802-flaky-manga-prefetch.md) | ✅ | ✅ | 在线漫画直读预取测试靠 80ms 墙钟等待，CI 高负载下间歇红 |
| [BUG-2801](bugs/BUG-2801-flaky-leaderboard-401.md) | ✅ | ✅ | 排行榜 401 unknown_account：UI 读榜后本机退出是 fire-and-forget，测试按固定轮数等落盘在 CI 高负载下偶发红 |
| [BUG-2800](bugs/BUG-2800-ai-video-acquire-alias.md) | ✅ | ✅ | AI下视频说别名找不到作品 |
| [BUG-2799](bugs/BUG-2799-webkit-ruby-reserve-overridden.md) | ✅ | ✅ | Mac/iOS 分页段落之间列距/行距比段内窄（振假名页顶预留被书样式压掉一半） |
| [BUG-2798](bugs/BUG-2798-ci-trim-redundant-runs.md) | ✅ | ✅ | CI 冗余触发与排队：无关改动跑满长构建、develop 连推每次跑满发布 |
| [BUG-2797](bugs/BUG-2797-credit-bridge-anilist.md) | ✅ | ✅ | 发现详情演职员 MAL 罗马字与 TMDB 汉字认不出同一人（AniList 写法桥） |
| [BUG-2796](bugs/BUG-2796-ai-download-scrape-missing.md) | ✅ | ✅ | AI下载后作品页尚未刮削 |
| [BUG-2795](bugs/BUG-2795-discovery-detail-merge-language.md) | ✅ | ✅ | 发现详情合并不看资料语言：MAL 英文简介、中日英类型混排、声优重复 |
| [BUG-2794](bugs/BUG-2794-nyaa-discovery-query.md) | ✅ | ✅ | 发现页搜视频资源 Nyaa 常 0 条：查询词只用显式词且无按源状态 |
| [BUG-2793](bugs/BUG-2793-system-floating-ball.md) | ✅ | ✅ | 应用外悬浮球吸边不正常、点击闪烁、旋转后消失、菜单与应用内不一致 |
| [BUG-2792](bugs/BUG-2792-video-bottom-bar-overlap.md) | ✅ | ✅ | 开字幕列表后视频底栏按钮叠在一起 |
| [BUG-2791](bugs/BUG-2791-leaderboard-shelf-500-and-series-finished.md) | ✅ | ✅ | 排行榜书架/分享本月 500；只看第 1 集整季被判读完 |
| [BUG-2790](bugs/BUG-2790-popup-reattach-egl-bad-access.md) | ✅ | ✅ | 查过一次词后再开 app 外查词窗只剩旧 WebView 残影、卡片画不出 |
| [BUG-2789](bugs/BUG-2789-screen-ocr-popup-anchor-crash.md) | ✅ | ✅ | 截屏识字点字后只有一层灰、查词卡画不出来 |
| [BUG-2788](bugs/BUG-2788-gal-touch-card-steals-foreground.md) | ✅ | ✅ | Windows 触屏点过查词卡后点卡外会推进 galgame（卡片被触摸激活成前台） |
| [BUG-2787](bugs/BUG-2787-ios-manga-ocr-tap-blank-popup.md) | ✅ | ✅ | iOS 漫画 OCR 后点字只弹出空白框 |
| [BUG-2786](bugs/BUG-2786-ios-mokuro-import-sidecar-images-missing.md) | ✅ | ✅ | iOS 上导入 .mokuro 文件必失败（选单文件只拷进来 .mokuro、选文件夹无沙盒外读权限） |
| [BUG-2785](bugs/BUG-2785-manga-folder-with-mokuro-imported-as-images.md) | ✅ | ✅ | 漫画框选「卷.mokuro + 同名页图子目录」的文件夹被当页图目录导入，OCR 静默丢失 |
| [BUG-2784](bugs/BUG-2784-lookup-symbol-only-query-blank-popup.md) | ✅ | ✅ | 点到纯符号（♡ ♪ ～ ‼）时查词弹窗是空白框 |
| [BUG-2783](bugs/BUG-2783-manga-ocr-wide-vertical-bubble-routed-horizontal.md) | ✅ | ✅ | 两列竖排气泡（宽 ≥ 高）被当横排识别、落库也标横排 |
| [BUG-2782](bugs/BUG-2782-manga-gesture-zoom-overwrites-default.md) | ✅ | ✅ | 漫画页内缩放回写「默认缩放」，16:10 笔记本「适应屏幕」装不下整页 |
| [BUG-2781](bugs/BUG-2781-audio-paused-chapter-reload-yank.md) | ✅ | ✅ | 暂停有声书时翻到别章被拽回音频章（iOS VN 插图章回翻闪回） |
| [BUG-2780](bugs/BUG-2780-webkit-ruby-audio-highlight-gaps.md) | ✅ | ✅ | WebKit 有声书跟随高亮在振假名处断开/叠色 |
| [BUG-2779](bugs/BUG-2779-ios-ruby-font-metrics-gap.md) | ✅ | ✅ | iOS 换字体后振假名仍偏向上一列（固定 -0.2em 只对 Hiragino 成立） |
| [BUG-2778](bugs/BUG-2778-pending-mine-relay-security.md) | ✅ | ✅ | 待发制卡跨设备中转：远端载荷可读本地文件/发任意请求、id 路径穿越、同一张卡重复落地 |
| [BUG-2777](bugs/BUG-2777-stat-range-dst-paging.md) | ✅ | ✅ | 统计范围「周」翻段在 DST 切换周翻不动 / 多跳一周 |
| [BUG-2776](bugs/BUG-2776-completed-seed-orphan-redownload.md) | ✅ | ✅ | 改来源后旧来源的已完成种子仍做种且文件删后重下 |
| [BUG-2775](bugs/BUG-2775-audiobook-import-failed-opaque.md) | ✅ | ✅ | 有声书下载导入失败只显示 import failed |
| [BUG-2774](bugs/BUG-2774-gal-overlay-lookup-covers-word.md) | ✅ | ✅ | 台词浮窗贴屏幕底时查词卡压住被点的词 |
| [BUG-2773](bugs/BUG-2773-ext-popup-flip-down-then-up.md) | ✅ | ✅ | 浏览器扩展查词弹窗先落字幕下方再翻到上方 |
| [BUG-2772](bugs/BUG-2772-macos-tcc-adhoc-reauth.md) | ✅ | ✅ | macOS 每次更新全局查词都要重新授权辅助功能 |
| [BUG-2771](bugs/BUG-2771-video-metadata-startup-reload.md) | ✅ | ✅ | 每次打开 app 视频资料重新加载且刮削期间严重卡顿 |
| [BUG-2770](bugs/BUG-2770-win-touch-popup-swipe-close.md) | ✅ | ✅ | Windows 触屏不能滑动关闭查词弹窗 |
| [BUG-2769](bugs/BUG-2769-gal-touch-click-lookup.md) | ✅ | ✅ | Windows 触屏在 galgame 里点按不触发单击查词 |
| [BUG-2768](bugs/BUG-2768-siglus-choice-click-selects.md) | ✅ | ✅ | Siglus（CLANNAD）选项画面单击选项文字弹查词、选不了选项 |
| [BUG-2767](bugs/BUG-2767-apple-manga-ocr-vertical.md) | ✅ | ✅ | Apple 系统 OCR 漏读竖排漫画气泡 |
| [BUG-2766](bugs/BUG-2766-add-network-source-segment-vertical.md) | ✅ | ✅ | 移动端添加网络来源的协议分段控制器文字竖排 |
| [BUG-2765](bugs/BUG-2765-manga-system-ocr-probe.md) | ✅ | ✅ | 漫画统一引擎探测漏了系统 OCR：auto 永远用不上 Apple Vision，显式选择不校验可用性 |
| [BUG-2764](bugs/BUG-2764-coreaudio-pack-multi-volume.md) | ✅ | ✅ | CoreAudio 有声书同一合集连点多卷下载，第二卷报「无法创建下载」 |
| [BUG-2763](bugs/BUG-2763-ext-nested-popup-zoom-gap.md) | ✅ | ✅ | 浏览器扩展嵌套查词子层内容只占外框 1/zoom，底部右侧留大块空白 |
| [BUG-2762](bugs/BUG-2762-interconnect-dictionary-duplicate.md) | ✅ | ✅ | 互联页「上传到互联对端」里词典出现两次 |
| [BUG-2761](bugs/BUG-2761-webkit-paginated-ruby-page-top-bleed.md) | ✅ | ✅ | Mac/iOS 分页每页首行振假名画到上一页底部 |
| [BUG-2760](bugs/BUG-2760-ai-download-movie-pack-extras.md) | ✅ | ✅ | AI 下载多集合集包被判电影：整套进 Extras 只导入一集 |
| [BUG-2759](bugs/BUG-2759-ios-webview-content-process-death-unhandled.md) | ✅ | ✅ | iOS/macOS WebView 内容进程被回收后没人接管，常驻查词弹窗永久空白 |
| [BUG-2758](bugs/BUG-2758-manga-trackpad-pinch-scrolls-instead-of-zoom.md) | ✅ | ✅ | Windows 触控板两指捏合被当成上下滚动（条漫缩放与滑动冲突） |
| [BUG-2757](bugs/BUG-2757-favorite-sentence-no-word.md) | ✅ | ✅ | 查词弹窗顶栏收藏句子后收藏夹看不到对应的单词 |
| [BUG-2756](bugs/BUG-2756-favorite-word-no-context.md) | ✅ | ✅ | 收藏夹里的收藏词只有词形，没有释义和上下文 |
| [BUG-2755](bugs/BUG-2755-download-savepath-follow-source.md) | ✅ | ✅ | 删除/更换来源后视频下载仍落旧位置 |
| [BUG-2754](bugs/BUG-2754-video-batch-delete-extras-fk.md) | ✅ | ✅ | 视频批量删除：本地花絮外键冲突删不掉且逐条回收慢 |
| [BUG-2753](bugs/BUG-2753-mdx-empty-reading-split-headword.md) | ✅ | ✅ | MDX词典与Yomitan词典同一词条被拆成两张卡 |
| [BUG-2752](bugs/BUG-2752-sync-dict-refresh-empties-cache.md) | ✅ | ✅ | 互联下载服务器词典后本地词典全部消失 |
| [BUG-2751](bugs/BUG-2751-vn-ios-screen-swap-residue.md) | ✅ | ✅ | iOS VN 翻屏后旧屏高亮列残留、新列被切半 |
| [BUG-2750](bugs/BUG-2750-video-discovery-search-empty.md) | ✅ | ✅ | 浏览视频发现搜索为空且结果不准 |
| [BUG-2749](bugs/BUG-2749-gamepad-focus-native-controls.md) | ✅ | ✅ | 手柄方向导航看不见原生控件、对话框里焦点被拽走 |
| [BUG-2748](bugs/BUG-2748-reader-continuous-user-scroll-late-image-yank.md) | ✅ | ✅ | 连续模式用户滚走后懒图加载把视口拽回 |
| [BUG-2747](bugs/BUG-2747-gal-popup-click-dismissed-by-shield.md) | ✅ | ✅ | 点击游戏内查词弹窗的按钮会关闭弹窗且随后数秒无法查词 |
| [BUG-2746](bugs/BUG-2746-kirikiri-dinput-wheel-over-host-popup.md) | ✅ | ✅ | KiriKiri 查词弹窗上滚动滚轮会让游戏翻到下一句 |
| [BUG-2745](bugs/BUG-2745-kirikiri-early-sensor-script-exception.md) | ✅ | ✅ | KiriKiri 启动并捕获时游戏弹出未处理脚本异常 CS_Timer |
| [BUG-2744](bugs/BUG-2744-reader-late-image-anchor-yank.md) | ✅ | ✅ | 横排听书跨插图时视口被拽回开章落点（插图闪动被跳过） |
| [BUG-2743](bugs/BUG-2743-ext-hover-resume-stuck-paused.md) | ✅ | ✅ | 扩展悬停查词离开后仍暂停、暂停续播反应不灵敏 |
| [BUG-2742](bugs/BUG-2742-anki-dict-image-single-dimension.md) | ✅ | ✅ | 制卡词典图片只声明一维时尺寸与 Yomitan 不一致（小、居中、竖排） |
| [BUG-2741](bugs/BUG-2741-stats-sheet-ios-too-tall.md) | ✅ | ✅ | 统计时段明细/会话 sheet 在 iOS 上过高（顶进状态栏） |
| [BUG-2738](bugs/BUG-2738-audiobook-chapter-ticks.md) | ✅ | ✅ | 阅读器有声书面板进度条章节刻度与进度不对齐 |
| [BUG-2737](bugs/BUG-2737-video-item-rescrape.md) | ✅ | ✅ | 视频卡长按菜单没有「重新刮削」入口（刮错的独立电影无法重刮） |
| [BUG-2736](bugs/BUG-2736-mihon-http11-waf-403.md) | ✅ | ✅ | Miruro 视频源详情/剧集/取流全 403：扩展宿主钉死 HTTP/1.1 被 Cloudflare WAF 拦 |
| [BUG-2735](bugs/BUG-2735-galgame-remove-cascades-sessions.md) | ✅ | ✅ | 从库移除游戏经 FK cascade 删光所有 Profile 的游玩会话 |
| [BUG-2734](bugs/BUG-2734-video-lookup-popup-entrance-wheel.md) | ✅ | ✅ | 视频查词框弹出动画跳变、滚轮手感与 galgame 查词框不一致 |
| [BUG-2733](bugs/BUG-2733-gal-wgc-yellow-border.md) | ✅ | ✅ | galgame 全屏时游戏窗口四周常驻一圈黄线（WGC 捕获框） |
| [BUG-2732](bugs/BUG-2732-reallive-nwk-voice-ready.md) | ✅ | ✅ | RealLive NWK 语音已导出却被 DirectSound 流（BGM）冒领配对 |
| [BUG-2731](bugs/BUG-2731-video-swipe-seek-undone.md) | ✅ | ✅ | 移动端横滑跳转后被自适应画质重开流抹回原位 |
| [BUG-2730](bugs/BUG-2730-bilibili-pcdn-referer.md) | ✅ | ✅ | B 站网页制卡 PCDN 节点 403：按 host 推 Referer 追不上域名轮换 |
| [BUG-2729](bugs/BUG-2729-game-stream-weak-network.md) | ✅ | ✅ | 串流弱网：码率下限卡死拥塞控制、默认值被固化 |
| [BUG-2728](bugs/BUG-2728-remote-video-subtitle-timing.md) | ✅ | ✅ | 远端视频缺波形对轴与重定时，导入字幕不上传服务端 |
| [BUG-2727](bugs/BUG-2727-game-stream-low-resolution.md) | ✅ | ✅ | 串流码率卡在 2.5 Mbps、分辨率被压到 720p 以下 |
| [BUG-2726](bugs/BUG-2726-game-stream-sgre-touch.md) | ✅ | ✅ | 串流触屏在 SGRE 上一律「输入未送达」 |
| [BUG-2725](bugs/BUG-2725-game-stream-audio-chop.md) | ✅ | ✅ | 串流音频断续：回环音频喂送线程长期落后实时 |
| [BUG-2724](bugs/BUG-2724-ios-furigana-gap.md) | ✅ | ✅ | iOS 振假名离本行远、贴近上一行/上一列 |
| [BUG-2723](bugs/BUG-2723-gallery-header-overflow.md) | ✅ | ✅ | 插图册顶栏在手机竖屏挤爆：计数被压成 0 宽、英文等长文案整行溢出 |
| [BUG-2722](bugs/BUG-2722-gallery-toc-sections.md) | ✅ | ✅ | 插图册按 spine 章分节：同文件多话的插图归错话、连续插图页拆成多个同名节 |
| [BUG-2721](bugs/BUG-2721-krkr-inert-msgwin-plugin.md) | ✅ | ✅ | KiriKiri：登记了却不画正文的 msgwin 插件让查词采集永远落空 |
| [BUG-2720](bugs/BUG-2720-emby-secondary-subtitle.md) | ✅ | ✅ | Emby 兼容层上副字幕选内嵌轨必失败 |
| [BUG-2719](bugs/BUG-2719-home-body-layout-switch-remount.md) | ✅ | ✅ | 关掉视频后视频库回到「首页」分区而不是上次的分区 |
| [BUG-2718](bugs/BUG-2718-cmvs-runner-provider-allowlist.md) | ✅ | ✅ | CMVS 精确布局的查词命中被 runner 白名单丢弃 |
| [BUG-2717](bugs/BUG-2717-interconnect-host-sync-lock.md) | ✅ | ✅ | 互联 host 的对端聚合/合集写排在本机整轮同步后面，手机每轮 15s 超时 |
| [BUG-2716](bugs/BUG-2716-kirikiri-sticky-tail-after-midloop-attach.md) | ✅ | ✅ | KiriKiri 循环音效中途附着时 P P T 粘尾不剥，整段游戏内查词被拒 |
| [BUG-2715](bugs/BUG-2715-selection-longpress-null-crash.md) | ✅ | ✅ | 日志面板内容变化或视口变高后长按空白处选区端点空断言崩溃 |
| [BUG-2714](bugs/BUG-2714-interconnect-video-download-resume.md) | ✅ | ✅ | 互联视频下载：切屏被杀后任务消失、下载中心看不到进度、续传不校验/同名串 part/公网下到 m3u8 |
| [BUG-2713](bugs/BUG-2713-subtitle-season-series.md) | ✅ | ✅ | 在线字幕搜索无视季号按第一季检索，第四季字幕查不到 |
| [BUG-2712](bugs/BUG-2712-siglus-choice-lookup.md) | ✅ | ✅ | Siglus（CLANNAD）选项画面查词查到上一句、没有查词框、全屏看不到弹窗 |
| [BUG-2711](bugs/BUG-2711-vn-split-screen-margin-asymmetry.md) | ✅ | ✅ | VN 模式拆屏后左右间距不一致 |
| [BUG-2710](bugs/BUG-2710-kirikiri-lookup-click-swallowed-after-dismiss.md) | ✅ | ✅ | KiriKiri 游戏内查词关卡后，下一次点字被当作关闭再吞一次 |
| [BUG-2709](bugs/BUG-2709-dict-online-update-parity.md) | ✅ | ✅ | 词典在线更新：钉版本号的下载地址更新不到新版，旧版导入的词典被判不可更新 |
| [BUG-2708](bugs/BUG-2708-kirikiri-kagex-textrender-unbound-lookup.md) | ✅ | ✅ | KiriKiri KAGEX 有 TextRender 插件但未绑消息层，游戏内查词采不到字形且点击推进剧情（千恋＊万花） |
| [BUG-2707](bugs/BUG-2707-dict-update-stale-download-url.md) | ✅ | ✅ | 词典在线更新用本地旧 downloadUrl 下载，更新永不生效 |
| [BUG-2706](bugs/BUG-2706-gal-thread-memory-restores-dead-thread.md) | ✅ | ✅ | 同一 Fushi 进程二次启动同款游戏时文本线程记忆恢复到上一次的死线程 |
| [BUG-2705](bugs/BUG-2705-kirikiri-embed-sticky-se-tail.md) | ✅ | ✅ | KiriKiri EmbedKrkrZ 台词被双写并拼上当前循环音效标签（千恋＊万花） |
| [BUG-2704](bugs/BUG-2704-kirikiri-disc-chs-notice-before-entry.md) | ✅ | ✅ | 千恋＊万花光盘版汉化 exe 在 TLS 回调里弹声明框，Fushi 早注入就绪超时 |
| [BUG-2703](bugs/BUG-2703-kirikiri-japanese-named-se-as-voice.md) | 🚧 | 🚧 | KiriKiri 日文命名的 SE 被当作语音候选配对（喫茶ステラ） |
| [BUG-2702](bugs/BUG-2702-kirikiri-encrypted-member-voice-duplicate.md) | ✅ | ✅ | KiriKiri 插件层加密成员的密文被当语音落盘并与真语音拼接（喫茶ステラ） |
| [BUG-2701](bugs/BUG-2701-kirikiri-tls-callback-early-inject-hang.md) | ✅ | ✅ | 带 TLS 回调的加壳 exe 被早注入卡死（喫茶ステラ 汉化版 Enigma） |
| [BUG-2700](bugs/BUG-2700-anki-compact-glossaries.md) | ✅ | ✅ | 制卡「紧凑释义」开关不生效 |
| [BUG-2699](bugs/BUG-2699-system-proxy-stale-cache.md) | ✅ | ✅ | 自动代理模式只在启动时读取系统代理 |
| [BUG-2698](bugs/BUG-2698-extension-open-in-anki.md) | ✅ | ✅ | 浏览器扩展「在 Anki 中打开」未接通 |
| [BUG-2697](bugs/BUG-2697-youtube-bridge-trusted-types.md) | ✅ | ✅ | YouTube MAIN world 解析字幕触发 TrustedHTML 报错 |
| [BUG-2696](bugs/BUG-2696-manga-local-ocr-current-page-last.md) | ✅ | ✅ | 本地 OCR 整卷任务不从当前页开始，读到第 30 页要等前 29 页识别完 |
| [BUG-2695](bugs/BUG-2695-manga-reader-dead-chapter-switches.md) | ✅ | ✅ | 漫画阅读器设置里跳过已读/已过滤/重复章节与章节过渡四个开关不生效 |
| [BUG-2694](bugs/BUG-2694-ai-acquire-entry-hidden.md) | ✅ | ✅ | AI 下视频入口在未指派 AI 时整颗隐藏，Windows/Mac 都找不到 |
| [BUG-2693](bugs/BUG-2693-lnreader-cover-load.md) | ✅ | ✅ | LNReader 源作品列表封面大量加载失败（相对地址被丢、无 UA/Referer/CF cookie、无磁盘缓存） |
| [BUG-2692](bugs/BUG-2692-emby-mining-ffmpeg-direct-tls.md) | ✅ | ✅ | Emby/Jellyfin 能播放但制卡三条抽取全报 I/O error |
| [BUG-2691](bugs/BUG-2691-dovi-p5-inverted-colors.md) | ✅ | ✅ | Emby 杜比视界 Profile 5 片源画面紫绿反色 |
| [BUG-2690](bugs/BUG-2690-lnreader-kakuyomu-popular-empty.md) | ✅ | ✅ | LNReader kakuyomu 源打不开（热门恒空） |
| [BUG-2689](bugs/BUG-2689-section-tabs-no-slide.md) | ✅ | ✅ | 库页顶部导航切分区时指示条没有滑动动画 |
| [BUG-2688](bugs/BUG-2688-media-server-tabs-covered.md) | ✅ | ✅ | 媒体服务器点开后整页覆盖顶部分区导航 |
| [BUG-2687](bugs/BUG-2687-lookup-nav-retap-no-keyboard.md) | ✅ | ✅ | 已在查词页再点查词不弹键盘 |
| [BUG-2686](bugs/BUG-2686-search-submit-keeps-keyboard.md) | ✅ | ✅ | 移动端搜索框按键盘确认后软键盘不收起 |
| [BUG-2685](bugs/BUG-2685-anime-ext-subtitle-tracks.md) | ✅ | ✅ | 在线视频源只用网站第一条字幕轨 |
| [BUG-2684](bugs/BUG-2684-card-source-cross-device.md) | ✅ | ✅ | 同步过来的书卡片跳不回原文 |
| [BUG-2683](bugs/BUG-2683-itest-prefs-leak-card-tags.md) | ✅ | ✅ | 集成测试写的 Anki 标签漏进用户真实配置，卡片多出 e2e 与 chars 标签 |
| [BUG-2682](bugs/BUG-2682-ousama-opus-voice.md) | ✅ | ✅ | 王様恋愛导出的 Opus 语音未进入资源索引 |
| [BUG-2680](bugs/BUG-2680-gal-mine-lease-refused-after-calibration.md) | 🚧 | 🚧 | 校准后制卡截图租约被拒 |
| [BUG-2679](bugs/BUG-2679-gal-first-mine-capture-refused.md) | ✅ | ✅ | 查词窗口里第一次点制卡截图被拒 |
| [BUG-2678](bugs/BUG-2678-gal-grid-width-slider-drift.md) | ✅ | ✅ | 调整格宽后字格消失且拉回后位置对不上 |
| [BUG-2677](bugs/BUG-2677-gal-calibration-capture-refused-auto-mode.md) | ✅ | ✅ | 自动模式下校准采集被误报为没有台词 |
| [BUG-2676](bugs/BUG-2676-gal-lookup-hook-linebreak-width.md) | ✅ | ✅ | 自带换行的游戏长句超出校准宽度后对不上 |
| [BUG-2675](bugs/BUG-2675-gal-lookup-hidden-after-fast-advance.md) | 🚧 | 🚧 | 快速翻页后新台词暂时没有内嵌查词 |
| [BUG-2674](bugs/BUG-2674-gal-lookup-click-after-popup-ignored.md) | ✅ | ✅ | 关闭查词窗口后点击台词时灵时不灵 |
| [BUG-2653](bugs/BUG-2653-clannad-steam-siglus-suffix.md) | ✅ | ✅ | CLANNAD Steam 版不被识别为 Siglus：语言后缀的 GameexeZH.dat + SceneZH.pck |
| [BUG-2652](bugs/BUG-2652-ios-scroll-switch-restore-reset.md) | ✅ | ✅ | iOS 书内分页切滚动后落点被钉回章首（原地换章视口瞬时读 0） |
| [BUG-2651](bugs/BUG-2651-global-lookup-overlay-copy.md) | ✅ | ✅ | 应用外查词弹窗无法复制：Ctrl+C 复制到前台应用、右键菜单被弹窗盖住（issue #1581） |
| [BUG-2650](bugs/BUG-2650-ios-ankimobile-backup-import.md) | ✅ | ✅ | iOS 查词查不出 Anki 里已有的卡：AnkiMobile 无回读通道，补「导入 Anki 备份」 |
| [BUG-2649](bugs/BUG-2649-opds-size-mismatch.md) | ✅ | ✅ | Calibre OPDS 下载报 ResumableDownloadIntegrityException: size mismatch |
| [BUG-2648](bugs/BUG-2648-emby-embedded-sub-lookup.md) | ✅ | ✅ | 兼容层 Emby 内嵌文本字幕走 libmpv 自绘：不可查词、字幕列表为空 |
| [BUG-2647](bugs/BUG-2647-onedrive-refresh-token-rotation-not-persisted.md) | ✅ | ✅ | OneDrive 刷新后轮换的 refresh token 不落库，登录约 90 天后同步静默停止 |
| [BUG-2646](bugs/BUG-2646-android-folder-picker-recents.md) | ✅ | ✅ | 安卓选文件夹停在空的「最近」、选不了任何目录 |
| [BUG-2645](bugs/BUG-2645-asset-transfer-row-foreign-progress.md) | ✅ | ✅ | 互联页词典传输行在任意同步时都转圈 |
| [BUG-2644](bugs/BUG-2644-manga-ocr-nested-regions.md) | ✅ | ✅ | 漫画目录段落与内嵌行框重复识别和显示 |
| [BUG-2643](bugs/BUG-2643-manga-ocr-preprocess-speed.md) | ✅ | ✅ | Windows 本地漫画 OCR 识别慢且缩图丢失细笔画 |
| [BUG-2642](bugs/BUG-2642-aniyomi-mining-hls-demuxer.md) | ✅ | ✅ | Aniyomi 在线视频制卡失败：捆绑 ffmpeg 缺 hls demuxer（required audio missing / Invalid data） |
| [BUG-2641](bugs/BUG-2641-anime-store-duplicate-rows.md) | ✅ | ✅ | 视频扩展仓库每个扩展重复出现（默认仓库入口被解析到 repo.json 后落成第二行） |
| [BUG-2640](bugs/BUG-2640-popup-autofit-dpi-loop.md) | ✅ | ✅ | 125% 缩放下视频查词热槽弹窗尺寸 1px 振荡致 WGC 帧池持续重建 |
| [BUG-2639](bugs/BUG-2639-ios-continuous-viewport-980.md) | ✅ | ✅ | iOS 竖排滚动模式卡在 980px 布局：正文缩到四成、压到状态栏下 |
| [BUG-2638](bugs/BUG-2638-vn-macos-fixed-stage-repaint.md) | ✅ | ✅ | macOS VN 切屏后新屏文字只画在旧屏文字框内（竖排 fixed stage 重绘区域错误） |
| [BUG-2637](bugs/BUG-2637-game-stream-touch-foreground.md) | ✅ | ✅ | 游戏串流触屏无效且必须游戏在前台 |
| [BUG-2636](bugs/BUG-2636-game-stream-lookup-mining.md) | ✅ | ✅ | 游戏串流侧栏查词不能制卡 |
| [BUG-2635](bugs/BUG-2635-manga-reader-settings-live.md) | ✅ | ✅ | 漫画阅读设置缺失入口且关闭后才生效 |
| [BUG-2634](bugs/BUG-2634-video-context-mine-confirm-popup-gone.md) | ✅ | ✅ | 视频「调整上下文」确认制卡报「查词弹窗已经关掉了」 |
| [BUG-2633](bugs/BUG-2633-video-popup-wheel-volume-leak.md) | ✅ | ✅ | 视频页查词弹窗内滚轮穿透到画面——词典翻页时音量跟着变 |
| [BUG-2632](bugs/BUG-2632-vn-lookup-audio-position.md) | ✅ | ✅ | VN 查词弹窗从此句播放误用屏内及学习单位坐标导致跳错位置 |
| [BUG-2631](bugs/BUG-2631-webdav-html-error-page.md) | ✅ | ✅ | WebDAV 测试连接：403 网页响应体（Cloudflare 挑战）整页标记裸灌进提示 |
| [BUG-2630](bugs/BUG-2630-interconnect-hls-segment-ext-rejected.md) | ✅ | ✅ | 互联转码 HLS 分段 URL 无扩展名被 FFmpeg 6.1 白名单拒开 |
| [BUG-2629](bugs/BUG-2629-youtube-rolling-cue-audio-overlap.md) | ✅ | ✅ | 浏览器扩展 YouTube 制卡音频多录下一行——自动字幕滚动双行的 cue 时长跨到下下行 |
| [BUG-2628](bugs/BUG-2628-video-stutter-lookup-latency-diagnostics.md) | 🚧 | ✅ | 视频卡顿与查词慢：小内存模式可规避卡顿但查词变慢会闪（待诊断） |
| [BUG-2627](bugs/BUG-2627-video-context-mine-confirm-silent.md) | ✅ | ✅ | 视频「调整上下文」确认制卡没反应 |
| [BUG-2626](bugs/BUG-2626-subtitle-search-prefill-episode-title.md) | ✅ | ✅ | 字幕搜索预填：远端合集把分集标题当番剧名、集数从来没被预填 |
| [BUG-2625](bugs/BUG-2625-aniyomi-mining-ffmpeg-403.md) | ✅ | ✅ | 在线视频源制卡 ffmpeg 抽音频 403：防盗链 header 只喂了播放器 |
| [BUG-2624](bugs/BUG-2624-anidb-identity-merge-standalone-episodes.md) | ✅ | ✅ | 哈希指向同一部 AniDB 剧的散文件不合并成剧集单元，只出逐集 sidecar |
| [BUG-2623](bugs/BUG-2623-anidb-http-identity-rejected-swallowed.md) | ✅ | ✅ | AniDB HTTP API 拒绝内置客户端身份（302）被吞成「详情不可用」且每作品重试 |
| [BUG-2622](bugs/BUG-2622-interconnect-collection-download-progress.md) | ✅ | ✅ | 互联下载远端视频合集时合集卡与详情页集卡都不显示进度 |
| [BUG-2621](bugs/BUG-2621-sync-compare-repop-across-channels.md) | ✅ | ✅ | 同步冲突弹窗「立即同步」后同一本书反复再弹 |
| [BUG-2620](bugs/BUG-2620-video-discovery-search-enter-noop.md) | ✅ | ✅ | 发现页搜索框按回车不触发搜索 |
| [BUG-2619](bugs/BUG-2619-video-subscription-batch-never-matches.md) | ✅ | ✅ | 从合集资源建的订阅结构上永不命中 |
| [BUG-2618](bugs/BUG-2618-ai-model-picker-split.md) | ✅ | ✅ | AI 提供商：模型候选是字段外的第二个下拉，选完「模型」输入框不跟着变 |
| [BUG-2617](bugs/BUG-2617-anime-ext-playback-timeout.md) | ✅ | ✅ | Aniyomi 在线源播放必超时 |
| [BUG-2616](bugs/BUG-2616-ios-scroll-mode-setting-race.md) | ✅ | ✅ | iOS 滚动模式设置未落地导致阅读器布局不更新 |
| [BUG-2615](bugs/BUG-2615-ios-reader-native-bounce.md) | ✅ | ✅ | iOS 竖屏连续滚动模式上下滑动触发正文回弹 |
| [BUG-2614](bugs/BUG-2614-vn-chapter-ready-timeout.md) | ✅ | ✅ | VN 模式切换章节后加载永不就绪 |
| [BUG-2613](bugs/BUG-2613-gal-overlay-click-sampled-input-passthrough.md) | ✅ | ✅ | galgame 桌面字典卡 / hook 台词浮窗上的左键被采样输入引擎看见而推进台词 |
| [BUG-2612](bugs/BUG-2612-cast-photos-incomplete.md) | ✅ | ✅ | 视频刮削演员/声优表显示不全、照片缺失 |
| [BUG-2610](bugs/BUG-2610-ext-utf8-noncharacter-load-failure.md) | ✅ | ✅ | 浏览器扩展 subtitle-style.js 含裸 U+FFFF 非字符，Chrome 判「不是 UTF-8」拒装整个扩展 |
| [BUG-2609](bugs/BUG-2609-anime-ext-disguised-hls-segments.md) | ✅ | ✅ | 动画扩展播放进度条一进去就拉满、换集无反馈 |
| [BUG-2608](bugs/BUG-2608-media-server-search-relevance.md) | ✅ | ✅ | 媒体服务器搜索把服务器的模糊命中原样铺出来，精确命中被埋 |
| [BUG-2607](bugs/BUG-2607-ios-highlight-user-select-none-webkit.md) | ✅ | ✅ | iOS 触屏阅读器查词/划选/收藏高亮全部不画：WebKit 不绘制 user-select:none 文字上的 ::highlight |
| [BUG-2606](bugs/BUG-2606-anki-overwrite-stale-fields-no-tags.md) | ✅ | ✅ | 覆盖已有卡不清未映射字段（SentenceFurigana 露旧句）也不补 fushi 标签 |
| [BUG-2605](bugs/BUG-2605-anki-add-duplicate-ignored.md) | ✅ | ✅ | 「卡已在 Anki」对话框点「新增为重复卡」仍被两后端当重复拒绝 |
| [BUG-2604](bugs/BUG-2604-ffmpeg-min-av1-hwaccel-only.md) | ✅ | ✅ | AV1 视频制卡截帧/动图/片段导出恒 ffmpeg exit 69：捆绑 ffmpeg-min 只有 hwaccel 空壳的原生 av1 解码器 |
| [BUG-2603](bugs/BUG-2603-quick-action-chip-ellipsis.md) | ✅ | ✅ | 书卡长按菜单快捷 chip 在移动端被截成「查…/导…/从…」 |
| [BUG-2602](bugs/BUG-2602-emby-library-cover-404-fallback.md) | ✅ | ✅ | 媒体服务器库封面 404 时整格只剩占位图标 |
| [BUG-2601](bugs/BUG-2601-animekai-suspend-get.md) | ✅ | ✅ | 视频源扩展调 suspend OkHttpClient.get 在两端宿主都缺定义，AnimeKai 剧集列表 BRIDGE_HTTP_500 |
| [BUG-2600](bugs/BUG-2600-video-ext-lib16-abi.md) | ✅ | ✅ | 视频源扩展在 lib 14 宿主 ABI 上进不去剧集或播不了 |
| [BUG-2599](bugs/BUG-2599-asr-match-recover-cluster.md) | ✅ | ✅ | 有声书 ASR 字幕匹配：恢复扫描单条精确命中把游标钉到书中段、整本只命中 1.7% |
| [BUG-2598](bugs/BUG-2598-lyrics-mode-settings-stepper-unverified.md) | 🚧 | ✅ | 歌词模式「阅读设置调节按钮不生效」——Windows 真机未复现 |
| [BUG-2597](bugs/BUG-2597-lyrics-mode-study-chars-not-credited.md) | ✅ | ✅ | 歌词模式听书字数不入账、自动恢复歌词时可能零时长 |
| [BUG-2596](bugs/BUG-2596-lyrics-mode-chapter-navigation-missing.md) | ✅ | ✅ | 歌词模式顶栏没有章节导航键，无法跳章 |
| [BUG-2595](bugs/BUG-2595-jikan-429-no-retry.md) | ✅ | ✅ | Jikan 429 一次即失败，单个限流炸出多条季集/演职员缺失警告 |
| [BUG-2594](bugs/BUG-2594-scrape-task-panel-height.md) | ✅ | ✅ | 后台任务弹窗已完成列表硬截 260px，下半截空白 |
| [BUG-2593](bugs/BUG-2593-scrape-season-offset.md) | ✅ | ✅ | 多季对齐把映射表条目序号当本地季号，BLEACH S17 整季挂不上集 |
| [BUG-2592](bugs/BUG-2592-anidb-timeout-ban.md) | ✅ | ✅ | AniDB UDP 一次超时就全局封禁 90 分钟，整批文件全报限流 |
| [BUG-2590](bugs/BUG-2590-media-server-embedded-subtitle-mpv-fallback.md) | ✅ | ✅ | 媒体服务器兼容层无字幕抽取端点：内嵌文本轨回落 libmpv 自绘 |
| [BUG-2589](bugs/BUG-2589-gallery-wide-image-crop.md) | ✅ | ✅ | 插图册横版插图被裁成竖版卡片，书架端「查看插图」与阅读器内插图册两套实现 |
| [BUG-2588](bugs/BUG-2588-video-shift-lookup-freeze-hang-dump.md) | ✅ | ✅ | 视频页 Shift 悬停换词到无词条字位时热槽 WebView 被同步拆掉（用户报整机卡死）+ 卡死零证据 |
| [BUG-2587](bugs/BUG-2587-media-server-study-stats.md) | ✅ | ✅ | 媒体服务器（Jellyfin / Emby）与互联远端视频不进学习统计 |
| [BUG-2586](bugs/BUG-2586-anidb-status-ignores-bundled-client.md) | ✅ | ✅ | 设置页AniDB状态按四项偏好判空，内置客户端账号测试登录成功仍显示未配置 |
| [BUG-2585](bugs/BUG-2585-media-server-embedded-subtitle-wrong-episode.md) | ✅ | ✅ | 媒体服务器内嵌字幕轨：连播切集后下载错集且失败静默 |
| [BUG-2584](bugs/BUG-2584-media-server-connect-diagnostics-mobile.md) | ✅ | ✅ | Android 连不上媒体服务器：失败原因被原生 toast 截断、无连通性探测、scheme 大小写 |
| [BUG-2583](bugs/BUG-2583-media-server-playback-negotiation.md) | ✅ | ✅ | 媒体服务器播放卡顿 / 有时无法重播：无 PlaybackInfo 协商与会话、中继逐请求握手、原生拆建竞态 |
| [BUG-2582](bugs/BUG-2582-media-server-https-native-tls-crash.md) | ✅ | ✅ | macOS / iOS 播放 https 媒体流闪退：随包 libmpv 的 Mbed TLS 握手段错误 |
| [BUG-2581](bugs/BUG-2581-anidb-scrape-config-stale.md) | ✅ | ✅ | 手动刮削协调器指纹漏掉AniDB哈希开关与账号 |
| [BUG-2580](bugs/BUG-2580-reader-toc-anchor-subchapter-current.md) | ✅ | ✅ | 阅读器目录靠锚点分节时当前章名与勾选落错 |
| [BUG-2579](bugs/BUG-2579-mdx-dict-order.md) | ✅ | ✅ | 查词弹窗里 MDX 词典恒排在所有 Yomitan 词典之后 |
| [BUG-2578](bugs/BUG-2578-reader-vertical-continuous-android-overscroll-bounce.md) | ✅ | ✅ | 安卓竖排连续模式上下滑动画面回弹 |
| [BUG-2577](bugs/BUG-2577-android-video-import-scrape-freeze.md) | ✅ | ✅ | 安卓按作品归类导入视频整机卡顿冻结崩溃——AniDB 标题包与 Fribb 映射在 UI isolate 整包解析建 DOM |
| [BUG-2576](bugs/BUG-2576-vn-restore-progress-chapter-end.md) | ✅ | ✅ | VN 往前翻章 restoreProgress(0.99) 落到 99% 字数所在屏而非末屏，fragment 失效不回退进度 |
| [BUG-2575](bugs/BUG-2575-vn-measure-box-important-overflow.md) | ✅ | ✅ | VN 量尺盒被 .fushi-vn-screen 的 !important 尺寸覆盖，每屏按整视口切、真实屏溢出裁切 |
| [BUG-2574](bugs/BUG-2574-bilibili-pgc-sentence-audio.md) | ✅ | ✅ | B 站浏览器制卡丢失句子音频（番剧主世界取流 + CDN 防盗链 Referer） |
| [BUG-2573](bugs/BUG-2573-mine-word-audio-datauri-plus-normalized.md) | ✅ | ✅ | 浏览器扩展制卡单词音频丢失：data URI 的 base64 加号被归一化成空格 |
| [BUG-2571](bugs/BUG-2571-video-specs-probe-timeout-cached-as-terminal.md) | ✅ | ✅ | 规格探测超时被当成「这文件没有规格」永久记账，角标本会话再也不出 |
| [BUG-2570](bugs/BUG-2570-video-import-one-bad-file-aborts-batch.md) | ✅ | ✅ | 一个文件失败让整批视频导入 0 条入库，只剩一句裸异常 |
| [BUG-2569](bugs/BUG-2569-video-import-inline-cover-blocks-scan.md) | ✅ | ✅ | 视频来源扫描内联抽封面：每文件最坏两段 30s ffmpeg，导入被拖成几十分钟 |
| [BUG-2568](bugs/BUG-2568-popup-headword-furigana-native-ruby.md) | ✅ | ✅ | 查词弹窗词头振假名未与基字居中对齐（应与 hoshi 一致） |
| [BUG-2567](bugs/BUG-2567-emby-ignores-recursive-enumeration.md) | ✅ | ✅ | Emby 兼容服务器忽略 Recursive/IncludeItemTypes 导致剧集库在影片页整库为空 |
| [BUG-2566](bugs/BUG-2566-popup-redirect-label-hides-definition.md) | ✅ | ✅ | OALDPE10 短语动词记录带「Redirected from」标签就被当成纯跳转记录藏掉（查 give up 看不到 OALDPE10 释义） |
| [BUG-2565](bugs/BUG-2565-video-collection-delete-subtitles.md) | ✅ | ✅ | 删视频/合集勾选「同时删除本地文件」时，同目录的外挂字幕文件不会被删除 |
| [BUG-2564](bugs/BUG-2564-game-hook-chars-not-live.md) | ✅ | ✅ | galgame hook 字数 500 字/60 秒才落库、不经 StudyClock，学习统计翻几行后仍为 0 |
| [BUG-2563](bugs/BUG-2563-swipe-longpress-sensitivity.md) | ✅ | ✅ | 滑动翻页灵敏度不足且设置项方向反了；长按选择不灵敏、没有高亮 |
| [BUG-2562](bugs/BUG-2562-ankiconnect-mine-keeps-dup-cooldown.md) | ✅ | ✅ | AnkiConnect 制卡成功不解除查重冷却，桌面上刚制好的卡也画不出 ✓ |
| [BUG-2561](bugs/BUG-2561-ios-mine-ledger-stale.md) | ✅ | ✅ | iOS 在 Anki 里删掉卡后 Fushi 仍画 ✓，没有任何纠正出口 |
| [BUG-2560](bugs/BUG-2560-ios-mine-check-late.md) | ✅ | ✅ | iOS 制卡后「已制卡 ✓」不刷新，要重新点词才出现 |
| [BUG-2559](bugs/BUG-2559-reader-gallery-illustrations-incomplete.md) | ✅ | ✅ | 阅读器插图画廊漏图且遮罩与书架不一致 |
| [BUG-2558](bugs/BUG-2558-audiobook-background-study-clock.md) | ✅ | ✅ | 后台播放有声书时统计不计时（媒体中心后台听书全程无统计写入方） |
| [BUG-2557](bugs/BUG-2557-android-gamepad-triggers-shoulder-keys.md) | ✅ | ✅ | Android 手柄 LT/RT 扳机永不到达 app、LB/RB 整屏滚动无执行体、未绑定 X/Y 被系统兜底成退格/空格 |
| [BUG-2556](bugs/BUG-2556-vn-progress-total-screen-only.md) | ✅ | ✅ | 视觉小说模式翻屏后阅读位置不落库，重开书回到章首 |
| [BUG-2555](bugs/BUG-2555-manga-online-lookup-waits-mining-page.md) | ✅ | ✅ | 在线漫画查词前串行等待制卡页物化 |
| [BUG-2554](bugs/BUG-2554-manga-lookup-no-highlight.md) | ✅ | ✅ | 漫画查词命中字不高亮 |
| [BUG-2553](bugs/BUG-2553-manga-popup-barrier-blocks-relookup.md) | ✅ | ✅ | 漫画查词弹窗开着时点另一个词只关栈不换词 |
| [BUG-2551](bugs/BUG-2551-interconnect-audiobook-zero-audio-package.md) | ✅ | ✅ | 互联同步有声书只过去字幕、音频丢失且永不重推 |
| [BUG-2550](bugs/BUG-2550-reader-stepper-label-truncated.md) | ✅ | ✅ | 阅读设置面板窄窗下 stepper 行标签被压成一个字 |
| [BUG-2549](bugs/BUG-2549-english-phrasal-verb-deinflection.md) | ✅ | ✅ | 英语短语动词的变形查不到原形（gave up / picked it up 还原不到 give up / pick up） |
| [BUG-2548](bugs/BUG-2548-collection-detail-drops-remote-members.md) | ✅ | ✅ | 合集详情页丢掉全部远端成员：行头 N 项、点进去只剩本地几本 |
| [BUG-2547](bugs/BUG-2547-shelf-remote-sort-ignored.md) | ✅ | ✅ | 书架排序忽略远端占位卡：host 下发的时刻不用、恒沉底 |
| [BUG-2546](bugs/BUG-2546-dict-script-window-scope.md) | ✅ | ✅ | 词典自带脚本第二次查词后失效：折叠字段点不开 |
| [BUG-2545](bugs/BUG-2545-toc-current-chapter-unmarked.md) | ✅ | ✅ | 阅读器导航「章节列表」不标当前章节 |
| [BUG-2544](bugs/BUG-2544-video-background-pause-no-resume.md) | ✅ | ✅ | 视频切到后台被暂停后回前台不自动续播 |
| [BUG-2543](bugs/BUG-2543-english-posless-yomitan-deinflection.md) | ✅ | ✅ | 英语无词性 Yomitan 词典的变形还原全部失效，且不规则形无还原规则 |
| [BUG-2542](bugs/BUG-2542-mobile-clip-export-silent-hang.md) | ✅ | ✅ | 手机端片段导出点了没反应：ffmpeg-kit 无界 await 挂死 + 分享被静默丢弃后仍报成功 |
| [BUG-2541](bugs/BUG-2541-ass-outline-per-char-overlap.md) | ✅ | ✅ | ASS 描边逐字叠画啃进相邻字填充、细描边被夹下限（字重随窗口变） |
| [BUG-2540](bugs/BUG-2540-ass-fax-shear-overwrites-rotation.md) | ✅ | ✅ | ASS \fax 切变覆盖 \frz 旋转矩阵项（招牌歪斜） |
| [BUG-2539](bugs/BUG-2539-ass-layer-zorder.md) | ✅ | ✅ | ASS Layer 不参与绘制 z 序（招牌盖住对白） |
| [BUG-2538](bugs/BUG-2538-ass-drawing-dropped.md) | ✅ | ✅ | ASS \p 矢量绘图被整条丢弃（招牌白底遮罩不画） |
| [BUG-2537](bugs/BUG-2537-ass-sign-hover-controls.md) | ✅ | ✅ | ASS 定位字幕落到静止鼠标下即唤出控制条、且随控制条上抬 |
| [BUG-2536](bugs/BUG-2536-audiobook-chapter-start-image-pause.md) | ✅ | ✅ | 有声书章首插图既不图片等待也不揭防剧透遮罩 |
| [BUG-2535](bugs/BUG-2535-audiobook-unmatched-cue-chapter-end.md) | ✅ | ✅ | 有声书章尾：最后一句匹配播完、下一句未匹配时不进入下一章 |
| [BUG-2534](bugs/BUG-2534-ios-gallery-topbar-under-status-bar.md) | ✅ | ✅ | iOS 插图册顶栏被状态栏 / 灵动岛压住，过滤 / 定位 / 关闭点不到 |
| [BUG-2533](bugs/BUG-2533-reader-status-clock-not-clickable.md) | ✅ | ✅ | 阅读器状态行/播放条的计时图标点不动，改成真正的 MD3 停续键 |
| [BUG-2532](bugs/BUG-2532-ios-ankimobile-mined-detection.md) | ✅ | ✅ | iOS AnkiMobile 不显示已制卡：加卡回跳的 x-success 被丢弃，isDuplicate 恒 false |
| [BUG-2531](bugs/BUG-2531-reader-status-row-separate-scrim.md) | ✅ | ✅ | 竖屏读数行自己另画一块遮罩：底栏遮罩看着缺了进度显示那一层高度 |
| [BUG-2530](bugs/BUG-2530-reader-header-fixed-width-compact-threshold.md) | ✅ | ✅ | 阅读器顶栏/读数按固定窗宽阈值折叠：横屏手机顶部还空着大半条，按钮却已折进 ⋮、读数被踢出播放条 |
| [BUG-2529](bugs/BUG-2529-audiobook-chapter-transition-stuck-on-nav-abort.md) | ✅ | ✅ | 跨章导航中止不解除跨章守卫，安卓切后台后上下句/高亮跟随永久失效 |
| [BUG-2528](bugs/BUG-2528-audiobook-panel-short-viewport.md) | ✅ | ✅ | 有声书面板在矮窗（手机横屏）下分段条以下的内容滚不出来 |
| [BUG-2527](bugs/BUG-2527-anki-source-marker-tag-pollutes-tags.md) | ✅ | ✅ | 制卡给每张卡挂冗余 fushi_source_ 哈希 tag 污染 Anki 标签栏 |
| [BUG-2526](bugs/BUG-2526-youtube-android-dash-60s-window-visionos.md) | ✅ | ✅ | YouTube 花絮/流媒体打不开或无声：android client DASH 流无 PO token 只放前 60 秒 |
| [BUG-2525](bugs/BUG-2525-reader-floating-chrome-gap-and-no-hover-reveal.md) | ✅ | ✅ | 悬浮控制栏：顶部常驻空带 + 控制栏不自动恢复 |
| [BUG-2524](bugs/BUG-2524-remote-collection-adoption.md) | ✅ | ✅ | 远端媒体下载后合集归属丢失 |
| [BUG-2523](bugs/BUG-2523-nyaa-comments-link-title.md) | ✅ | ✅ | 搜索资源丢集：nyaa 带评论的条目标题被抓成「1 comment」 |
| [BUG-2522](bugs/BUG-2522-manga-login-webview-blur-ui-scale.md) | ✅ | ✅ | manga-login-webview-blur-ui-scale |
| [BUG-2521](bugs/BUG-2521-reader-collection-volume-switch.md) | ✅ | ✅ | 阅读器章节列表 / 插图画廊缺少同合集卷切换 |
| [BUG-2520](bugs/BUG-2520-video-episode-panel-season-switcher.md) | ✅ | ✅ | 播放器「选集」面板对多季合集没有季切换 |
| [BUG-2519](bugs/BUG-2519-manga-ocr-chapter-rerun-replays-cache.md) | ✅ | ✅ | 作品页「识别本章」对已识别的章只回放旧结果，不重新识别 |
| [BUG-2518](bugs/BUG-2518-manga-ocr-detector-labels-int64-server.md) | ✅ | ✅ | 无头服务端漫画 OCR 第一页空指针：检测器 labels 只认 float |
| [BUG-2517](bugs/BUG-2517-manga-ocr-duplicate-text-block-nms.md) | ✅ | ✅ | 漫画 OCR 同一块文字在 manga.json 里写两次（NMS 文字两类互不抑制） |
| [BUG-2516](bugs/BUG-2516-manga-ocr-horizontal-block-hallucination.md) | ✅ | ✅ | 本地漫画 OCR 横排段落整段幻觉（扉页简介 / 人物介绍 / 作者栏） |
| [BUG-2514](bugs/BUG-2514-mihon-comico-magazine-comic-not-found.md) | ✅ | ✅ | コミコ源章节阶段报 Not Found |
| [BUG-2513](bugs/BUG-2513-manga-series-remove-from-bookshelf.md) | ✅ | ✅ | 漫画作品页加入书架后无法取消 |
| [BUG-2512](bugs/BUG-2512-manga-source-dropdown-same-name-languages.md) | ✅ | ✅ | 漫画发现页来源下拉与热门行同名多语言源分不清 |
| [BUG-2511](bugs/BUG-2511-cloudflare-partitioned-clearance-invisible-to-getcookies.md) | ✅ | ✅ | Windows 上 Cloudflare 的 Partitioned cf_clearance 对 CookieManager.getCookies 不可见，站点验证页永远不关 |
| [BUG-2510](bugs/BUG-2510-manga-empty-chapters-language-scope.md) | ✅ | ✅ | 在线漫画作品页空章节不解释源按语言过滤 |
| [BUG-2509](bugs/BUG-2509-asr-resegment-unclaimed-gaps.md) | ✅ | ✅ | 转录字幕对齐后 cue 边界落在词中（艦｜長、停｜船）：正文没被认领的缝让重切串断开 |
| [BUG-2508](bugs/BUG-2508-mac-reader-shift-hover-lookup-dead.md) | ✅ | ✅ | macOS 阅读器 Shift 悬停查词无反应（WebKit 只在 WKWebView 为最顶命中视图时才派发 mousemove） |
| [BUG-2507](bugs/BUG-2507-youtube-stream-bounded-range.md) | ✅ | ✅ | YouTube 直连流只接受有界 Range，libmpv/ffmpeg 无 Range 首请求 403 → 打不开 |
| [BUG-2506](bugs/BUG-2506-interconnect-book-progress-lww-no-conflict.md) | ✅ | ✅ | 互联书籍进度纯 LWW 无冲突判定：host 与 client 分叉时客户端被静默覆盖 |
| [BUG-2505](bugs/BUG-2505-remote-audiobook-entry-lost-after-book-only.md) | ✅ | ✅ | 互联只下到书没下到有声书后再无补拉有声书入口 |
| [BUG-2504](bugs/BUG-2504-dictionary-load-blocks-on-cloud-evicted-files.md) | ✅ | ✅ | 云盘「仅云端」词典文件让冷启动同步 FFI 装载无限期卡死 |
| [BUG-2503](bugs/BUG-2503-anki-note-dialog-stacking.md) | ✅ | ✅ | 已制卡候选与卡片查看器重复堆叠弹窗 |
| [BUG-2502](bugs/BUG-2502-video-source-review-playback.md) | ✅ | ✅ | 视频来源回看无法继续播放且导航使用阅读文案 |
| [BUG-2501](bugs/BUG-2501-card-source-root-url.md) | ✅ | ✅ | Windows 来源链接规范化后被错误判无效 |
| [BUG-2500](bugs/BUG-2500-integration-drive-uninstalls-app.md) | ✅ | ✅ | 集成测试成功后 flutter drive 清理卸载应用并删除私有数据 |
| [BUG-2499](bugs/BUG-2499-windows-toast-image-paths.md) | ✅ | ✅ | Windows 通知配图与头部图标不显示 |
| [BUG-2498](bugs/BUG-2498-miui-notification-permission-prompt-at-startup.md) | ✅ | ✅ | 退出新手引导即向系统申请通知权限，MIUI 权限界面崩溃连坐杀掉 Fushi |
| [BUG-2497](bugs/BUG-2497-manga-series-login-entry.md) | ✅ | ✅ | manga-series-login-entry |
| [BUG-2496](bugs/BUG-2496-cover-decode-invalid-image-data-nonatomic-writes.md) | ✅ | ✅ | 封面/图片文件非空但不可解码：写侧无校验、非原子直写，渲染侧无兜底当致命错误落盘 |
| [BUG-2495](bugs/BUG-2495-desktop-audio-warmup-timeout-tears-down-cold-player.md) | ✅ | ✅ | 桌面查词发音预热 2s 预算到期，反把正在冷启动的播放器拆掉（BUG-1015 复发） |
| [BUG-2494](bugs/BUG-2494-interconnect-dictionary-transfer-entry.md) | ✅ | ✅ | 互联页没有词典下载入口：显式词典传输动作跳过互联通道 |
| [BUG-2493](bugs/BUG-2493-ios-ankimobile-info-return-not-applied.md) | ✅ | ✅ | iOS AnkiMobile 回跳后牌组/笔记类型不刷新：x-success 未送达时无兜底、互联制卡包裹层静默丢弃回调 |
| [BUG-2492](bugs/BUG-2492-reader-first-visible-fallback-phantom-chars.md) | ✅ | ✅ | 分页首字探针兜底返章首 0 把整段前文计成已读 |
| [BUG-2491](bugs/BUG-2491-android-web-search-ignores-default-browser.md) | ✅ | ✅ | 安卓选区「网页搜索」无视默认浏览器跳自带浏览器 |
| [BUG-2490](bugs/BUG-2490-lyrics-original-text.md) | ✅ | ✅ | 歌词模式显示转录文本而非已匹配的原文 |
| [BUG-2489](bugs/BUG-2489-source-url-stale-windows-association.md) | ✅ | ✅ | 来源链接仍启动旧安装版Fushi |
| [BUG-2488](bugs/BUG-2488-lapis-source-leading-break.md) | ✅ | ✅ | Lapis来源模板更新残留前导空行 |
| [BUG-2487](bugs/BUG-2487-update-toast-icon-inapp.md) | ✅ | ✅ | Windows 更新 toast 无应用图标，app 新版本条目跳浏览器而非应用内更新 |
| [BUG-2486](bugs/BUG-2486-windows-itest-kills-preexisting-app.md) | ✅ | ✅ | Windows集成测试按build目录误杀用户已运行的应用 |
| [BUG-2485](bugs/BUG-2485-jellyfin-link-opens-services-root.md) | ✅ | ✅ | jellyfin-link-opens-services-root |
| [BUG-2484](bugs/BUG-2484-manga-percent-filename.md) | ✅ | ✅ | 漫画页文件名含裸百分号时翻页/选字/制卡全抛 Illegal percent encoding |
| [BUG-2483](bugs/BUG-2483-manga-library-settings-tab-wrong-destination.md) | ✅ | ✅ | manga-library-settings-tab-wrong-destination |
| [BUG-2482](bugs/BUG-2482-webkit-line-box-contain-zero-height-lines.md) | ✅ | ✅ | WebKit 上 BUG-2472 的 line-box-contain 把嵌套 inline / 空行行盒压成零高：目录列叠印、空行消失 |
| [BUG-2481](bugs/BUG-2481-manga-ocr-progress-boxes-update-all-sort.md) | ✅ | ✅ | 作品页 OCR 无进度显示；阅读器无识别范围显示；扩展无一键更新；源列表无按下载量排序 |
| [BUG-2480](bugs/BUG-2480-manga-login-import-from-browser-extension.md) | ✅ | ✅ | 漫画源登录：从系统浏览器（经 Fushi 扩展）导入已登录会话，不必在 app 内重登 |
| [BUG-2479](bugs/BUG-2479-manga-locked-chapter-login-guidance.md) | ✅ | ✅ | 锁定章节无登录引导；Android 无登录入口；登录页无前进后退；源列表无搜索 |
| [BUG-2478](bugs/BUG-2478-manga-webview2-ignores-app-proxy.md) | ✅ | ✅ | Windows 漫画源登录页/Cloudflare 页的 WebView2 不走 app 代理设置 |
| [BUG-2477](bugs/BUG-2477-manga-webview-cookie-env-mismatch.md) | ✅ | ✅ | Windows 漫画源登录页/Cloudflare 页的 CookieManager 与 WebView 不同环境，登录后「没有捕获到会话 cookie」 |
| [BUG-2476](bugs/BUG-2476-backup-import-progress-statistics-switches-hidden.md) | ✅ | ✅ | 备份导入对话框永不显示「进度」「统计」开关 |
| [BUG-2475](bugs/BUG-2475-backup-statistics-category-leaks-study-segments.md) | ✅ | ✅ | 备份取消勾选「统计」仍外泄 study_segments |
| [BUG-2474](bugs/BUG-2474-interconnect-online-manga-shelf.md) | ✅ | ✅ | 互联漫画架不显示对端的在线书架漫画 |
| [BUG-2473](bugs/BUG-2473-manga-download-all-subscription-download-center.md) | ✅ | ✅ | 作品页下载全部/自动识别/订阅自动下载，mokuro 队列并入持久任务表，下载中心分区 |
| [BUG-2472](bugs/BUG-2472-webkit-ruby-paragraph-first-line-growth.md) | ✅ | ✅ | WebKit 上首行含振假名的段落被撑高一截 |
| [BUG-2471](bugs/BUG-2471-reader-settings-live-engine-config.md) | ✅ | ✅ | 阅读器边距等设置改完不实时生效 |
| [BUG-2470](bugs/BUG-2470-reader-status-footer-inside-bottom-safe-area.md) | ✅ | ✅ | 阅读器状态行坐进系统底部安全区 |
| [BUG-2469](bugs/BUG-2469-reader-paged-bottom-font-size-band.md) | ✅ | ✅ | 分页布局底部多留一个字号的空带 |
| [BUG-2468](bugs/BUG-2468-reader-image-max-stale-on-chrome-insets.md) | ✅ | ✅ | 分页整页插图在 chrome inset 变化后被切成三段 |
| [BUG-2467](bugs/BUG-2467-reader-status-footer-duplicated-squeeze.md) | ✅ | ✅ | 挤压态底栏与状态行重复画同一串读数 |
| [BUG-2466](bugs/BUG-2466-reader-continuous-reveal-smooth-scroll-inflates-ledger.md) | ✅ | ✅ | 连续模式听书长距离平滑跟随滚动把途中视口计入阅读账本 |
| [BUG-2465](bugs/BUG-2465-reader-reanchor-frozen-when-page-hidden.md) | ✅ | ✅ | 页面隐藏时阅读器重锚旗永不清（rAF 冻结）位置与进度不落库 |
| [BUG-2464](bugs/BUG-2464-manga-online-download-first.md) | ✅ | ✅ | 在线漫画改为强制下载后才能看，删除在线直读与阅读期页图缓存 |
| [BUG-2463](bugs/BUG-2463-interconnect-download-drops-host-cover-timestamps.md) | ✅ | ✅ | 互联下载登记丢失 host 封面 / importedAt / completedAt |
| [BUG-2462](bugs/BUG-2462-video-fullscreen-resize-freeze.md) | ✅ | ✅ | 加载中进全屏画面冻结（引擎 resize 同步器目标钉死） |
| [BUG-2461](bugs/BUG-2461-manga-reader-inline-ocr-entries-removed.md) | ✅ | ✅ | 阅读器内 OCR 入口（整卷按钮/点击即识别/框选重识别）移除，OCR 只在阅读器外触发 |
| [BUG-2460](bugs/BUG-2460-popup-kanji-card-body-tap-lookup.md) | ✅ | ✅ | 查词弹窗汉字卡片读音/释义点词无反应 |
| [BUG-2459](bugs/BUG-2459-ios-ankimobile-callback-deeplink-home-push.md) | ✅ | ✅ | iOS AnkiMobile 回跳被引擎 deep linking 压出第二个 HomePage |
| [BUG-2458](bugs/BUG-2458-shelf-remote-multiselect.md) | ✅ | ✅ | 书架多选态点云书直接下载而非勾选 |
| [BUG-2457](bugs/BUG-2457-manga-ocr-beam-early-stopping.md) | ✅ | ✅ | 漫画 OCR beam search 按 early_stopping=false 实现与原版 generation_config 不符，退化图跑满 300 步既慢又编造 |
| [BUG-2456](bugs/BUG-2456-dict-link-furigana-query.md) | ✅ | ✅ | 词典正文链接点击查询词混入振假名，前缀扫描退化成首字汉字 |
| [BUG-2455](bugs/BUG-2455-interconnect-video-native-tls-trust.md) | ✅ | ✅ | 互联远端视频打不开：随包 libmpv 换 libcurl 后默认校验自签证书 |
| [BUG-2454](bugs/BUG-2454-scrape-image-language-ignores-locale.md) | ✅ | ✅ | 刮削图片语言写死中文，不看资料语言偏好 |
| [BUG-2453](bugs/BUG-2453-synthetic-hover-device-leak.md) | ✅ | ✅ | 视频播放页合成 hover 设备退出后不注销，库页中心卡片被幽灵指针悬停放大 |
| [BUG-2452](bugs/BUG-2452-desktop-mihon-cloudflare-challenge.md) | ✅ | ✅ | 桌面 Mihon 源被 Cloudflare 拦下时无法解题，源整个打不开 |
| [BUG-2451](bugs/BUG-2451-manga-global-search-ganma-fuzzy.md) | 🚧 | 🚧 | 全局搜索里 GANMA! 返回与关键词无关的作品（未复现为本仓 bug：源站服务端分词模糊匹配） |
| [BUG-2450](bugs/BUG-2450-manga-online-image-timeout-no-retry.md) | ✅ | ✅ | 在线漫画封面与页图超时或失败后没有退避重试、没有重刷入口、加载队列排队无超时 |
| [BUG-2449](bugs/BUG-2449-manga-ocr-job-dies-on-reader-exit.md) | ✅ | ✅ | 退出漫画阅读页会真停掉正在跑的整卷 OCR 任务 |
| [BUG-2448](bugs/BUG-2448-video-control-editor-slots-overlap.md) | ✅ | ✅ | 视频控制按键编辑器宽窗舞台各槽位互相重叠 |
| [BUG-2447](bugs/BUG-2447-macos-summary-focus-steals-shortcuts.md) | ✅ | ✅ | macOS 查词弹窗展开/折叠词典分组后全局快捷键失灵 |
| [BUG-2446](bugs/BUG-2446-ext-subtitle-drop-scope.md) | ✅ | ✅ | 浏览器扩展：任何网页拖文件都弹整屏「松开以加载字幕」 |
| [BUG-2445](bugs/BUG-2445-mihon-protobuf-not-registered.md) | ✅ | ✅ | Injekt 未注册 ProtoBuf 导致 5 个 protobuf 漫画源整源不可用 |
| [BUG-2444](bugs/BUG-2444-mihon-proxy-policy-selector-throws.md) | ✅ | ✅ | 宿主代理策略故障时 ProxySelector 抛异常导致 sidecar 堆耗尽、请求挂死到超时 |
| [BUG-2443](bugs/BUG-2443-settings-pane-seam-flat.md) | ✅ | ✅ | 设置页导航窗格与详情窗格之间那条分隔线两侧读不出窗格 |
| [BUG-2442](bugs/BUG-2442-activity-video-cover-landscape-slot.md) | ✅ | ✅ | 首页活动时间轴的视频缩略用横版槽，竖版海报被缩成模糊小条 |
| [BUG-2441](bugs/BUG-2441-video-reopen-black-screen.md) | ✅ | ✅ | video-reopen-black-screen |
| [BUG-2440](bugs/BUG-2440-ios-bottom-safearea-gap.md) | ✅ | ✅ | iOS 页面底部安全区留下一条不可用空白，滚动内容被硬切 |
| [BUG-2439](bugs/BUG-2439-popup-dismiss-instant-and-dock-full-width.md) | ✅ | ✅ | 关掉弹窗关闭动画后拖动仍跟手；底部停靠面板左右各缺 6px 不铺满 |
| [BUG-2438](bugs/BUG-2438-galgame-lookups-mined-as-book.md) | ✅ | ✅ | galgame 查词/制卡/收藏被记成 book 来源，游戏统计缺四个指标 |
| [BUG-2437](bugs/BUG-2437-stats-tabs-layout-not-unified.md) | ✅ | ✅ | 统计中心阅读 tab 独有页面级限宽，四个 tab 布局不统一 |
| [BUG-2436](bugs/BUG-2436-eink-popup-body-opacity-not-flattened.md) | ✅ | ✅ | 墨水屏弹窗只压了按钮 opacity，正文侧十几处静息半透明与亚像素位移漏网 |
| [BUG-2435](bugs/BUG-2435-dict-style-preview-missing-eink.md) | ✅ | ✅ | 词典样式预览不注入 eink class，墨水屏下预览与真弹窗不同源 |
| [BUG-2434](bugs/BUG-2434-reader-lookup-popup-loses-eink-theme.md) | ✅ | ✅ | 书内查词弹窗丢失墨水屏主题扩展，整个 html.eink 覆盖块失效 |
| [BUG-2433](bugs/BUG-2433-collection-rescrape-dead-end.md) | ✅ | ✅ | 合集右键重新刮削对单成员/无集号合集必然死胡同 |
| [BUG-2431](bugs/BUG-2431-discovery-hero-backdrop-cropped.md) | ✅ | ✅ | 发现页详情顶部 backdrop 被上下裁掉六成 |
| [BUG-2430](bugs/BUG-2430-discovery-failure-shows-raw-provider-id.md) | ✅ | ✅ | 发现页失败横幅印原始 provider id 且不分失败类型 |
| [BUG-2429](bugs/BUG-2429-opensubtitles-builtin-shown-disabled.md) | ✅ | ✅ | OpenSubtitles 内置密钥却显示已停用 |
| [BUG-2428](bugs/BUG-2428-dict-scan-inline-results.md) | ✅ | ✅ | 查词页源文本条点字压嵌套浮层，没有换下方的查词结果 |
| [BUG-2427](bugs/BUG-2427-desktop-library-header-top-gap.md) | ✅ | ✅ | 桌面端库页页头顶部留白过大（手机端修复未同步） |
| [BUG-2426](bugs/BUG-2426-side-panel-embed-self-attested.md) | ✅ | ✅ | 扩展 side-panel 的「是否被嵌入」由 URL 参数自证，省略参数即可绕过 #1295 全部加固 |
| [BUG-2425](bugs/BUG-2425-desktop-mihon-no-cookie-owner.md) | ✅ | ✅ | 桌面 Mihon 扩展无 cookie 所有者：需登录的源永远锁着 |
| [BUG-2424](bugs/BUG-2424-reader-cross-chapter-input-discarded.md) | ✅ | ✅ | 换章加载期滚轮输入被丢弃且跨章冷却窗锚在加载完成 |
| [BUG-2423](bugs/BUG-2423-sync-conflict-title-truncated.md) | ✅ | ✅ | 同步冲突卡片书名单行省略，同系列多条冲突只剩同一前缀无法分辨 |
| [BUG-2422](bugs/BUG-2422-settings-surface-ladder-flat.md) | ✅ | ✅ | 设置页页面底/导航窗格/卡片三层对比度仅1.05糊成一片（M3阶梯最挤段+全局关阴影） |
| [BUG-2421](bugs/BUG-2421-favorite-words-cross-device-gaps.md) | ✅ | ✅ | 收藏的单词跨端看不到：wire 丢归属 + 云同步绑死统计开关 + 备份按统计表删除 |
| [BUG-2420](bugs/BUG-2420-import-dialog-says-epub-for-18-formats.md) | ✅ | 🚧 | 书籍导入 UI 通篇写死 EPUB，实际支持 18 种格式 |
| [BUG-2419](bugs/BUG-2419-windows-pdf-import-hangs-pdfium-missing.md) | ✅ | ✅ | Windows PDF 导入永久卡在「导入 EPUB…」：pdfium.dll 从未进入安装包 |
| [BUG-2418](bugs/BUG-2418-popup-dismiss-animation-toggle.md) | ✅ | ✅ | 滑动关闭弹窗的动画只能靠开墨水屏模式关掉，没有独立开关 |
| [BUG-2417](bugs/BUG-2417-stat-session-collection-title.md) | ✅ | ✅ | 统计「最近会话」标题单行截断且不带合集名 |
| [BUG-2416](bugs/BUG-2416-reader-nested-popup-coordinate-space.md) | ✅ | ✅ | 阅读器嵌套查词混用屏幕与浮层坐标导致遮字 |
| [BUG-2415](bugs/BUG-2415-eink-popup-touch-instant-scroll.md) | ✅ | ✅ | 墨水屏瞬时滚动只接了滚轮，触摸拖动仍走原生惯性滚动 |
| [BUG-2409](bugs/BUG-2409-mihon-source-http-error.md) | ✅ | ✅ | Mihon 保留源站HTTP错误状态并区分桥接失败 |
| [BUG-2408](bugs/BUG-2408-mihon-filter-wire-codec.md) | ✅ | ✅ | Mihon 裸 FilterList 绕过类型化序列化导致选项对象报错 |
| [BUG-2407](bugs/BUG-2407-mihon-concrete-allocation-type.md) | ✅ | ✅ | Comic Days 筛选选项类型被转成 Object 导致 ArrayStoreException |
| [BUG-2406](bugs/BUG-2406-mihon-inlined-filter-constructor.md) | ✅ | ✅ | SchaleNetwork 内联筛选组构造器导致抽象类实例化失败 |
| [BUG-2405](bugs/BUG-2405-mihon-image-response-lifetime.md) | ✅ | ✅ | Mihon 图片响应在读取正文前因 Rx 退订关闭 Socket |
| [BUG-2404](bugs/BUG-2404-mihon-proxy-socket-uri.md) | ✅ | ✅ | Mihon 全局代理选择器误将 TCP socket URI 发送至 HTTP 策略端点 |
| [BUG-2403](bugs/BUG-2403-video-doubleclick-ignores-mouse-button.md) | ✅ | ✅ | 视频页双击判定不看鼠标按钮号，右键双击画面切全屏 |
| [BUG-2402](bugs/BUG-2402-mobile-library-layout.md) | ✅ | ✅ | 手机标签页头留白与筛选工具堆叠 |
| [BUG-2400](bugs/BUG-2400-remote-manga-empty-content.md) | ✅ | ✅ | 远端空漫画合集被标记为可下载内容 |
| [BUG-2399](bugs/BUG-2399-reader-chapter-stale-progress.md) | ✅ | ✅ | 小说跨章节晚到进度污染阅读字数和速度 |
| [BUG-2398](bugs/BUG-2398-anime-season-search.md) | ✅ | ✅ | 搜索在AniList故障时缺少动画续季 |
| [BUG-2397](bugs/BUG-2397-pitch-dedup-ignores-patterns-and-ipa.md) | ✅ | ✅ | 音调去重对 pattern 式音调与 IPA 完全不生效 |
| [BUG-2396](bugs/BUG-2396-stat-period-grid-phone-single-column.md) | ✅ | ✅ | 统计中心时段汇总卡在手机上只显示一列 |
| [BUG-2395](bugs/BUG-2395-mobile-nav-bar-too-tall.md) | ✅ | ✅ | 移动端底部导航栏过高未贴近底部 |
| [BUG-2393](bugs/BUG-2393-reader-audio-chapter-anchor.md) | ✅ | ✅ | 有声书恢复只定位章节却当作句子恢复成功 |
| [BUG-2392](bugs/BUG-2392-reader-audio-resume-priority.md) | ✅ | ✅ | 阅读进度异步快照在导航后仍写入位置与统计 |
| [BUG-2391](bugs/BUG-2391-windows-fullscreen-render-stall.md) | ✅ | ✅ | Windows视频退出全屏后画面停滞需拖动窗口恢复 |
| [BUG-2390](bugs/BUG-2390-audiobook-resume-priority.md) | ✅ | ✅ | 带有声书的小说仍让阅读位置覆盖音频位置 |
| [BUG-2388](bugs/BUG-2388-reader-webkit-empty-caret-restore.md) | ✅ | ✅ | WebKit竖排字符锚矩形为空导致重开回章首 |
| [BUG-2387](bugs/BUG-2387-reader-floating-header-covers-first-line.md) | ✅ | ✅ | 悬浮顶部工具栏压住正文首行（小窗/分屏下暴露） |
| [BUG-2386](bugs/BUG-2386-reader-context-cue-sentence.md) | ✅ | ✅ | 有声书扩展例句后字幕原句字段仍只收录当前句 |
| [BUG-2385](bugs/BUG-2385-reader-toc-anchor-jump-lands-chapter-start.md) | ✅ | ✅ | 目录里同一章的多个锚点条目全跳章首（章节跳转不准） |
| [BUG-2384](bugs/BUG-2384-reader-toc-rows-missing.md) | ✅ | ✅ | 阅读器目录章节列表显示不全（少行 / 整段消失） |
| [BUG-2383](bugs/BUG-2383-vn-m1-completion.md) | ✅ | ✅ | VN专属设置渐显与图片语义仍停在M0 |
| [BUG-2382](bugs/BUG-2382-reader-nav-autofocus-keyboard.md) | ✅ | ✅ | 移动端打开阅读器导航抽屉即自动弹出软键盘 |
| [BUG-2381](bugs/BUG-2381-aidoku-request-error-unreadable.md) | ✅ | ✅ | Aidoku 源报 error sending request，两层各抹掉一半原因，结构上不可诊断 |
| [BUG-2380](bugs/BUG-2380-ankidroid-create-deck-silent-failure.md) | ✅ | ✅ | AnkiDroid 建牌组/笔记类型失败被吞成成功，一键创建 Lapis 改选用户自己的牌组 |
| [BUG-2379](bugs/BUG-2379-ci-package-tests-hardcoded-list.md) | ✅ | ✅ | CI 的 Run package tests 循环写死五个包名，新包的测试在 CI 里一次都不会跑 |
| [BUG-2378](bugs/BUG-2378-nul-guard-scan-roots-hardcoded.md) | ✅ | ✅ | 裸 NUL 守卫的扫描根写死包清单，新包与 packages/*/test 全在扫描面之外 |
| [BUG-2377](bugs/BUG-2377-interconnect-401-says-login-expired.md) | ✅ | ✅ | 互联对端 401 被误报为「登录已过期，请重新登录」 |
| [BUG-2376](bugs/BUG-2376-video-exit-refresh-lag.md) | ✅ | ✅ | 从视频退出后库页刷新卡顿 |
| [BUG-2375](bugs/BUG-2375-asr-unusable-model.md) | ✅ | ✅ | ASR 模型文件损坏后永久卡死：Protobuf parsing failed 且无自愈路径 |
| [BUG-2374](bugs/BUG-2374-collection-cover-and-rescrape-entries-lost.md) | ✅ | ✅ | 合集丢失设置封面与重新刮削入口 |
| [BUG-2373](bugs/BUG-2373-android-stylus-idle-loses-hover-pressure-buttons.md) | 🚧 | 🚧 | 安卓平板触控笔闲置1-2分钟后悬停/压力/侧键全失效 |
| [BUG-2372](bugs/BUG-2372-gal-overlay-lookup-card-not-anchored-to-word.md) | 🚧 | 🚧 | 悬浮字幕查词弹窗没锚在被点的词上 |
| [BUG-2371](bugs/BUG-2371-gal-passthrough-block-interior-holes.md) | ✅ | ✅ | 穿透态点字幕文字有时仍透给游戏（行盒并集在块内部留 alpha 0 空洞） |
| [BUG-2370](bugs/BUG-2370-ankidroid-parallel-suffix-case.md) | ✅ | ✅ | AnkiDroid 并行版后缀大小写写错导致恒判未安装 |
| [BUG-2369](bugs/BUG-2369-local-episode-numbering-single-filename-gamble.md) | ✅ | ✅ | 本地目录集号靠单文件名赌数字位数，1-9 与 10+ 各错一半 |
| [BUG-2368](bugs/BUG-2368-duplicate-source-silent-toast.md) | ✅ | ✅ | 「设为常驻来源」选到已登记文件夹时只播裸路径 toast 就返回 |
| [BUG-2367](bugs/BUG-2367-subtitle-list-lookup-anchor.md) | ✅ | ✅ | 字幕列表查词：词换行到第二排时被查词弹窗遮住 |
| [BUG-2366](bugs/BUG-2366-mobile-ffmpeg-no-png-encoder.md) | ✅ | ✅ | 移动端 ffmpeg-kit 无 png 编码器，静图降级链把注定失败记成用户可见错误 |
| [BUG-2365](bugs/BUG-2365-gal-overlay-body-sinks-under-fullscreen-game.md) | ✅ | ✅ | galgame 全屏后台词浮窗正文窗沉到游戏底下（顶条还在、文字没了） |
| [BUG-2364](bugs/BUG-2364-vn-mouse-wheel.md) | ✅ | ✅ | VN模式鼠标滚轮被分页器能力门误拦截 |
| [BUG-2363](bugs/BUG-2363-reader-longpress-stationary-selection.md) | ✅ | ✅ | 小说长按必须额外拖动才进入文本选择 |
| [BUG-2362](bugs/BUG-2362-ios-exit-affordances.md) | ✅ | ✅ | iOS 多处页面/模态没有出口，进去就得重启 app |
| [BUG-2361](bugs/BUG-2361-siglus-eightarg-lookup-no-hit.md) | ✅ | ✅ | 八参数Siglus捕获台词后点击正文直接推进且无查词命中 |
| [BUG-2360](bugs/BUG-2360-siglus-child-delayed-attach.md) | ✅ | ✅ | Siglus启动器子进程绕过延迟附着并抢先LE初始化 |
| [BUG-2359](bugs/BUG-2359-siglus-lookup-consumed-click-without-hit.md) | 🚧 | ✅ | Siglus已入队查词点击偶发未发布命中且终结原因缺失 |
| [BUG-2358](bugs/BUG-2358-siglus-launcher-wait-handshake.md) | ✅ | ✅ | 启动菜单等待耗尽游戏注入握手期限 |
| [BUG-2357](bugs/BUG-2357-siglus-legacy-owner-publication-churn.md) | ✅ | ✅ | 旧版Siglus重复发布正文对象导致查词弹窗闪退 |
| [BUG-2356](bugs/BUG-2356-siglus-legacy-keyboard-hook-owner.md) | ✅ | ✅ | 旧版Siglus键盘状态接口被通用输入盾抢占 |
| [BUG-2355](bugs/BUG-2355-launcher-exit-locale-relaunch.md) | ✅ | ✅ | 启动器正常退出被误判转区崩溃并重复启动 |
| [BUG-2354](bugs/BUG-2354-launcher-lineage.md) | ✅ | ✅ | 启动器退出后丢失已确认的游戏进程谱系 |
| [BUG-2353](bugs/BUG-2353-locale-timezone-display-name.md) | ✅ | ✅ | 日语转区将时区ID误作本地化时区名称 |
| [BUG-2352](bugs/BUG-2352-siglus-system-version-locale.md) | ✅ | ✅ | Siglus旧版读取系统版本资源时日语转区仍被判定失败 |
| [BUG-2351](bugs/BUG-2351-gal-voice-companion-session-boundary.md) | ✅ | ✅ | 制卡伴音按重复事件编号混入旧会话语音 |
| [BUG-2350](bugs/BUG-2350-siglus-lookup-capture-frontier.md) | ✅ | ✅ | Siglus同句重绘前沿未消费时永久丢弃已入队查词点击 |
| [BUG-2349](bugs/BUG-2349-galgame-folded-typed-audio-ownership.md) | ✅ | ✅ | 折叠正文事件继承旧语音与带事件资源退回时间匹配 |
| [BUG-2348](bugs/BUG-2348-siglus-native-rollback-reenables-retained-hook.md) | ✅ | ✅ | Siglus NativeEcx 安装回滚后回退重启残留 Hook |
| [BUG-2347](bugs/BUG-2347-siglus-lookup-oversized-text-retains-old-target.md) | ✅ | ✅ | Siglus超容量新正文未撤销旧查词事件与点击目标 |
| [BUG-2346](bugs/BUG-2346-selected-thread-history-resource-pairing.md) | ✅ | ✅ | Windows线程历史回捞跳过已导出的精确事件语音配对 |
| [BUG-2345](bugs/BUG-2345-flutter-child-at-index-null.md) | 🚧 | 🚧 | Windows Flutter ChildAtIndex 枚举空子节点时访问冲突 |
| [BUG-2344](bugs/BUG-2344-siglus-ovk-member-identity.md) | ✅ | ✅ | Siglus OVK将采样数误当成员ID导致资源命名不唯一 |
| [BUG-2343](bugs/BUG-2343-siglus-voice-resource-without-dialogue-event.md) | 🚧 | ✅ | Siglus 语音资源缺少正文事件身份，配对依赖时间窗 |
| [BUG-2342](bugs/BUG-2342-siglus-lookup-layout-generation-as-text-event.md) | ✅ | ✅ | Siglus查词用几何代数冒充字幕事件ID导致制卡行与音频身份错误 |
| [BUG-2341](bugs/BUG-2341-siglus-ovk-export-failure-reported-captured.md) | ✅ | ✅ | Siglus OVK 导出失败仍报告已捕获 |
| [BUG-2340](bugs/BUG-2340-siglus-partial-redraw-retires-popup.md) | ✅ | ✅ | Siglus同句分批重绘错误撤销已打开词典 |
| [BUG-2339](bugs/BUG-2339-siglus-text-hook-ownership-race.md) | ✅ | ✅ | Siglus原生文本适配与Luna自动扫描争抢入口 |
| [BUG-2338](bugs/BUG-2338-locale-emulator-loader-list-sentinel.md) | ✅ | ✅ | Locale Emulator在早期模块初始化链表头上解引用导致Rewrite启动崩溃 |
| [BUG-2337](bugs/BUG-2337-windows-uia-flutter-host-crash.md) | 🚧 | 🚧 | Windows宿主在UIAutomation回调进入Flutter时访问冲突退出 |
| [BUG-2336](bugs/BUG-2336-geometry-snapshot-conflict-as-none.md) | ✅ | ✅ | Windows宿主将快照读取冲突误报为没有原生查词provider |
| [BUG-2335](bugs/BUG-2335-dictionary-expanded-column-version-collision.md) | ✅ | ✅ | 同版本数据库缺词典显式展开列导致启动空值崩溃 |
| [BUG-2334](bugs/BUG-2334-mobile-shader-tier-desktop-chain.md) | ✅ | ✅ | mobile-shader-tier-desktop-chain |
| [BUG-2333](bugs/BUG-2333-reader-favorite-coordinate-contract.md) | ✅ | ✅ | 收藏拖选范围与高亮及音频坐标混用 |
| [BUG-2332](bugs/BUG-2332-cloud-manga-content-sync.md) | ✅ | ✅ | 云盘同步后端完全不同步漫画（上传静默跳过、下载按 EPUB 导入失败） |
| [BUG-2331](bugs/BUG-2331-shift-hover-dedupe.md) | ✅ | ✅ | Shift 悬停同一单词重复查词 |
| [BUG-2330](bugs/BUG-2330-audiobook-multifile-position-no-file-index.md) | ✅ | ✅ | 多文件有声书持久化文件内毫秒无文件下标，重开恒落文件0 |
| [BUG-2329](bugs/BUG-2329-eink-toggle-no-reader-reinject.md) | ✅ | ✅ | 墨水屏开关不通知阅读器重注入正文样式 |
| [BUG-2328](bugs/BUG-2328-audiobook-resume-ignored-on-open.md) | ✅ | ✅ | 打开带有声书的书不按有声书进度定位，按播放才跳 |
| [BUG-2327](bugs/BUG-2327-library-search-skips-srt-remote.md) | ✅ | ✅ | 库页搜索漏过 SRT 有声书卡与远端占位卡 |
| [BUG-2326](bugs/BUG-2326-lyrics-mode-top-chrome.md) | ✅ | ✅ | 歌词模式没有顶栏，也没有回到阅读模式的入口 |
| [BUG-2325](bugs/BUG-2325-audiobook-follow-flips-back-one-page.md) | ✅ | ✅ | 有声书跟随播放时视口自己退回前一页，下一句又翻回来 |
| [BUG-2286](bugs/BUG-2286-episode-only-filenames-split-into-cards.md) | ✅ | ✅ | 文件名只剩集号时每集各成一张卡，整部番被拆成一堆分开的条目 |
| [BUG-2285](bugs/BUG-2285-fribb-tmdb-id-shape-misparsed.md) | ✅ | ✅ | Fribb 映射表的 themoviedb_id 是对象不是裸数字、TVDB 键是 tvdb_id，解析用错形状导致 TMDB id 恒为 null |
| [BUG-2284](bugs/BUG-2284-lookup-popup-instant-scroll.md) | ✅ | ✅ | 查词弹窗「瞬时滚动」开关对滚轮完全无效 |
| [BUG-2283](bugs/BUG-2283-eink-swipe-dismiss-animation.md) | ✅ | ✅ | 墨水屏模式：查词弹窗滑动关闭仍有滑出/弹回补间动画 |
| [BUG-2281](bugs/BUG-2281-dashboard-hover-frame.md) | ✅ | ✅ | 首页继续卡片悬停放大被列表裁剪 |
| [BUG-2280](bugs/BUG-2280-android-detach-retained-engine.md) | ✅ | ✅ | Android快速重开复用已关库引擎 |
| [BUG-2279](bugs/BUG-2279-rapid-reopen-mutex.md) | ✅ | ✅ | Windows快速重开未等待旧实例退出 |
| [BUG-2278](bugs/BUG-2278-ankidroid-live-target.md) | ✅ | ✅ | AnkiDroid识别与API实例缓存导致安装或启用后仍无法连接 |
| [BUG-2277](bugs/BUG-2277-ext-page-sentence.md) | ✅ | ✅ | 浏览器扩展查词/制卡不取页面所在句子 |
| [BUG-2276](bugs/BUG-2276-macos-reader-panel-transparent-barrier.md) | ✅ | ✅ | macOS 阅读设置/导航抽屉打开后点正文不关闭 |
| [BUG-2275](bugs/BUG-2275-cloudflare-challenge-proxy.md) | ✅ | ✅ | Cloudflare验证网页未继承手动代理 |
| [BUG-2274](bugs/BUG-2274-cloud-book-title-double-sanitize.md) | ✅ | ✅ | 云盘远端书标题未反解：书架去重二次 sanitize 成 %253A，本地已有的书仍显示为远端待下载 |
| [BUG-2273](bugs/BUG-2273-mihon-timeout-kills-other-requests.md) | ✅ | ✅ | 单个漫画源超时重启共享桥接并中断其它请求 |
| [BUG-2272](bugs/BUG-2272-outbound-proxy-native-images.md) | ✅ | ✅ | 公网图片及原生网络链路未继承应用代理 |
| [BUG-2270](bugs/BUG-2270-sidecar-ownership-record-failed-opaque.md) | ✅ | 🚧 | 刮削 sidecar 报「文件已写入，但所有权记录失败」但不给出真实异常，Cover Song Collection 三条无法定位根因 |
| [BUG-2269](bugs/BUG-2269-ankiconnect-multi-subaction-key.md) | ✅ | ✅ | AnkiConnect multi 子 action 缺 key：配置 apiKey 时所有批量写被整批拒绝 |
| [BUG-2268](bugs/BUG-2268-mal-ambiguity-blocks-tmdb-fallback.md) | ✅ | ✅ | MAL 主源歧义即终止识别链，TMDB 兜底永远不被询问，中文目录名整批记成待确认 |
| [BUG-2267](bugs/BUG-2267-coreaudio-download-errors.md) | ✅ | ✅ | CoreAudio下载失败被误报为qBittorrent推送失败 |
| [BUG-2266](bugs/BUG-2266-import-no-subtitle-dead-end.md) | ✅ | ✅ | 选了音频没字幕点「导入」只提示不引导转录，用户以为语音模型选不中（Android 报告） |
| [BUG-2265](bugs/BUG-2265-android-audio-saf-cache-reference.md) | ✅ | ✅ | 安卓查词发音库把 SAF 缓存副本当成原文件引用 |
| [BUG-2264](bugs/BUG-2264-reopen-book-credits-landing-page.md) | ✅ | ✅ | 重复开关书落地页整页入账且写出零时长段 |
| [BUG-2263](bugs/BUG-2263-macos-mihon-chapters-not-loading.md) | 🚧 | 🚧 | macOS Mihon 章节列表加载不出来（未复现） |
| [BUG-2262](bugs/BUG-2262-macos-aidoku-partial-result-chapters-dropped.md) | ✅ | ✅ | macOS Aidoku 章节列表恒为空：桌面 runtime 丢弃 send_partial_result 回传的章节 |
| [BUG-2261](bugs/BUG-2261-reader-vn-live-style-css-dropped.md) | ✅ | ✅ | 阅读器视觉小说视图下纯CSS外观设置不实时生效 |
| [BUG-2260](bugs/BUG-2260-netflix-advisory-overlay-selector-drift.md) | ✅ | ✅ | Netflix 分级提示 overlay 改用 .watch-video--advisories-container，三处隐藏选择器全部静默失效；内置播放器换集重载后 chrome 隐藏丢失 |
| [BUG-2259](bugs/BUG-2259-macos-quit-no-exit-flush.md) | ✅ | ✅ | macOS Cmd+Q 退出不跑退出 flush（阅读位置/有声书进度/阅读统计丢最后一段） |
| [BUG-2258](bugs/BUG-2258-macos-video-retina-blur.md) | ✅ | ✅ | mac 视频在 Retina 上发虚：media_kit 按视频原生分辨率建纹理，放大交给 Flutter 双线性 |
| [BUG-2257](bugs/BUG-2257-manga-discovery-mal.md) | ✅ | ✅ | 漫画发现 AniList API 停用返回403，迁移MAL |
| [BUG-2256](bugs/BUG-2256-subtitle-pause-reveal-ignores-gate.md) | ✅ | ✅ | 关掉「悬停或点击显形」后，暂停仍会揭开被隐藏的字幕 |
| [BUG-2255](bugs/BUG-2255-reader-sentence-seek-dom-identity.md) | ✅ | ✅ | 正文从本句播放误取上一条字幕 |
| [BUG-2254](bugs/BUG-2254-jellyfin-fnos-x-emby-auth.md) | ✅ | ✅ | 飞牛影视 Jellyfin 兼容层要求 X-Emby-Authorization 认证头 |
| [BUG-2253](bugs/BUG-2253-gal-japanese-locale-auto-by-default.md) | ✅ | ✅ | 游戏日文转区默认自动，没选过就替用户改了启动方式 |
| [BUG-2252](bugs/BUG-2252-opensubtitles-key-stub-double-quotes.md) | ✅ | ✅ | CI 注入 OpenSubtitles key 生成双引号字面量，analyze 门必红 |
| [BUG-2251](bugs/BUG-2251-video-tracker-dispose-unawaited-write.md) | ✅ | ✅ | VideoWatchTracker.dispose 在 dispose 里发起无人 await 的 DB 写 |
| [BUG-2250](bugs/BUG-2250-reader-brightness-selector.md) | ✅ | ✅ | 阅读器主题卡遗漏日间跟随系统夜间选择器 |
| [BUG-2249](bugs/BUG-2249-reader-gallery-blur.md) | ✅ | ✅ | 插图画廊未同步正文图片模糊设置 |
| [BUG-2248](bugs/BUG-2248-audiobook-narrow-transport.md) | ✅ | ✅ | 有声书窄屏封面挤压播放按钮导致越界 |
| [BUG-2247](bugs/BUG-2247-audiobook-tab-scroll.md) | ✅ | ✅ | 有声书切换设置标签沿用章节滚动位置 |
| [BUG-2246](bugs/BUG-2246-discovery-anime-resource-category.md) | ✅ | ✅ | 发现资源搜索把TMDB动画当普通剧集且不能手动切换类型 |
| [BUG-2245](bugs/BUG-2245-browser-nested-popup-stack.md) | ✅ | ✅ | 浏览器嵌套查词没有按App保留父子弹窗层级 |
| [BUG-2244](bugs/BUG-2244-browser-nested-lookup-dismissal.md) | ✅ | ✅ | 浏览器嵌套查词点击泄漏给播放器导致查词窗关闭 |
| [BUG-2243](bugs/BUG-2243-browser-subtitle-open-position.md) | ✅ | ✅ | 浏览器字幕列表打开落在顶部而非当前时间附近 |
| [BUG-2242](bugs/BUG-2242-browser-queued-mine-state.md) | ✅ | ✅ | 浏览器制卡入队后加号恢复且缺少队列状态 |
| [BUG-2241](bugs/BUG-2241-browser-sentence-context-dismissal.md) | ✅ | ✅ | 浏览器调整上下文误关查词框并恢复播放 |
| [BUG-2240](bugs/BUG-2240-grammar-label-locale.md) | ✅ | ✅ | 词形变化标签未本地化且部分日语标签缺少说明 |
| [BUG-2239](bugs/BUG-2239-pack-failed-import-cleanup.md) | ✅ | ✅ | 推荐包导入失败后仍被启动清理删除 |
| [BUG-2238](bugs/BUG-2238-pack-delete-orphan-hidden.md) | ✅ | ✅ | 推荐包部分删除失败后残包入口消失 |
| [BUG-2237](bugs/BUG-2237-pack-delete-download-race.md) | ✅ | ✅ | 推荐包清理与续传缺少互斥 |
| [BUG-2236](bugs/BUG-2236-video-folder-organization.md) | ✅ | ✅ | 视频文件夹导入按文件名拆散难度合集 |
| [BUG-2235](bugs/BUG-2235-subtitle-hide-lookup-replay-reobscures.md) | ✅ | ✅ | 隐藏字幕在查词浮层重播时又被遮回去 |
| [BUG-2234](bugs/BUG-2234-download-task-unified-list.md) | ✅ | ✅ | 下载任务按来源分裂导致筛选排序遗漏且不能按合集折叠 |
| [BUG-2233](bugs/BUG-2233-video-manual-scrape-queue.md) | ✅ | ✅ | 手动重刮遇后台任务时全屏禁用且无法查看或撤回排队作品 |
| [BUG-2232](bugs/BUG-2232-nyaa-explicit-query.md) | ✅ | ✅ | Nyaa资源搜索会用隐藏别名替换或扩展明确查询词 |
| [BUG-2231](bugs/BUG-2231-anilist-api-disabled-mistaken-for-network-failure.md) | ✅ | ✅ | AniList 官方停用公开 API 时被显示成「连不上」并诱导用户去配代理 |
| [BUG-2230](bugs/BUG-2230-video-web-and-work-detail-loading-no-exit.md) | ✅ | ✅ | 网页流媒体页与作品详情页的加载态没有返回入口，且 init 异常无归宿 |
| [BUG-2229](bugs/BUG-2229-video-missing-resource-no-back.md) | ✅ | ✅ | 视频资源缺失态没有返回入口，进入后无法退出 |
| [BUG-2228](bugs/BUG-2228-reader-ledger-audiobook-reveal-turn-uncounted.md) | 🚧 | 🚧 | 听书自动翻页未计入读过字数（未复现） |
| [BUG-2227](bugs/BUG-2227-reader-ledger-close-settles-stale-unit.md) | ✅ | ✅ | 关书结算的是上次采样单元而非此刻可见页 |
| [BUG-2226](bugs/BUG-2226-reader-ledger-fail-navigation-discards-read-page.md) | ✅ | ✅ | 导航失败/兜底超时 discard 丢掉用户真读过的上一页 |
| [BUG-2225](bugs/BUG-2225-reader-ledger-same-chapter-jump-rebase.md) | ✅ | ✅ | 同章跳转被误判原位恢复，跳走前那页不结算 |
| [BUG-2224](bugs/BUG-2224-stat-summary-ratio-unbounded.md) | ✅ | ✅ | 统计环比无上限显示 ↑9999900% |
| [BUG-2223](bugs/BUG-2223-stat-heatmap-absolute-levels.md) | ✅ | ✅ | 热力图档位按窗口最大值线性分级，单日爆量后其余全落最浅档 |
| [BUG-2222](bugs/BUG-2222-pdf-reader-never-add-pages.md) | ✅ | ✅ | PDF 阅读器从不 addPages，页数统计恒 0 |
| [BUG-2221](bugs/BUG-2221-aggregate-sync-leaks-game-segments.md) | ✅ | ✅ | 聚合同步/备份不按 mediaKind 过滤，游戏段跨端外流 |
| [BUG-2220](bugs/BUG-2220-study-tombstone-clock-skew.md) | ✅ | ✅ | 统计墓碑用本机墙钟直比对端 updatedAt 且本机碑只进不出 |
| [BUG-2219](bugs/BUG-2219-stat-pages-stale-window-across-midnight.md) | ✅ | ✅ | 统计页跨午夜后聚合窗口与卡片谓词不一致 |
| [BUG-2218](bugs/BUG-2218-reader-stats-dialog-cph-threshold.md) | ✅ | ✅ | 阅读器统计浮层今日/累计速度不套最小样本门槛 |
| [BUG-2217](bugs/BUG-2217-study-clock-cross-hour-addchars-zero-segment.md) | ✅ | ✅ | 跨小时瞬间 addChars 产出 0 时长字数段 |
| [BUG-2216](bugs/BUG-2216-reading-stats-book-identity-split.md) | ✅ | ✅ | 删书/同名书时按书统计分裂成两条同名条目 |
| [BUG-2215](bugs/BUG-2215-clear-study-segments-no-tombstone.md) | ✅ | ✅ | 清空全部统计不立墓碑，多端同步整批复活 |
| [BUG-2214](bugs/BUG-2214-study-segment-upsert-ignores-tombstone.md) | ✅ | ✅ | 删该媒体统计时仍在跑的时钟回写段使整块墓碑出局 |
| [BUG-2213](bugs/BUG-2213-reader-idle-timeout-snapshot.md) | ✅ | ✅ | 阅读空闲门分钟数在建时钟时快照，阅读中改设置不生效 |
| [BUG-2212](bugs/BUG-2212-reader-lyrics-mode-no-touch.md) | ✅ | ✅ | 歌词模式听书播放态不喂空闲门，听一小时只计 10 分钟 |
| [BUG-2211](bugs/BUG-2211-study-clock-start-stale-idle.md) | ✅ | ✅ | StudyClock.start 不重置空闲基准，回前台后首页阅读被空闲门拒绝 |
| [BUG-2210](bugs/BUG-2210-reader-paused-clock-still-counts-chars.md) | ✅ | ✅ | 手动暂停计时期间翻页仍 addChars 产出 0 时长字数段 |
| [BUG-2209](bugs/BUG-2209-reader-ensure-clock-restarts-after-lifecycle-stop.md) | ✅ | ✅ | 后台听书跟随经 _ensureStudyClock 重启已停表时钟 |
| [BUG-2208](bugs/BUG-2208-reader-modal-open-keeps-clock.md) | ✅ | ✅ | 阅读器外观/目录/搜索等面板打开期间阅读时钟照跑 |
| [BUG-2207](bugs/BUG-2207-reader-reload-poll-unguarded.md) | ✅ | ✅ | 重载在飞时 10s 进度轮询不门控，瞬态 atEnd 可把本章剩余计入 |
| [BUG-2206](bugs/BUG-2206-reader-restore-clears-read-credit.md) | ✅ | ✅ | 重排/宽变/模式切换恢复完成无条件清零令牌桶额度致漏计 |
| [BUG-2205](bugs/BUG-2205-reader-paged-style-reanchor-page-drift.md) | ✅ | ✅ | 分页模式缩字号/减边距后 ±1 页 hint 保原页，位置前漂一页并被计入字数 |
| [BUG-2204](bugs/BUG-2204-srt-cue-tail-overlap-jumps-to-later-sentence.md) | ✅ | ✅ | 听书 ASR 字幕前句多吃下一句首字，后句跳到远处同前缀句、中间十几句全未匹配 |
| [BUG-2203](bugs/BUG-2203-update-installer-self-kill-taskkill-tree.md) | ✅ | ✅ | 应用内更新静默失败：安装器被自己的 taskkill /T 连同祖先树一起杀掉，且被误诊为 app_mutex_running |
| [BUG-2202](bugs/BUG-2202-clip-export-tx3g-unplayable-in-im.md) | ✅ | ✅ | 内封 tx3g 字幕轨让导出的片段在 QQ 等 IM 里整个不可播 |
| [BUG-2201](bugs/BUG-2201-video-pending-scrape-has-no-visible-surface.md) | ✅ | ✅ | 待确认身份的作品在视频页零提示用户无从知道要去确认 |
| [BUG-2200](bugs/BUG-2200-clip-export-moov-at-tail-qq-cannot-play.md) | ✅ | ✅ | 导出的视频片段 moov 在文件末尾，QQ 等 IM 判无法播放 |
| [BUG-2199](bugs/BUG-2199-scrape-sweep-process-once-misses-new-imports.md) | ✅ | ✅ | 自动补刮以进程为幂等键致本会话新入库作品永不补刮 |
| [BUG-2198](bugs/BUG-2198-subtitle-hide-pause-reveal.md) | ✅ | ✅ | 隐藏字幕在暂停/查词时不恢复显示 |
| [BUG-2197](bugs/BUG-2197-asr-isolate-android-ffmpeg-kit-event-channel.md) | ✅ | ✅ | Android 上 ASR 后台 isolate 因 ffmpeg_kit 订阅 EventChannel 崩溃 |
| [BUG-2196](bugs/BUG-2196-reader-newline-splits-sentence.md) | ✅ | ✅ | 阅读器把源码换行当句子分隔符，制卡拿到半截句、音频漏词 |
| [BUG-2195](bugs/BUG-2195-ankidroid-parallel-build-invisible.md) | ✅ | ✅ | AnkiDroid 并行版（com.ichi2.anki.A）不被识别、权限框从不弹出 |
| [BUG-2194](bugs/BUG-2194-youtube-caption-track-cap-drops-original.md) | ✅ | ✅ | 扩展 YouTube 轨枚举被 12 条上限截掉原语言英语轨 |
| [BUG-2193](bugs/BUG-2193-backup-export-drops-all-dicts-on-one-ghost-row.md) | ✅ | ✅ | 本地备份导出：一条幽灵词典元数据行让全部词典静默不打包 |
| [BUG-2192](bugs/BUG-2192-netflix-clip-black-border.md) | ✅ | ✅ | 网飞录屏制卡的动图/静帧四周带播放器黑边 |
| [BUG-2191](bugs/BUG-2191-netflix-ttml-ruby-reading-leaks-into-cue.md) | ✅ | ✅ | 网飞 TTML 振假名读音混进字幕正文与制卡句子 |
| [BUG-2190](bugs/BUG-2190-anki-gaiji-alt-text-overlap.md) | ✅ | ✅ | 制卡释义外字退化 alt 文本沿用图片盒几何与正文重叠 |
| [BUG-2189](bugs/BUG-2189-netflix-batch-mine-word-audio-token-expired.md) | ✅ | ✅ | 网飞批量制卡单词音频落空：入队冻结的短命 token URL 生成时已过期 |
| [BUG-2188](bugs/BUG-2188-dict-download-failure-reason-swallowed.md) | ✅ | ✅ | 词典下载失败原因被吞：单行标题截断 + 摘要措辞错成导入失败 + 无镜像回退 |
| [BUG-2187](bugs/BUG-2187-custom-theme-reader-colors-dead.md) | ✅ | ✅ | 自定义主题的正文/背景/选区/链接色在阅读器里永远不生效（key 严格等值 + 读已停写的旧扁平偏好） |
| [BUG-2170](bugs/BUG-2170-netflix-batch-intro-overlay.md) | ✅ | ✅ | Netflix 批量自动制卡切集后把片头年龄分级 overlay 录进卡片 |
| [BUG-2169](bugs/BUG-2169-sync-non-drive-transient-no-retry.md) | ✅ | ✅ | 非 Google Drive 云后端瞬时网络错误零重试 |
| [BUG-2168](bugs/BUG-2168-cf-download-redirects-to-github.md) | ✅ | ✅ | 下载页选 Cloudflare 镜像却被 302 到 GitHub |
| [BUG-2167](bugs/BUG-2167-windows-exit-abort-gamepads-static-thread.md) | ✅ | ✅ | Windows 每次退出 fail-fast 崩溃 0xc0000409：gamepads 全局对象析构 joinable std::thread |
| [BUG-2166](bugs/BUG-2166-lookup-popup-border-hidden-by-webview.md) | ✅ | ✅ | 查词浮层四边描边被 WebView 盖住（只剩顶栏和圆角弧可见） |
| [BUG-2165](bugs/BUG-2165-pack-download-no-visible-progress.md) | ✅ | ✅ | 推荐包后台下载没有任何看得见的地方，半截包重启后既看不见也续不上 |
| [BUG-2164](bugs/BUG-2164-asr-pcm-mov-chapter-track-noise.md) | ✅ | ✅ | ASR PCM 抽取 mov 容器混入章节 text 轨，奇数字节标题的整章解成白噪声 |
| [BUG-2163](bugs/BUG-2163-asr-match-start-anchor-colophon.md) | ✅ | ✅ | ASR 字幕匹配起点被片头出版社名钉到书尾版权页，整本匹配率 0% |
| [BUG-2162](bugs/BUG-2162-schema-drift-v95-missing-columns.md) | ✅ | ✅ | 用户库 user_version=95 却缺 v52/v57/v87/v88 台阶产物，导入书撞 epub_books 无 language 列 |
| [BUG-2161](bugs/BUG-2161-mdx-loose-asset-scan-and-size-limits.md) | 🚧 | 🚧 | MDX 松散资源两条上限缺口：img src 只扫前 50 条词条、zip 全取无总量上限 |
| [BUG-2160](bugs/BUG-2160-mdx-import-oom-ios.md) | ✅ | ✅ | iOS 导入大 MDX 词典闪退：整本词典在内存里物化，jetsam 直接杀进程 |
| [BUG-2159](bugs/BUG-2159-netflix-ext-mine-audible-playback.md) | ✅ | ✅ | 网飞扩展批量制卡期间扬声器出声 |
| [BUG-2158](bugs/BUG-2158-dict-collapse-missing-explicit-expand-state.md) | ✅ | ✅ | 词典折叠只有两个态：点「展开」对自动展开窗口外的词典毫无反应 |
| [BUG-2157](bugs/BUG-2157-plain-mode-inline-fs-overrides-user-font-size.md) | ✅ | ✅ | 关闭尊重字幕自带样式后行内 fs 仍覆盖用户字号，字号滑块整条失效 |
| [BUG-2156](bugs/BUG-2156-video-subtitle-list-font-cap-too-low.md) | ✅ | ✅ | 字幕列表字号上限还是不够（BUG-878 抬到 2.0× 后的第二次反馈） |
| [BUG-2155](bugs/BUG-2155-anki-pitch-tags-overflow-card-header.md) | ✅ | ✅ | 音标标签框撑爆卡头：60dvw 视口上限 + 单行不换行，窄卡上把封面顶出视口 |
| [BUG-2154](bugs/BUG-2154-gal-lookup-verified-unreachable.md) | ✅ | ✅ | 内嵌查词对每个游戏都恒需手动「确认点击风险」：shield 的 Verified 状态在 hook 里无任何生产者、结构上不可达 |
| [BUG-2153](bugs/BUG-2153-gal-exe-level-identity-gates.md) | ✅ | ✅ | galgame 引擎身份判据绑死单个 exe（文件名/SHA-256/硬编码 RVA），改名或换版本即整个 adapter 不被认领 |
| [BUG-2152](bugs/BUG-2152-anki-mined-ipa-duplicated.md) | ✅ | ✅ | 英语制卡音标重复两遍 —— 同一 PitchEntry 的 transcriptions 数组内没有去重 |
| [BUG-2151](bugs/BUG-2151-anki-pitch-tags-ol-markup.md) | ✅ | ✅ | Anki 卡片音标黑框巨大且无分隔符 —— popup.js 产出 `<ol>`，Lapis `#pitch-tags` 样式契约是 `ul` |
| [BUG-2150](bugs/BUG-2150-ios-ankimobile-pasteboard-read-inactive.md) | ✅ | ✅ | iOS AnkiMobile 配置回传读不到剪贴板：URL 回调跑在 .inactive 阶段 |
| [BUG-2149](bugs/BUG-2149-gal-adapter-diagnostics-write-only.md) | ✅ | ✅ | AdapterDiagnostics 是只写接口：运行期没有消费方，任何引擎都读不出 adapter 是否命中并安装 |
| [BUG-2148](bugs/BUG-2148-korean-deinflection-never-fires.md) | ✅ | ✅ | 韩语词形还原一条都点不着火：ko.json 用兼容字母而引擎不拆谚文，划词只剩 1 个音节 |
| [BUG-2147](bugs/BUG-2147-mdx-loose-sibling-assets-dropped.md) | ✅ | ✅ | MDX 松散兄弟资源（sound.png / 图标字体）从不进 media store，发音按钮渲染成 0x0 破图 |
| [BUG-2146](bugs/BUG-2146-episode-in-season-block.md) | ✅ | ✅ | 括号块内「季 - 集」形态解不出集数，下载任务报 unable to determine episode number |
| [BUG-2145](bugs/BUG-2145-gal-kirikiri2-no-export-table-and-late-loadlibrary-hook.md) | ✅ | ✅ | KiriKiri2 无导出表 + 插件早于 LoadLibrary hook link：两条 exporter 路径同时静默落空，游戏内查词整条不装 |
| [BUG-2144](bugs/BUG-2144-gal-kirikiri2-bcb-exception-escapes-msvc-catch.md) | ✅ | ✅ | KiriKiri2/BCB 上 TJS 抛的 Borland 异常穿透 MSVC catch(...)，注入的每帧求值把游戏打成致命错误框并强制写快速存档 |
| [BUG-2143](bugs/BUG-2143-attached-status-without-reason-undiagnosable.md) | ✅ | 🚧 | attached 状态机十二处 `needsRiskAcceptance` / `needsCalibration` / `waitingForBodyThread` 不带 reason，真机上无法定位是哪条分支 |
| [BUG-2142](bugs/BUG-2142-attached-provider-claim-livelock.md) | ✅ | ✅ | 被抢占的旧轮次撤回 attached provider 认领，与注入侧 registry 形成活锁 |
| [BUG-2141](bugs/BUG-2141-attached-risk-accepted-but-status-traps.md) | ✅ | 🚧 | profile 里风险已接受时 `needsRiskAcceptance` 变成死局：不生成 request、按钮不渲染、也没有恢复触发点 |
| [BUG-2140](bugs/BUG-2140-attached-first-lookup-disarms-shield-click-passes-through.md) | — | ✅ | 第一次查词后 attached 表面再也武装不起来，之后每次点击都穿透并推进剧情 |
| [BUG-2139](bugs/BUG-2139-attached-body-thread-recovery-edge-only.md) | ✅ | ✅ | attached 从 `waitingForBodyThread` 的恢复只挂在「正文从无到有」这一次性边沿上 |
| [BUG-2138](bugs/BUG-2138-attached-dwrite-baseline-breaks-japanese-clusters.md) | ✅ | 🚧 | attached 子面 DirectWrite 基线硬编码 0.8em，日文正文必然上溢版面框，字形簇永远建不出来 |
| [BUG-2137](bugs/BUG-2137-attached-noglyphclusters-withdraws-claim.md) | ✅ | ✅ | attached 子面回 `noGlyphClusters` 时撤回了跨轮次共享的 provider 认领，与 BUG-2142 是同一个活锁的另一道门 |
| [BUG-2136](bugs/BUG-2136-hunex-body-glyph-coords-are-logical-layer-local.md) | ✅ | ✅ | WoH 正文字形 render x/y 是「1920×1080 逻辑空间的文本层局部坐标」，客户区映射已实测成立，只差层原点 |
| [BUG-2135](bugs/BUG-2135-hunex-body-render-has-no-compose-layer.md) | ✅ | 🚧 | WoH 正文渲染没有合成层，HUNEX 几何模型的三级 compose 假设不成立 |
| [BUG-2134](bugs/BUG-2134-hunex-compose-wrapper-anchor-never-called.md) | ✅ | ✅ | HUNEX 投影链的 compose wrapper 锚点在 WoH 上从未被调用，整条几何证据无从产生 |
| [BUG-2133](bugs/BUG-2133-hunex-deferred-selected-read-masks-failure.md) | ✅ | ✅ | HUNEX 延迟选中文本读的空窗口覆盖掉第一次读的真实失败码，且候选计数被丢弃无法分型 |
| [BUG-2132](bugs/BUG-2132-hunex-projection-chain-diagnostic-blind-spots.md) | ✅ | ✅ | HUNEX 投影链段 3/段 4 的拒绝路径无诊断，真机读不出断在哪一环 |
| [BUG-2131](bugs/BUG-2131-hunex-loopback-ack-timeout-kills-text-hook.md) | ✅ | ✅ | native loopback allow 的确认超时中止注入，导致 LunaHook 文本 hook 永不安装 |
| [BUG-2130](bugs/BUG-2130-gal-resource-late-pending-loopback-freeze-wait.md) | ✅ | ✅ | game_resource 行先 pending 后被资源匹配，制卡仍白等一个被丢弃的 loopback 冻结窗 |
| [BUG-2129](bugs/BUG-2129-woh-hunex-realmachine-lookup-boundary.md) | 🚧 | 🚧 | 真机 WoH(HUNEX)合并构建:拉起/hook/音频/文本/风险确认均通过,原生几何 fail-closed 退到 attached 需标定 |
| [BUG-2128](bugs/BUG-2128-kirikiri-ingame-click-advances-no-card.md) | 🚧 | 🚧 | 真机:KiriKiri(Limelight)游戏内单击文字推进对白而非弹查词卡,悬停高亮正常 |
| [BUG-2127](bugs/BUG-2127-gal-mining-audio-before-utterance-settles.md) | ✅ | ✅ | 台词一出就制卡只拿到句子音频的开头（引擎 PCM 收敛 / loopback 冻结未收口） |
| [BUG-2126](bugs/BUG-2126-galgame-locale-launch-early-injection-kills-kirikiri.md) | ✅ | ✅ | 转区（Locale Emulator）拉起 + 早注入让 x86 KiriKiri 游戏进程随即死亡，退回附着才可用 |
| [BUG-2125](bugs/BUG-2125-gal-attached-popup-outside-click-passthrough.md) | ✅ | ✅ | attached 校准表面弹出的桌面查词卡点外关闭时点击透传给游戏推进台词 |
| [BUG-2124](bugs/BUG-2124-video-wall-hover-lift-lags-scroll.md) | ✅ | ✅ | 视频墙格滚动时放大态残留在已滚走的卡上 |
| [BUG-2123](bugs/BUG-2123-global-lookup-first-frame-topleft-flash.md) | ✅ | ✅ | app 外全局查词弹窗首帧先闪在屏幕左上角再飞到光标 |
| [BUG-2122](bugs/BUG-2122-pitch-duplicate-rows.md) | ✅ | ✅ | 音调区同一音调型被多本词典重复渲染成多行 |
| [BUG-2121](bugs/BUG-2121-gal-main-window-owned-by-hidden-vcl-owner.md) | ✅ | ✅ | FindGameMainWindow 排除所有有 owner 的窗口：BCB VCL 窗体被隐藏 TApplication own，KiriKiri2 查词安装 / exe 直取门 / overlay owner 整局静默失败 |
| [BUG-2120](bugs/BUG-2120-desktop-oauth-no-manual-link.md) | ✅ | ✅ | 桌面云盘 OAuth 登录无「复制链接/重开/取消」兜底，浏览器页失败只能等 5 分钟超时 |
| [BUG-2119](bugs/BUG-2119-sqlite-busy-statement-poisons-connection-exit-trap.md) | ✅ | ✅ | 视频页 Esc/返回退不出去：写语句 SQLITE_BUSY 后未 reset 毒化整条连接，退出被落库绑架 |
| [BUG-2118](bugs/BUG-2118-gal-kirikiri2-exporter-called-before-static-init.md) | ✅ | ✅ | 启动期过早调用 TVPGetFunctionExporter 抢在引擎静态构造之前，导出表随后被构造函数重置致插件链接全失败 |
| [BUG-2117](bugs/BUG-2117-shortcut-scope-order.md) | ✅ | ✅ | 快捷键设置页 scope 卡片顺序是枚举累加顺序而非通用→页面→设备 |
| [BUG-2116](bugs/BUG-2116-gal-classic-kag3-class-patch-invisible-to-instances.md) | ✅ | ✅ | 经典 KAG3 游戏内查词传感器给 TJS 类对象打补丁对实例永远不可见 |
| [BUG-2115](bugs/BUG-2115-kirikiri-voice-stream-filter-captures-se-bgm.md) | ✅ | ✅ | KiriKiri 资源流语音过滤按裸 .ogg/.opus 后缀把 SE/BGM/脚本当语音并配给旁白 |
| [BUG-2114](bugs/BUG-2114-kirikiri-direct-route-term-highlight-missing.md) | ✅ | ✅ | KiriKiri 直连路由下被查整词不高亮，只亮点击的单字 |
| [BUG-2113](bugs/BUG-2113-kirikiri-ingame-card-mining-text-generation-mismatch.md) | ✅ | ✅ | KiriKiri 点击载荷 text_generation 填成 TJS 提交序号，游戏内「+」制卡恒失败 |
| [BUG-2112](bugs/BUG-2112-gal-thread-picker-artifact-thread-looks-clean.md) | ✅ | ✅ | 游戏文本线程选择器把全伪影线程当干净线程展示，选中后永远 0 行且无提示 |
| [BUG-2111](bugs/BUG-2111-context-menu-hardwired-secondary-button.md) | ✅ | ✅ | 右键菜单硬绑鼠标次按钮，把动作绑到右键会双触发 |
| [BUG-2110](bugs/BUG-2110-dict-mass-import-startup-crash.md) | ✅ | ✅ | 一次性导入大量词典后启动转圈中途闪退 |
| [BUG-2109](bugs/BUG-2109-recommended-pack-never-deleted.md) | ✅ | ✅ | 推荐包 9.5GB zip 导入后永不删除（清理钩子挂在不再执行的引导页 initState） |
| [BUG-2108](bugs/BUG-2108-video-rewatch-counted.md) | ✅ | ✅ | 视频回放/重看被重复计入观看时长 |
| [BUG-2107](bugs/BUG-2107-onboarding-pack-pick-bare-filepicker.md) | ✅ | ✅ | 引导选本地包走裸 pickFiles：安卓整份复制进 cache，失败静默无提示 |
| [BUG-2106](bugs/BUG-2106-backup-validating-overlay-destroys-caller-route.md) | ✅ | ✅ | 备份 validating 遮罩换根摧毁调用方路由：引导选包后引导蒸发且无提示 |
| [BUG-2105](bugs/BUG-2105-fullscreen-episode-switch-mobile-orientation.md) | ✅ | ✅ | 移动端换集后掉出全屏：旧页 dispose 无条件放开横屏锁并清空系统栏回调 |
| [BUG-2104](bugs/BUG-2104-release-event-ships-debug-apk-on-formal.md) | ✅ | ✅ | 手动发 GitHub Release 会把 debug APK 捎带上正式版 |
| [BUG-2103](bugs/BUG-2103-video-editable-slots-dead-truth-source.md) | ✅ | ✅ | 视频控制条可编辑槽真相源零消费且与真实能力矛盾 |
| [BUG-2102](bugs/BUG-2102-video-volume-slot-order-ignored.md) | ✅ | ✅ | 视频底栏音量按钮的槽内顺序被渲染端丢弃：拖动无效 |
| [BUG-2101](bugs/BUG-2101-manga-reader-no-exit-on-load-failure.md) | ✅ | ✅ | 漫画阅读器加载失败时返回键一起消失：iOS 上无系统返回键 = 只能杀进程 |
| [BUG-2100](bugs/BUG-2100-ios-container-path-drift.md) | ✅ | ✅ | iOS 每次更新后全库绝对路径失效：书架全部「找不到书籍文件」 |
| [BUG-2099](bugs/BUG-2099-android-saf-mdx-greyed.md) | ✅ | ✅ | 安卓文件选择器把 .mdx/.dsl/.ifo/.ass 置灰选不中 |
| [BUG-2098](bugs/BUG-2098-ankidroid-permission-not-awaited.md) | ✅ | ✅ | AnkiDroid 权限申请不等结果 + 错误码域不通导致英文原文外泄 |
| [BUG-2097](bugs/BUG-2097-onboarding-pack-download-cancelled-on-leave.md) | ✅ | ✅ | 新手引导推荐包下载在离开向导时被静默取消，且没有任何看进度的地方 |
| [BUG-2096](bugs/BUG-2096-storage-category-detail-gap.md) | ✅ | ✅ | 存储页词典/书籍类目明细不覆盖总量 10.7GB 不可见 |
| [BUG-2095](bugs/BUG-2095-video-subtitle-hidden-no-hover-reveal.md) | ✅ | ✅ | 字幕隐藏后鼠标悬停/点击无法临时显形 |
| [BUG-2094](bugs/BUG-2094-secondary-subtitle-import-not-listed.md) | ✅ | ✅ | 导入的副字幕在字幕列表里消失，但画面仍在渲染它 |
| [BUG-2093](bugs/BUG-2093-subtitle-row-copy-check-vanishes.md) | ✅ | ✅ | 字幕列表行复制的 ✓ 反馈在播放头离开该行时提前消失 |
| [BUG-2092](bugs/BUG-2092-video-lookup-popup-title-bar-offset.md) | ✅ | ✅ | 视频页查词弹窗在 Windows 窗口模式整栈下移一个标题栏高压住被查词 |
| [BUG-2091](bugs/BUG-2091-video-subtitle-lookup-highlight.md) | ✅ | ✅ | 视频字幕查词后被查词在字幕上无高亮 |
| [BUG-2090](bugs/BUG-2090-overlay-hover-highlight-brush-leak.md) | ✅ | ✅ | overlay 悬浮高亮窗口类每次重建都漏一个 GDI brush |
| [BUG-2089](bugs/BUG-2089-inapp-mining-payload-bool-cast-crash.md) | ✅ | ✅ | 应用内制卡全部失败：「导出卡片失败: Invalid card data (payload parse failed): type 'String' is not a subtype of type 'bool?' in type cast」 |
| [BUG-2088](bugs/BUG-2088-release-notes-never-reach-update-dialog.md) | ✅ | ✅ | 正式版更新公告进不了应用内更新弹窗，用户看到的是一行占位符 |
| [BUG-2087](bugs/BUG-2087-sgre-looked-up-term-not-highlighted.md) | ✅ | ✅ | SGRE 游戏内查词点击后被查的词在台词里没有高亮：直连路径不把高亮区间发给 hook |
| [BUG-2086](bugs/BUG-2086-sgre-hover-glyph-highlight-missing.md) | ✅ | 🚧 | SGRE 游戏内查词鼠标悬浮在字上没有高亮反馈：只有 KiriKiri 在引擎图层画高亮 |
| [BUG-2085](bugs/BUG-2085-sgre-ingame-card-mining-text-generation-mismatch.md) | ✅ | ✅ | SGRE 游戏内卡片制卡恒失败：点击载荷 text_generation 填的是查词捕获代数而非文本行序号 |
| [BUG-2084](bugs/BUG-2084-gal-workbench-fold-breaks-on-interleaved-threads.md) | ✅ | ✅ | 工作台渐进折叠只看缓冲区尾巴，同句两次重绘之间被其它线程插队就断链 |
| [BUG-2083](bugs/BUG-2083-sgre-lookup-metrics-gate-pinned-to-4k.md) | ✅ | ✅ | SGRE 精确文本与查词几何只在 4K 全屏出现：台词面判据把行高钉死为 80，窗口模式 1080p 全断 |
| [BUG-2082](bugs/BUG-2082-gal-ingame-card-anchored-by-cap-height.md) | ✅ | ✅ | galgame 游戏内查词卡片翻到台词上方时按上限高度定位，实际卡片与台词之间留空隙 |
| [BUG-2081](bugs/BUG-2081-mihon-unit-reply-crash.md) | ✅ | ✅ | Mihon Android 通道 void 方法回 kotlin.Unit 触发 StandardMessageCodec 崩溃，Discover/Import 打开即崩 |
| [BUG-2080](bugs/BUG-2080-netflix-ext-mining-clip-timestamp-hardcoded-zero.md) | ✅ | ✅ | 浏览器扩展 Netflix 制卡的片段时间窗恒为 0，卡上永远显示不出时间 |
| [BUG-2079](bugs/BUG-2079-nyaa-search-missing-timeout.md) | ✅ | ✅ | NyaaClient.search 无超时，订阅检查可被单个慢响应挂住 |
| [BUG-2078](bugs/BUG-2078-texthooker-fastforward-fold-merges-sentences.md) | 🚧 | 🚧 | Ctrl 快进时渐进折叠把多句连同选项文本折成一条超长台词 |
| [BUG-2077](bugs/BUG-2077-web-video-mining-no-sentence.md) | ✅ | ✅ | 网页视频制卡：卡里没有例句、没有封面 |
| [BUG-2076](bugs/BUG-2076-leaf-structure-gate-reads-hooked-memory.md) | ✅ | ✅ | 白2 身份结构门扫的是被 LunaHook 改写过的进程内存，导致点击穿透+语音降级 |
| [BUG-2075](bugs/BUG-2075-macos-data-root-channel-unregistered.md) | ✅ | ✅ | macOS 更改数据位置失败：data_root_access 通道未注册 |
| [BUG-2074](bugs/BUG-2074-leaf-identity-latched-unmeasured-exe.md) | ✅ | ✅ | 白2 一次瞬时的 exe 摘要测量失败被钉成永久身份拒绝，整场语音降级 Loopback |
| [BUG-2073](bugs/BUG-2073-macos-icloud-data-root-rename-timeout.md) | ✅ | ✅ | macOS iCloud Documents 迁移到本地目录时 rename 超时并回滚 |
| [BUG-2072](bugs/BUG-2072-data-root-rollback-misses-inflight-plan.md) | ✅ | ✅ | 数据根迁移回滚：搬移途中抛错的 plan 从未进 done，已 rename 的顶层项随新根被删 |
| [BUG-2071](bugs/BUG-2071-data-root-rollback-skips-mixed-deferred-plan.md) | ✅ | ✅ | 数据根迁移回滚：混合 rename+copy 的选择性 plan 被整条跳过，已 rename 的顶层项随新根被删 |
| [BUG-2070](bugs/BUG-2070-kirikiri-wuopus-voice-degrades-to-loopback.md) | 🚧 | 🚧 | KiriKiri Z + wuopus 语音（ATRI）整句音频恒降级为系统混音 |
| [BUG-2069](bugs/BUG-2069-gal-mining-animation-shorter-than-sentence.md) | ✅ | ✅ | galgame 制卡动图固定 1.25 秒不覆盖整句语音 |
| [BUG-2068](bugs/BUG-2068-gal-engine-exact-thread-manual-select.md) | ✅ | ✅ | 引擎精确文本线程首次启动需手动选择 |
| [BUG-2067](bugs/BUG-2067-gal-workbench-folded-line-stale-words.md) | ✅ | ✅ | 工作台实时台词折叠后仍显示中间态前缀 |
| [BUG-2066](bugs/BUG-2066-gal-card-size-not-independent.md) | ✅ | ✅ | 游戏内查词卡尺寸不可独立配置，且上界用画布像素夹屏幕像素被系统性压小 |
| [BUG-2065](bugs/BUG-2065-gal-ingame-card-canvas-upscale.md) | ✅ | ✅ | 游戏内查词卡在放大运行的游戏里模糊且过大：直连覆盖窗被 1:1 闸门挡掉，回退成画布内位图合成 |
| [BUG-2064](bugs/BUG-2064-ios-share-position-origin.md) | ✅ | ✅ | iOS 截图分享缺 sharePositionOrigin 锚点导致 PlatformException |
| [BUG-2063](bugs/BUG-2063-dict-bundled-scripts-never-run.md) | ✅ | ✅ | 词典自带的 JS 从不执行 |
| [BUG-2062](bugs/BUG-2062-subtitle-workbench-scope-extra-row.md) | ✅ | ✅ | 字幕工作台作用域开关独占一行：挂在 AppBar.bottom 上，标题行右半边全空 |
| [BUG-2061](bugs/BUG-2061-subtitle-collection-download-all-not-pinned.md) | ✅ | ✅ | 合集字幕面板「下载全部」不贴底：两个 Flexible 分份额，用不满的部分落成死白 |
| [BUG-2060](bugs/BUG-2060-subtitle-collection-no-source-picker.md) | ✅ | ✅ | 「整个合集」字幕面板无法选取字幕：未绑 AniList 的合集不发首搜，来源选择区整块隐藏 |
| [BUG-2059](bugs/BUG-2059-mdd-empty-encoding-media-lost.md) | ✅ | ✅ | mdd 的 Encoding 为空时整个媒体库丢失 |
| [BUG-2058](bugs/BUG-2058-non-latin-script-chars-zero.md) | ✅ | ✅ | 非拉丁非CJK文字字数恒0：统计为0且章内进度退化成章号 |
| [BUG-2057](bugs/BUG-2057-subtitle-list-row-min-extent.md) | ✅ | ✅ | 字幕列表行高被历史固定行高 56×字号档钉死，单行（尤其英文译文）上下留白特别大 |
| [BUG-2056](bugs/BUG-2056-en-apostrophe-word-scan.md) | ✅ | ✅ | 英文缩合形/所有格查不到词：撇号被当扫描终点 + 撇号写法不归一 |
| [BUG-2055](bugs/BUG-2055-update-blocked-by-own-voice-hook.md) | ✅ | ✅ | 应用内更新被 Fushi 自己注入游戏的 voice hook 挡住，报错却称占用者为「非 Fushi 程序」 |
| [BUG-2054](bugs/BUG-2054-nested-lookup-anchor-multiline.md) | ✅ | ✅ | 嵌套查词弹窗锚在选区首行下方遮住跨行选区的第二行 |
| [BUG-2053](bugs/BUG-2053-yomitan-zip-wrapper-directory.md) | ✅ | ✅ | 带顶层文件夹的 Yomitan zip 导入失败 |
| [BUG-2052](bugs/BUG-2052-mdx-linked-css-name-mismatch.md) | ✅ | ✅ | MDX 附属 CSS 与 mdx 不同名时样式完全不生效 |
| [BUG-2051](bugs/BUG-2051-anki-open-in-anki-not-same-source.md) | ✅ | ✅ | 点已制卡 ↗ 在 Anki 中打开：反查判据与查重判据不同源，跨笔记类型的卡查不到 |
| [BUG-2050](bugs/BUG-2050-ocr-directml-availability-never-probed.md) | ✅ | ✅ | Windows OCR 从不探测 DirectML 可用性，每次任务白付一次注定失败的建会话 |
| [BUG-2049](bugs/BUG-2049-popup-disclosure-toggle-shifts-header.md) | ✅ | ✅ | 查词弹窗词典分组展开/收起时卡头位移且卡片凭空增高 |
| [BUG-2048](bugs/BUG-2048-galgame-hunex-native-structural-complexity.md) | 🚧 | 🚧 | HUNEX 原生适配层 9 处结构性复杂度待清（认知复杂度 55/44/43/40/35、24 字段类、13/12/8 参函数） |
| [BUG-2047](bugs/BUG-2047-gal-locale-auto-need.md) | ✅ | ✅ | 转区 auto 档把工程限制当判据：中文系统上 32 位游戏全转区，需要按证据判定是否需要 |
| [BUG-2046](bugs/BUG-2046-gal-luna-startup-deadlock.md) | ✅ | ✅ | 9/2 构建 fushi_voice_hook 与 LunaHook 装 hook 时同一临界区死锁：游戏启动无窗口（用户报「转区后 DLL 注入失败」） |
| [BUG-2045](bugs/BUG-2045-mihon-desktop-host-abi-drift.md) | ✅ | ✅ | 桌面 Mihon sidecar 用漫画源搜在线漫画报错（500） |
| [BUG-2044](bugs/BUG-2044-deletion-prompt-readd-arbitration.md) | ✅ | ✅ | 删除墓碑确认弹窗把本机删后重加的收藏句当成其他设备已删除 |
| [BUG-2043](bugs/BUG-2043-fullscreen-episode-switch-native-bounce.md) | ✅ | ✅ | 全屏换集先退再进原生全屏抖动、字幕列表丢失 |
| [BUG-2042](bugs/BUG-2042-grammar-tooltip-zoom-double-scaled.md) | ✅ | ✅ | 语法说明浮层定位未按内容 zoom 折算，zoom!=1 时双重缩放偏移 |
| [BUG-2041](bugs/BUG-2041-grammar-description-two-surfaces.md) | ✅ | ✅ | 语法说明有 hover 浮层和点击全屏卡片两套呈现，交互不统一 |
| [BUG-2040](bugs/BUG-2040-video-subtitle-list-steals-shortcuts.md) | ✅ | ✅ | 字幕列表打开后方向键等视频快捷键失效 |
| [BUG-2039](bugs/BUG-2039-popup-render-tail-jitter.md) | ✅ | ✅ | 查词弹窗渲染尾巴逐帧掉块、卡片跳位、高度反复变 |
| [BUG-2038](bugs/BUG-2038-grammar-description-not-localized.md) | ✅ | ✅ | 词形变化语法说明只有英文，未随界面语言本地化 |
| [BUG-2037](bugs/BUG-2037-grammar-tooltip-transparent.md) | ✅ | ✅ | 查词弹窗语法说明浮层背景半透明，透出下方词典正文 |
| [BUG-2036](bugs/BUG-2036-epub-guard-follows-plugin-symlink-loop.md) | ✅ | ✅ | 目录枚举守卫跟随 .plugin_symlinks 自指链，worktree 全量测试必崩两条 |
| [BUG-2035](bugs/BUG-2035-video-download-lease-tests-wallclock-flaky.md) | ✅ | ✅ | 下载租约续期测试对宿主调度抖动零容差，本机并发下必红 |
| [BUG-2034](bugs/BUG-2034-ocr-directml-fallback-utf8.md) | ✅ | ✅ | 本地漫画 OCR 因 DirectML 初始化失败 + native 错误串非 UTF-8 而整卷失败 |
| [BUG-2033](bugs/BUG-2033-header-leading-align.md) | ✅ | ✅ | 页头返回箭头与标题垂直未对齐 |
| [BUG-2032](bugs/BUG-2032-lua-scripts-unusable.md) | ✅ | ✅ | mpv Lua 脚本导入后不生效：Android libmpv 未编 Lua、导入不启用、脚本报错零诊断、osd-level=0 吞掉 osd_message |
| [BUG-2031](bugs/BUG-2031-mouse-binding-all-scopes.md) | ✅ | ✅ | 鼠标绑定只有部分动作/页面支持 |
| [BUG-2030](bugs/BUG-2030-video-keyboard-cue-skip-wakes-osc.md) | ✅ | ✅ | 键盘上/下一句字幕会把隐藏的控制条(OSC)整个弹出来 |
| [BUG-2029](bugs/BUG-2029-audiobook-download-only-audio.md) | ✅ | ✅ | 下载有声书只落孤立音频:成不了书且原因谎报 |
| [BUG-2028](bugs/BUG-2028-krkr-risk-acceptance-entry-focus-loss.md) | ✅ | ✅ | KRKR 风险确认入口在切回 Fushi 后消失 |
| [BUG-2027](bugs/BUG-2027-gal-native-input-admission-transaction.md) | 🚧 | 🚧 | Gal 原生查词风险未授权时仍吞输入，事务瞬态会拆半 |
| [BUG-2026](bugs/BUG-2026-hunex-capture-bridge-test-dead-and-racy.md) | ✅ | ✅ | hunex_gge_capture_bridge_test 的 79 条 assert 在 Release 下空跑，唤醒后 TestWorkerNeverReadsATornSnapshot 50% 概率红 |
| [BUG-2025](bugs/BUG-2025-galgame-assert-liveness-guard-unregistered.md) | ✅ | ✅ | generic_input_shield_test.cpp 的 47 条 assert 在 Release 下整批空跑（守卫写了但没接进 run_guards.ps1） |
| [BUG-2024](bugs/BUG-2024-hunex-single-click-lookup-passthrough.md) | 🚧 | ✅ | WoH/HUNEX 单击文字无法查词且点击穿透到游戏 |
| [BUG-2023](bugs/BUG-2023-torrent-ffi-listen-port-zero-ci-flake.md) | ✅ | ✅ | Windows 上 torrent session 偶发 listen_port=0 且连不出去：libtorrent 在 UDP bind 回 WSAEACCES 时丢掉整条 listen socket |
| [BUG-2022](bugs/BUG-2022-schema-v94-test-assertions-stale.md) | ✅ | ✅ | 刮削 P1 升 schema 到 94 但漏改 43 处测试断言，堆叠 PR 拿不到真单测门导致一路合进 develop |
| [BUG-2021](bugs/BUG-2021-libtorrent-ci-compile-gate.md) | ✅ | ✅ | libtorrent native 构建在 PR 阶段无编译门（Android 侧从未在 CI 编译过） |
| [BUG-2020](bugs/BUG-2020-identity-json-path-rebase-unregistered.md) | ✅ | ✅ | 刮削 P1 新增的 identityJson 两列漏登记 kPathRebaseColumns，合入即把 develop 打红 |
| [BUG-2019](bugs/BUG-2019-sgre-ingame-lookup-provider-admission.md) | ✅ | ✅ | SGRE 游戏内查词命中被原生提供者准入门静默丢弃 |
| [BUG-2018](bugs/BUG-2018-manga-7z-archive-mokuro-ignored.md) | ✅ | ✅ | RAR/CBR/CB7 漫画包内嵌与旁挂 mokuro OCR 不被识别 |
| [BUG-2017](bugs/BUG-2017-epub-selfclosing-script-empty-plaintext.md) | ✅ | ✅ | EPUB 自闭合 script 标签吞掉正文导致章节纯文本为空、有声书匹配率 0 |
| [BUG-2016](bugs/BUG-2016-galgame-gate-red-on-develop.md) | ✅ | ✅ | develop 上 galgame 守卫门长期红：engine-support.yaml 缺逗号 + dll_main 行数棘轮被 include 顶破 |
| [BUG-2015](bugs/BUG-2015-reader-continuous-chapter-scroll.md) | ✅ | ✅ | 连续阅读跨章由惯性误触且整页黑屏跳转 |
| [BUG-2013](bugs/BUG-2013-reader-vertical-scroll-height-ignores-scrollbar.md) | ✅ | ✅ | 竖排滚动模式 body 高度未扣水平滚动条，末行文字被裁 |
| [BUG-2012](bugs/BUG-2012-epub-opf-namespace-prefix.md) | ✅ | ✅ | 带 opf: 前缀的 OPF 导致 manifest/spine 解析为空、EPUB 导入失败 |
| [BUG-2011](bugs/BUG-2011-clip-export-container-portability.md) | ✅ | ✅ | 视频片段导出产物只有 mpv 能播，进度条显示整集时长 |
| [BUG-2010](bugs/BUG-2010-work-detail-foreground-rebuild-flash.md) | ✅ | ✅ | 作品资料页一拉到前台就闪回加载态 |
| [BUG-2009](bugs/BUG-2009-desktop-wheel-scroll-speed-halved.md) | ✅ | ✅ | 桌面滚轮平滑修复把滚动速度砍半 |
| [BUG-2008](bugs/BUG-2008-subtitle-collection-panel-guessed-identity.md) | ✅ | ✅ | 合集字幕批量搜索只用合集名与裸 anilistId，无视已刮削的规范身份 |
| [BUG-2007](bugs/BUG-2007-organize-multi-movie-extras-swallow.md) | ✅ | ✅ | 多部电影一个种子时仅最大文件算正片，其余被扔进 Extras 不入库不刮削 |
| [BUG-2006](bugs/BUG-2006-win-fullscreen-top-accent-border.md) | ✅ | ✅ | Windows 上视频最顶部有一条 1px 强调色线（窗口铺满屏幕时） |
| [BUG-2005](bugs/BUG-2005-recent-added-portrait-slot.md) | ✅ | ✅ | 首页「最近添加」行视频卡恒竖槽，横版截帧被模糊垫底成白条 |
| [BUG-2004](bugs/BUG-2004-download-scrape-inverted-forcing.md) | ✅ | ✅ | 下载管线对错命名空间身份强制刮削致歧义卡死，无身份反而直接完成 |
| [BUG-2003](bugs/BUG-2003-download-identity-dropped-at-enqueue.md) | ✅ | ✅ | 发现页完整身份在入队时被降维，刮削/字幕只剩显示名与单 id |
| [BUG-2002](bugs/BUG-2002-video-home-cards-hover-lift.md) | ✅ | ✅ | 视频首页横滚卡/合集墙卡/远端卡缺悬停放大效果 |
| [BUG-2001](bugs/BUG-2001-scrape-planner-playlist-extras-works.md) | ✅ | ✅ | 计划器把播放列表合集与无集号特典当独立作品刮削 |
| [BUG-2000](bugs/BUG-2000-scrape-unscraped-series-never-auto.md) | ✅ | ✅ | 未刮削系列没有任何自动刮削入口，存量库永远无资料 |
| [BUG-1999](bugs/BUG-1999-scrape-source-enabled-not-exposed.md) | ✅ | ✅ | 来源刮削 enabled 开关未暴露，用户无法关闭强制刮削 |
| [BUG-1998](bugs/BUG-1998-scrape-manual-bind-worknotfound.md) | ✅ | ✅ | 手动指定作品对已不在计划的作品裸抛 VideoSourceScrapeWorkNotFound 进 UI |
| [BUG-1997](bugs/BUG-1997-dark-scrollbar-covers-list-trailing-actions.md) | ✅ | ✅ | 深色主题滚动条 8px 盖住并吞掉列表右侧操作按钮 |
| [BUG-1996](bugs/BUG-1996-mihon-extension-install-metadata-mismatch.md) | ✅ | ✅ | 漫画扩展装不上：METADATA_MISMATCH（根因未定位） |
| [BUG-1995](bugs/BUG-1995-video-mouse-side-button-dismiss-dict.md) | ✅ | ✅ | 视频页鼠标侧键关词典无效（video scope 无鼠标通道） |
| [BUG-1994](bugs/BUG-1994-profile-switch-prunes-dictionary-metadata.md) | ✅ | ✅ | 切换 profile 会删掉其他 profile 导入的词典元数据行 |
| [BUG-1993](bugs/BUG-1993-daily-goal-study-scope.md) | ✅ | ✅ | 首页每日目标只算阅读域纯视频游戏日显示零 |
| [BUG-1991](bugs/BUG-1991-subtitle-track-bottom-drawer.md) | ✅ | ✅ | 字幕轨入口误开底部字幕调整抽屉而非右侧设置栏 |
| [BUG-1990](bugs/BUG-1990-mokuro-cbz-embedded-ocr.md) | ✅ | ✅ | Mokuro CBZ 导入丢弃内嵌 OCR 文字层 |
| [BUG-1989](bugs/BUG-1989-all-video-uniform-grid.md) | ✅ | ✅ | 全部视频横竖混排导致缩略图比例不一致并在宽屏留下大块空白 |
| [BUG-1988](bugs/BUG-1988-remote-mining-error-unlocalized.md) | ✅ | ✅ | 互联远端制卡不可达错误未本地化 |
| [BUG-1987](bugs/BUG-1987-manga-image-folder-source-scan.md) | ✅ | ✅ | 漫画来源扫描支持纯图片目录 |
| [BUG-1986](bugs/BUG-1986-resource-episode-span-summary.md) | ✅ | ✅ | 资源版本卡把非连续集号显示成连续范围 |
| [BUG-1985](bugs/BUG-1985-apibay-cjk-hot-list.md) | ✅ | ✅ | apibay 把 CJK 查询退化为热门榜 |
| [BUG-1984](bugs/BUG-1984-focus-ring-registered-geometry.md) | ✅ | ✅ | 复合控件焦点环读取内部 Focus context 导致边界错位 |
| [BUG-1983](bugs/BUG-1983-gal-layout-whitespace-fold.md) | ✅ | ✅ | Gal 同句换行快照未原地折叠导致换行错乱 |
| [BUG-1982](bugs/BUG-1982-global-lookup-stale-route-flash.md) | 🚧 | ✅ | 全局查词首帧落在工作区角上再闪回光标处 |
| [BUG-1981](bugs/BUG-1981-hook-overlay-dead-window-reopen.md) | ✅ | ✅ | Hook 浮窗 HWND 失效后自动与手动打开都无窗口 |
| [BUG-1980](bugs/BUG-1980-proxy-mode-auth.md) | ✅ | ✅ | 网络代理无法显式禁用且不支持认证 |
| [BUG-1979](bugs/BUG-1979-storage-backup-cleanup.md) | ✅ | ✅ | 存储页备份被隐藏且无法清理 |
| [BUG-1978](bugs/BUG-1978-hunex-toolbar-thread-merged.md) | ✅ | ✅ | HUNEX 顶部控制栏线程被并入剧情台词 |
| [BUG-1977](bugs/BUG-1977-hunex-hfa-voice-resource-pairing.md) | 🚧 | ✅ | HUNEX HFA/HW 源语音未与台词配对 |
| [BUG-1976](bugs/BUG-1976-lookup-webview-text-blur.md) | ✅ | ✅ | Windows 查词 WebView 被超分通路无条件重采样导致字体发糊 |
| [BUG-1975](bugs/BUG-1975-webpage-video-ffmpeg-cover.md) | ✅ | ✅ | 网页视频导入不应让 FFmpeg 抽 HTML 页面封面 |
| [BUG-1974](bugs/BUG-1974-video-resource-unknown-group.md) | ✅ | ✅ | 资源搜索把未知发布组跨季误聚为合集 |
| [BUG-1973](bugs/BUG-1973-sync-progress-ordinal-fraction.md) | ✅ | ✅ | 同步进度文案到 2/2 时进度条仍停在一半 |
| [BUG-1972](bugs/BUG-1972-selected-glossary-mining.md) | ✅ | ✅ | 桌面选中释义制卡丢失选区 |
| [BUG-1971](bugs/BUG-1971-library-tabs-overflow-cue.md) | ✅ | ✅ | 库页顶栏横向标签缺少后续内容提示 |
| [BUG-1970](bugs/BUG-1970-onboarding-feature-tile-height.md) | ✅ | ✅ | 新手引导功能选中态高度变化 |
| [BUG-1969](bugs/BUG-1969-organizer-filename-extra-collision.md) | ✅ | ✅ | 剧集整理把平铺 NCED 文件当正片，与同集正片撞号 |
| [BUG-1968](bugs/BUG-1968-windows-manga-ocr-directml-runtime.md) | ✅ | ✅ | Windows 漫画 OCR detector 未实际启用 DirectML |
| [BUG-1967](bugs/BUG-1967-dictionary-order-render-contract.md) | ✅ | ✅ | 词典管理顺序未约束弹窗释义卡顺序 |
| [BUG-1966](bugs/BUG-1966-flutter-error-context-description.md) | ✅ | ✅ | Flutter 错误日志显示 ErrorDescription 实例名 |
| [BUG-1965](bugs/BUG-1965-ankiconnect-bundled-addon-missing-modules.md) | ✅ | ✅ | 内置 AnkiConnect 插件包漏打 web/edit/util 三个模块，装上必 ImportError |
| [BUG-1964](bugs/BUG-1964-ankiconnect-port-busy-timeout-misleading.md) | ✅ | ✅ | AnkiConnect 端口被占用时只报超时，提示指向防火墙且泄漏裸 TimeoutException |
| [BUG-1963](bugs/BUG-1963-windows-titlebar-focus-ring-offset.md) | ✅ | ✅ | Windows 自定义标题栏下焦点环整体向下错位 |
| [BUG-1962](bugs/BUG-1962-windows-icon-shortcuts.md) | ✅ | ✅ | Windows 换图标未同步固定任务栏且启动后快捷方式不自愈 |
| [BUG-1960](bugs/BUG-1960-app-wheel-scroll-jump.md) | ✅ | ✅ | App 桌面滚轮滚动逐事件瞬移不流畅 |
| [BUG-1959](bugs/BUG-1959-dashboard-activity-scroll-jank.md) | ✅ | ✅ | Windows/Linux 粗鼠标滚轮一格跳动范围过大 |
| [BUG-1958](bugs/BUG-1958-online-manga-local-ocr.md) | ✅ | ✅ | 在线漫画点击查词无视已下载本地模型并强制 Google Lens |
| [BUG-1957](bugs/BUG-1957-galgame-xwma-card-audio.md) | ✅ | ✅ | Galgame 制卡把 xWMA 原样写入卡片，手机无法播放 |
| [BUG-1956](bugs/BUG-1956-downloads-center-sections-global-search.md) | ✅ | ✅ | 下载中心四分区被移除且资源页发现入口失去模块复用 |
| [BUG-1955](bugs/BUG-1955-selective-download-backend-target.md) | ✅ | ✅ | 选择性下载仍调用已删除的后端身份接口导致 Windows 构建失败 |
| [BUG-1954](bugs/BUG-1954-downloads-dropdown-back-button.md) | ✅ | ✅ | 下载页展开下拉框时左上角误显返回键 |
| [BUG-1953](bugs/BUG-1953-torrent-detail-missing-live-data-layout.md) | ✅ | ✅ | Torrent 详情缺少实时数据时空态布局失衡 |
| [BUG-1952](bugs/BUG-1952-gal-progressive-line-fold.md) | ✅ | ✅ | 一句台词分多次显示时工作台重复出现且字数重复统计（Zato） |
| [BUG-1951](bugs/BUG-1951-webview2-cookie-expires-seconds-as-ms.md) | ✅ | ✅ | WebView2 fork getCookies 把 CDP 的秒级 expires 当毫秒回给 Dart：环境间复制 cookie 一律 1970 过期被丢弃、cf_clearance 落库即判过期 |
| [BUG-1950](bugs/BUG-1950-sgre-single-hash-gate-no-attempt.md) | ✅ | ✅ | STEINS;GATE RE:BOOT 内嵌查词对非首日构建静默失效：SGRE 适配把单个 exe 哈希当准入门，从不尝试其它构建 |
| [BUG-1949](bugs/BUG-1949-netflix-bridge-timedtext-zero-hits.md) | ✅ | ✅ | netflix-bridge 整集字幕轨在当前 Netflix 上零命中（JSON.parse 钩子看不到 timedtexttracks） |
| [BUG-1948](bugs/BUG-1948-video-watch-tracker-stop-double-activity.md) | ✅ | ✅ | VideoWatchTracker.stop 在 await 后才清零累计器：dispose 与进程退出并发各写一条活动行 |
| [BUG-1947](bugs/BUG-1947-video-stats-sync-title-collapse.md) | ✅ | ✅ | 视频统计同步按 title 塌缩：分集裸集号跨作品相加、per-uid 行被删成无身份行 |
| [BUG-1946](bugs/BUG-1946-sukebei-rss-namespace-rejected.md) | ✅ | ✅ | Sukebei 发现源结果恒空：NyaaClient 严格解析硬编码 nyaa.si 命名空间，sukebei RSS 的 sukebei.nyaa.si/xmlns/nyaa 被判 invalidNamespace |
| [BUG-1945](bugs/BUG-1945-video-fullscreen-exit-deactivated-context.md) | ✅ | ✅ | 视频取消全屏短暂闪现 deactivated widget 红屏 |
| [BUG-1944](bugs/BUG-1944-mokuro-retry-cancel-test-wall-clock-race.md) | ✅ | ✅ | mokuro 退避取消测试拿真时钟当同步原语，CI 上偶发红 |
| [BUG-1943](bugs/BUG-1943-subtitle-ruby-flattened.md) | ✅ | ✅ | 字幕振假名被当成正文与文字同级 |
| [BUG-1942](bugs/BUG-1942-extension-lookup-no-auto-read.md) | ✅ | ✅ | 浏览器扩展查词不自动播放单词音频 |
| [BUG-1941](bugs/BUG-1941-subtitle-row-blank-click-no-seek.md) | ✅ | ✅ | 点字幕行内空白不跳转只弹未识别提示 |
| [BUG-1940](bugs/BUG-1940-page-lookup-close-click-leaks.md) | ✅ | ✅ | 关弹窗的点击与 Esc 漏给站点 |
| [BUG-1939](bugs/BUG-1939-side-panel-lookup-popup-placement.md) | ✅ | ✅ | 侧栏查词弹窗不跟随位置且遮挡内容 |
| [BUG-1938](bugs/BUG-1938-live-cue-seek-duplicate.md) | ✅ | ✅ | 实时采集轨在来回跳转后同一句重复入轨 |
| [BUG-1937](bugs/BUG-1937-download-tasks-kind-filter.md) | ✅ | ✅ | 下载任务面板缺少类型筛选 |
| [BUG-1936](bugs/BUG-1936-downloads-discovery-queue-invisible.md) | ✅ | ✅ | 发现页直链下载（游戏等）提示已加入下载，下载页任务 tab 却不显示 |
| [BUG-1935](bugs/BUG-1935-gal-ingame-lookup-no-engine-gating.md) | ✅ | ✅ | 内嵌查词在 Siglus/白2 上 hash 钉定不中时静默失效且无任何提示 |
| [BUG-1934](bugs/BUG-1934-tombstone-partial-read-baseline.md) | ✅ | ✅ | 远端删除墓碑单条读失败被跳过，基线照常推进 → 该条删除永久不再提示 |
| [BUG-1933](bugs/BUG-1933-win-fullscreen-white-flash.md) | ✅ | ✅ | 全屏与取消全屏时闪一帧白色 |
| [BUG-1932](bugs/BUG-1932-lookup-pending-dismiss-freezes-popup.md) | ✅ | ✅ | 挂起期关栈后查词界面卡死、播放控件再也唤不回 |
| [BUG-1931](bugs/BUG-1931-backup-archive-cannot-be-deleted.md) | ✅ | ✅ | 导出的备份包无法删除，且移动端从不清理 |
| [BUG-1930](bugs/BUG-1930-backup-export-cancelled-by-collapse.md) | ✅ | ✅ | 折叠「本地备份」分区会取消进行中的备份 |
| [BUG-1929](bugs/BUG-1929-backup-export-no-progress.md) | ✅ | ✅ | 导出备份没有进度，只有一个转圈 |
| [BUG-1928](bugs/BUG-1928-peer-delete-confirm-says-local-kept.md) | ✅ | ✅ | 远端卡「从远端删除」文案谎称本地数据保留 |
| [BUG-1927](bugs/BUG-1927-mokuro-catalog-series-blank.md) | ✅ | ✅ | mokuro.moe 目录点进系列后一片空白 |
| [BUG-1926](bugs/BUG-1926-gal-overlay-toolbar-not-following-drag.md) | ✅ | ✅ | 穿透态 galgame 浮窗：拖正文时顶栏不跟随 |
| [BUG-1925](bugs/BUG-1925-sync-collections-resurrect-flaky.md) | 🚧 | 🚧 | 全量下 sync_orchestrator_collections 的 peer-republish 用例偶发红（4 次全量红 2 次，单跑绿） |
| [BUG-1924](bugs/BUG-1924-manga-shelf-locked-to-first-chapter.md) | ✅ | ✅ | 漫画加入书架后只能看第一章：书架没有作品页、阅读器不换章 |
| [BUG-1923](bugs/BUG-1923-lookup-popup-plus-optical-center.md) | ✅ | ✅ | 查词弹窗静息加号可见位置比同排图标低 |
| [BUG-1922](bugs/BUG-1922-macos-aidoku-runtime-not-bundled.md) | ✅ | ✅ | macOS 发布包缺 Aidoku runtime，删除再添加 Aidoku 仓库报 RUNTIME_MISSING |
| [BUG-1921](bugs/BUG-1921-settings-module-labels-mismatch.md) | ✅ | ✅ | 设置里的功能模块开关名字与底栏/侧栏对不上 |
| [BUG-1920](bugs/BUG-1920-app-icon-rail-live-sync.md) | ✅ | ✅ | 应用图标切换未同步到主侧栏 |
| [BUG-1919](bugs/BUG-1919-desktop-fullscreen-read-escapes-try.md) | ✅ | ✅ | Linux/macOS 上桌面全屏读写的异常逃出 try，漫画页 widget test 在 CI 上全红 |
| [BUG-1918](bugs/BUG-1918-dict-style-preview-crash.md) | ✅ | ✅ | 打开词典样式可视化编辑器闪退（Windows） |
| [BUG-1917](bugs/BUG-1917-win-resize-heatmap-repaint.md) | ✅ | ✅ | Windows 拖边缩放帧率低：首页仪表盘每步重画整张热力图 |
| [BUG-1916](bugs/BUG-1916-win-resize-backdrop-layer.md) | ✅ | ✅ | 窗口缩放时露出深青底色层 |
| [BUG-1915](bugs/BUG-1915-anki-dup-check-cross-model.md) | ✅ | ✅ | 查词弹窗查重与制卡判重不同源：跨笔记类型的重复卡画成可制卡 + |
| [BUG-1914](bugs/BUG-1914-mine-button-lost-text-marker-restore.md) | ✅ | ✅ | 制卡按钮被加回 inline-action-button 基类，三条 TODO-1325 还原守卫在 develop 上已红 |
| [BUG-1913](bugs/BUG-1913-wa2-directsound-audio-timeline.md) | ✅ | ✅ | WA2 DirectSound 制卡炸音且未取得 VOICE.PAK 源语音 |
| [BUG-1912](bugs/BUG-1912-gal-ingame-same-line-replay-destroys-selection.md) | ✅ | ✅ | KiriKiri 人物动画重发同句时销毁游戏内查词 WebView 选区 |
| [BUG-1911](bugs/BUG-1911-gal-download-library-placeholder.md) | ✅ | ✅ | 下载中的游戏不在库里占位：看不出到底加没加进来 |
| [BUG-1910](bugs/BUG-1910-gal-discovery-localization-filter.md) | ✅ | ✅ | gal 下载缺少生肉/熟肉筛选：分类只以一句硬编码中文存在 |
| [BUG-1909](bugs/BUG-1909-gal-hook-code-paste.md) | ✅ | ✅ | gal 特殊码只能靠手拼七列 TSV 导入：缺少粘贴入口与归一化 |
| [BUG-1908](bugs/BUG-1908-gal-mining-failure-silent.md) | ✅ | ✅ | gal 浮窗制卡失败完全没有提示：回程只传布尔，失败分支没有 else |
| [BUG-1907](bugs/BUG-1907-subtitle-list-search-and-export.md) | ✅ | ✅ | 字幕列表缺少搜索（Ctrl+F）与导出收藏语句 |
| [BUG-1906](bugs/BUG-1906-export-panel-cannot-pick-collection.md) | ✅ | ✅ | 收藏夹导出面板挤在 bottom sheet、文案写死书籍、且没法按合集导出 |
| [BUG-1905](bugs/BUG-1905-ios-storage-total-undercounts.md) | ✅ | ✅ | 存储统计漏算缓存根与白名单外顶层项：app 内 6.9GB vs 系统 13.68GB |
| [BUG-1904](bugs/BUG-1904-dict-import-entry-cap-silent-truncation.md) | ✅ | ✅ | 词条数撞 100 万每 bank 上限被静默截断，仍报导入成功 |
| [BUG-1903](bugs/BUG-1903-dict-zip-multi-mdx-only-first-imported.md) | ✅ | ✅ | 一个压缩包内含多本 MDX 词典时只导入第一本，其余静默丢弃且报成功 |
| [BUG-1902](bugs/BUG-1902-onboarding-anki-missing-deck-controls.md) | ✅ | ✅ | 新手引导配置 Anki 缺少创建 Lapis 卡组/刷新/选牌组 |
| [BUG-1901](bugs/BUG-1901-discovery-detail-title-not-selectable.md) | ✅ | ✅ | 番剧详情页标题不能选中复制：全页只有 2/15 个文本可选 |
| [BUG-1900](bugs/BUG-1900-anki-empty-note-message-misleading.md) | ✅ | ✅ | AnkiConnect 制卡把字段映射不匹配报成 cannot create note because it is empty |
| [BUG-1899](bugs/BUG-1899-custom-data-root-reported-as-db-damaged.md) | ✅ | ✅ | 自定义数据安装位置启动即 Database damaged：派生根目录从没被创建 |
| [BUG-1898](bugs/BUG-1898-touching-ruby-units-overlap.md) | ✅ | ✅ | 紧邻的两个带注音基字振假名重叠：明鏡四字熟語糊成一团 |
| [BUG-1897](bugs/BUG-1897-dict-css-double-scales-ruby.md) | ✅ | ✅ | 词典自带 rt 字号与注音盒相乘，小学館十二版振假名只剩 0.3em |
| [BUG-1896](bugs/BUG-1896-video-episode-picker-unordered.md) | ✅ | ✅ | 播放器选集横排缩略图乱序：番剧下载入库从不重排合集 |
| [BUG-1895](bugs/BUG-1895-lookup-popup-plus-short.md) | ✅ | ✅ | 查词弹窗静息加号比相邻操作图标矮 |
| [BUG-1894](bugs/BUG-1894-theme-edit-button-duplicates-new.md) | ✅ | ✅ | 主题行铅笔按钮在无活跃自定义主题时退化成第二个新建入口 |
| [BUG-1893](bugs/BUG-1893-storage-audiobook-size-missing-in-entries.md) | ✅ | ✅ | 存储页书籍条目不显示有声书音频大小 |
| [BUG-1892](bugs/BUG-1892-galgame-attach-mode-no-play-session.md) | ✅ | ✅ | galgame 附着模式不记录游玩时长，停止捕获也不结算 |
| [BUG-1891](bugs/BUG-1891-jellyfin-emby-full-library-enumeration.md) | ✅ | ✅ | Emby/Jellyfin 一进视频页就全库递归枚举且带 MediaSources 重字段 |
| [BUG-1890](bugs/BUG-1890-gal-hook-text-vertical-align-forced-center.md) | ✅ | ✅ | gal 台词浮窗文字放得下时被强制垂直居中，无法选择顶部对齐 |
| [BUG-1889](bugs/BUG-1889-gal-hook-outline-8way-stamping-aliasing.md) | ✅ | ✅ | gal 台词浮窗描边是 8 向偏移叠印伪描边，边缘粗细不均有锯齿感 |
| [BUG-1888](bugs/BUG-1888-manga-top-chrome-no-hide.md) | ✅ | ✅ | 漫画阅读器顶栏无任何隐藏方式，也没有全屏入口 |
| [BUG-1887](bugs/BUG-1887-windows-location-in-use.md) | ✅ | ✅ | Windows 显示 Fushi 正在使用定位（permission_handler_windows 启动即开定位会话） |
| [BUG-1886](bugs/BUG-1886-global-fullscreen-gated-by-experimental-focus-nav.md) | ✅ | ✅ | F11 窗口全屏被实验性焦点导航开关门控，默认安装上按 F11 无反应 |
| [BUG-1885](bugs/BUG-1885-conjugation-description-popup.md) | ✅ | ✅ | 动词变形说明弹窗样式异常且跨查询残留 |
| [BUG-1884](bugs/BUG-1884-mihon-source-preferences-save.md) | ✅ | ✅ | Mihon 来源偏好没有保存按钮，未提交文本会丢失 |
| [BUG-1883](bugs/BUG-1883-fushidicts-ffi-dll-missing-on-user-machine.md) | 🚧 | ✅ | 用户机报 Failed to load dynamic library 'fushidicts_ffi.dll' (126)，app 卡在初始化 |
| [BUG-1882](bugs/BUG-1882-gal-ingame-outside-click-through.md) | ✅ | ✅ | 游戏内查词点外关闭时同一点击穿透到游戏推进台词 |
| [BUG-1881](bugs/BUG-1881-galgame-debug-stale-helper-artifact.md) | ✅ | ✅ | Windows Debug 构建残留旧 helper 导致 SGRE 内嵌查词坐标回退 |
| [BUG-1880](bugs/BUG-1880-video-resource-search-backend-gate.md) | ✅ | ✅ | 搜索资源被下载后端运行时前置门禁阻断 |
| [BUG-1879](bugs/BUG-1879-download-category-in-backend-identity.md) | ✅ | ✅ | 改 qBittorrent 分类后全部在途下载任务卡死 needsAttention |
| [BUG-1878](bugs/BUG-1878-lookup-popup-surface-forced-pure-white-black.md) | ✅ | ✅ | 查词弹窗底色被钉成纯白/纯黑，不跟随 MD3 主题 |
| [BUG-1877](bugs/BUG-1877-cover-backfill-never-completes.md) | 🚧 | 🚧 | 封面回填永远跑不完：单条两次 ffmpeg 各 30s 上限 + 失败账本只在内存 + 每轮从头串行扫 |
| [BUG-1876](bugs/BUG-1876-aidoku-ios-cloudflare-no-passthrough.md) | ✅ | ✅ | iOS Aidoku 源遇 Cloudflare 挑战无过盾能力只报 JsonParseError |
| [BUG-1875](bugs/BUG-1875-mihon-store-github-no-mirror.md) | ✅ | ✅ | Mihon 扩展仓库索引拉取直连 GitHub 超时无镜像回退 |
| [BUG-1874](bugs/BUG-1874-settings-downloads-open-page-subtitle-duplicate.md) | ✅ | ✅ | 「下载」设置分类里的下载页入口副标题也叫「下载设置」 |
| [BUG-1873](bugs/BUG-1873-manga-discovery-loading-rows-bare-lines.md) | ✅ | ✅ | 漫画发现页来源热门行加载态是一排无标签的裸横线 |
| [BUG-1872](bugs/BUG-1872-video-discovery-no-managed-source-snackbar.md) | ✅ | ✅ | 视频发现搜索资源/订阅在缺受管视频来源时只弹「暂无来源」snackbar |
| [BUG-1871](bugs/BUG-1871-manga-global-search-empty-state-no-import-cta.md) | ✅ | ✅ | 漫画全源搜索空态文案指向不存在的「扩展」且无导入引导按钮 |
| [BUG-1870](bugs/BUG-1870-storage-usage-db-snapshots-unlabeled-undeletable.md) | ✅ | ✅ | 存储页「数据库与内部数据」把几十个数据库快照残留按原始文件名逐条列出且无法删除 |
| [BUG-1869](bugs/BUG-1869-data-root-migration-progress-exceeds-total.md) | ✅ | ✅ | 数据迁移进度「已复制 623 / 620」超过总数：选择性搬移的顶层单文件只加分子不加分母 |
| [BUG-1868](bugs/BUG-1868-lookup-popup-slow.md) | ✅ | ✅ | 查词弹窗慢，尤其嵌套查词 |
| [BUG-1867](bugs/BUG-1867-cover-backfill-hollow-m2ts.md) | ✅ | ✅ | 封面回填把 best-effort 失败刷进用户错误日志，且对未落盘文件仍走 ffmpeg |
| [BUG-1866](bugs/BUG-1866-resolve-public-indexer-needs-network.md) | ✅ | ✅ | 公共索引器重解析非要联网重搜，搜不中就把活资源误报 notFound |
| [BUG-1865](bugs/BUG-1865-organizer-numbered-extras.md) | ✅ | ✅ | 剧集整理把带编号的特典当正片，与真正片撞号整批失败 |
| [BUG-1864](bugs/BUG-1864-video-fullscreen-space-pause-panel.md) | ✅ | ✅ | 视频字幕列表持焦后整张快捷键表失效 |
| [BUG-1863](bugs/BUG-1863-video-resume-gray-static-areas.md) | ✅ | ✅ | 从后台切回视频静止区域变成灰色 |
| [BUG-1862](bugs/BUG-1862-video-esc-skips-overlay-dismiss.md) | ✅ | ✅ | 视频页 Esc/返回键在侧栏等前台浮层打开时直接退出页面，未逐级关闭 |
| [BUG-1861](bugs/BUG-1861-video-subtitle-imported-not-listed.md) | ✅ | ✅ | 获取的字幕能应用上却不出现在字幕轨列表里 |
| [BUG-1860](bugs/BUG-1860-gal-overlay-scrollbar-not-draggable.md) | ✅ | ✅ | gal 查词浮窗滚动条只是指示条：按住拖 thumb 变成拖窗 |
| [BUG-1859](bugs/BUG-1859-gal-overlay-passthrough-wheel-gate.md) | ✅ | ✅ | gal 查词浮窗穿透态滚轮不滚：ScrollBy 的 pass_through_ 门是 WS_EX_TRANSPARENT 时代遗物 |
| [BUG-1858](bugs/BUG-1858-settings-form-field-width.md) | ✅ | ✅ | 设置页输入框宽度三套并存：下载设置 480 / 在线服务 560 / 其余撑满 |
| [BUG-1857](bugs/BUG-1857-gal-overlay-resize-card-does-not-follow-drag.md) | ✅ | ✅ | 查词浮窗拖右下角调大小时卡片不跟手，松手才跳到位 |
| [BUG-1856](bugs/BUG-1856-jimaku-dialog-search-button-unreachable-phone-landscape-keyboard.md) | ✅ | ✅ | Jimaku 获取字幕对话框在手机横屏弹键盘时只看得见「取消」，搜索按钮藏在可滚区不可达 |
| [BUG-1855](bugs/BUG-1855-home-continue-row-drops-collection-after-episode-complete.md) | ✅ | ✅ | 视频首页「继续观看」一集看完退出后合集消失，只有中途退出才在 |
| [BUG-1854](bugs/BUG-1854-gal-mining-capture-includes-title-bar.md) | ✅ | ✅ | 制卡截图把游戏窗口标题栏截进去了，应裁到客户区 |
| [BUG-1853](bugs/BUG-1853-gal-passthrough-glyph-holes-fall-through.md) | ✅ | ✅ | 穿透态点到文字笔画镂空处直接透给游戏，碰撞箱应为行矩形 |
| [BUG-1852](bugs/BUG-1852-manga-region-rescan-lookup-action-removed.md) | — | — | 框选区域重识别移除了旧「框选查词」直通词典的入口 |
| [BUG-1851](bugs/BUG-1851-manga-region-rescan-auto-engine-mix.md) | — | — | auto 引擎偏好下区域重识别可能与整卷用不同引擎，页内混引擎且 ocr 元数据仍写旧引擎 |
| [BUG-1850](bugs/BUG-1850-settings-destination-itest-vacuous-selected-row.md) | ✅ | ✅ | 集成测试用恒真的选中行谓词当设置分类打开判据 |
| [BUG-1849](bugs/BUG-1849-jimaku-live-action-no-tmdb-key.md) | ✅ | ✅ | Jimaku 真人剧检索没有权威关联键：TMDB id 被解析器丢弃，只能靠标题模糊命中 |
| [BUG-1848](bugs/BUG-1848-playlist-subtitle-restore-no-fallback.md) | ✅ | ✅ | 合集里下载的字幕退出再进就没了：恢复链只走一支、零兜底 |
| [BUG-1847](bugs/BUG-1847-manual-subtitle-search-missing-file-hash.md) | ✅ | ✅ | 播放页手动检索字幕不带 OSDb 文件哈希，精确匹配分支永远走不到 |
| [BUG-1846](bugs/BUG-1846-opensubtitles-zh-language-code.md) | ✅ | ✅ | OpenSubtitles 搜索传裸 zh 语言码，中文字幕永远搜不到 |
| [BUG-1845](bugs/BUG-1845-subtitle-download-filename-path-traversal.md) | ✅ | ✅ | 在线字幕落盘直接拼远端文件名，可路径穿越写出目标目录 |
| [BUG-1844](bugs/BUG-1844-jimaku-download-error-hidden-behind-dialog.md) | ✅ | ✅ | 下载失败提示被对话框盖住且没有原因 |
| [BUG-1843](bugs/BUG-1843-jimaku-series-list-cleared-before-refetch.md) | ✅ | ✅ | 填集数再搜后系列列表消失且搜不出结果 |
| [BUG-1842](bugs/BUG-1842-jimaku-search-uses-display-name.md) | ✅ | ✅ | Jimaku 搜索拿显示名去猜，刮削存下的 AniList ID 从没被用过 |
| [BUG-1841](bugs/BUG-1841-custom-theme-edit-persists-blank-draft.md) | ✅ | ✅ | 自定义主题「+新建」和「编辑」图标进编辑页前就落库空主题 |
| [BUG-1840](bugs/BUG-1840-settings-custom-item-left-baseline.md) | ✅ | ✅ | 视频设置页 Jimaku/OpenSubtitles 块贴边，比标准设置行更靠左 |
| [BUG-1838](bugs/BUG-1838-ankiconnect-installer-launcher-not-found.md) | 🚧 | 🚧 | AnkiConnect 一键代装误报 Anki 没运行：新版 launcher 下找不到入口 exe |
| [BUG-1837](bugs/BUG-1837-anki-open-foreground-pid-launcher.md) | ✅ | ✅ | 制卡后在 Anki 中打开仍不到前台：新版 Anki launcher 下进程识别失效 |
| [BUG-1836](bugs/BUG-1836-manual-install-rescue-reports-failure.md) | ✅ | ✅ | 手动跑安装包救援成功后仍必报更新失败（Inno 日志判据拿不到证据） |
| [BUG-1835](bugs/BUG-1835-gal-ingame-nested-card-placement.md) | 🚧 | ✅ | 游戏内嵌套查词子卡未按选词正上正下布局 |
| [BUG-1834](bugs/BUG-1834-gal-lookup-nested-source-frame.md) | ✅ | ✅ | 游戏内嵌套查词丢失来源层导致子卡挂错谱系 |
| [BUG-1833](bugs/BUG-1833-gal-ingame-webview-png-scroll-jank.md) | 🚧 | ✅ | 游戏内 WebView 查词卡 PNG 全帧重采导致弹出与滚动卡顿 |
| [BUG-1832](bugs/BUG-1832-youtube-client-fallback-missing-android.md) | ✅ | ✅ | YouTube 部分视频打不开：兜底 client 链缺 android |
| [BUG-1831](bugs/BUG-1831-win-update-launcher-vanished.md) | ✅ | ✅ | 改名让路后新 launcher 被回滚删除，安装目录再无 launcher，自更新永久卡死 |
| [BUG-1830](bugs/BUG-1830-mokuro-volume-subdir.md) | ✅ | ✅ | mokuro 卷子目录布局导入必失败（img_path 裸文件名） |
| [BUG-1829](bugs/BUG-1829-reader-wheel-chapter-cooldown-starvation.md) | ✅ | ✅ | 快速拨滚轮永远跨不了章：跨章冷却窗被每次被拦输入自我续期 |
| [BUG-1828](bugs/BUG-1828-reader-image-wrapper-swallows-empty-tap.md) | ✅ | ✅ | 阅读器大图两侧留白被判成点中图片，底栏永远唤不出来 |
| [BUG-1827](bugs/BUG-1827-popup-phonetic-overflows-card.md) | ✅ | ✅ | 查词弹窗释义里的不可断短语溢出词典卡 |
| [BUG-1826](bugs/BUG-1826-mihon-loading-gate-blocks-store-edit.md) | 🚧 | 🚧 | 漫画扩展页 loading 一位两义：初始化联网刷新期间连添加/编辑仓库都点不动 |
| [BUG-1825](bugs/BUG-1825-lyrics-itest-concrete-activation.md) | ✅ | ✅ | 歌词模式实测未激活具体reader-action焦点节点 |
| [BUG-1824](bugs/BUG-1824-dictionary-overlay-dispose-without-remove.md) | ✅ | ✅ | 查词页根Overlay卸载时先dispose仍登记的OverlayEntry |
| [BUG-1823](bugs/BUG-1823-comprehensive-imports-dictionary-tab-index-drift.md) | ✅ | ✅ | 综合导入实测按固定索引误把书架当查词 |
| [BUG-1822](bugs/BUG-1822-comprehensive-imports-ios-font-fixture.md) | ✅ | ✅ | 综合导入实测在iOS找不到字体fixture |
| [BUG-1821](bugs/BUG-1821-itest-fresh-install-onboarding-hides-home.md) | ✅ | 🚧 | 实机集成测试把首次引导前的短暂首页误判为可用 |
| [BUG-1820](bugs/BUG-1820-ios-media-sources-scrape-actions-hidden.md) | 🚧 | 🚧 | iOS视频来源页隐藏全部刮削与任务入口 |
| [BUG-1819](bugs/BUG-1819-observe-capture-ios-unwritable-relative-dir.md) | ✅ | ✅ | 实机截图helper在iOS写相对codex-test目录失败 |
| [BUG-1818](bugs/BUG-1818-video-library-section-focus-lost.md) | 🚧 | 🚧 | 视频库切分区后分段导航焦点丢失 |
| [BUG-1817](bugs/BUG-1817-video-source-itest-section-type-drift.md) | ✅ | ✅ | 视频来源实测仍按旧两段库页导航驱动 |
| [BUG-1816](bugs/BUG-1816-focus-driver-scope-fallback-nonmac.md) | ✅ | ✅ | FocusDriver Scope 兜底掩盖非 macOS Tab 回归 |
| [BUG-1815](bugs/BUG-1815-lyrics-load-guard-stale-finalizer-test.md) | ✅ | ✅ | 歌词文档守卫静态测试未跟随 finalizer 重构 |
| [BUG-1814](bugs/BUG-1814-main-window-focus-gate-nonwindows-test.md) | ✅ | ✅ | Windows 焦点闸门单测在非 Windows 误红 |
| [BUG-1813](bugs/BUG-1813-macos-popup-viewport-teardown.md) | ✅ | ✅ | macOS 词典弹窗视口注入销毁竞态 |
| [BUG-1812](bugs/BUG-1812-ios-reader-zero-vh-vw-margins.md) | ✅ | ✅ | iOS阅读器WebView视口单位为零导致四边页边距失效 |
| [BUG-1811](bugs/BUG-1811-ios-interconnect-remote-audio-unpinned-player.md) | ✅ | ✅ | iOS互联远端音频绕过证书钉扎导致无法播放 |
| [BUG-1810](bugs/BUG-1810-comprehensive-imports-never-opens-books.md) | ✅ | ✅ | 综合导入实测未打开书架导致已导入图书不可见 |
| [BUG-1809](bugs/BUG-1809-ios-lyrics-load-data-no-load-stop.md) | ✅ | ✅ | iOS歌词loadData返回后不触发onLoadStop导致永不ready |
| [BUG-1808](bugs/BUG-1808-video-home-row-card-tags.md) | ✅ | ✅ | 视频首页横滚行卡不显示标签（拆 section 后首页只剩横滚卡，标签层只画在墙格卡上） |
| [BUG-1807](bugs/BUG-1807-url-keyboard-missing-across-app.md) | ✅ | ✅ | 全仓 10 处 URL/host 输入框漏声明 keyboardType，与 BUG-1804 同族 |
| [BUG-1806](bugs/BUG-1806-mihon-store-url-not-editable.md) | ✅ | ✅ | 扩展仓库地址不可编辑，只能删了重加 |
| [BUG-1805](bugs/BUG-1805-mihon-store-zero-extensions-silent.md) | ✅ | ✅ | 仓库拉到 0 条扩展时静默空列表，无任何提示 |
| [BUG-1804](bugs/BUG-1804-mihon-store-url-fullwidth-rejected.md) | ✅ | ✅ | 添加扩展仓库输入框无 URL 键盘类型，中文输入法全角标点被拒 INVALID_URL |
| [BUG-1803](bugs/BUG-1803-sgre-layout-argument-forwarding.md) | ✅ | ✅ | SGRE 查词 detour 丢失布局参数导致游戏控制码不转义 |
| [BUG-1802](bugs/BUG-1802-sgre-lookup-glyph-position.md) | ✅ | ✅ | SGRE 内嵌查词读取错误字形坐标导致命中错位 |
| [BUG-1801](bugs/BUG-1801-sgre-lookup-stale-line.md) | ✅ | ✅ | SGRE 内嵌查词保留旧台词导致查询不实时 |
| [BUG-1800](bugs/BUG-1800-sgre-shift-tap-missed.md) | ✅ | ✅ | SGRE 内嵌查词短按 Shift 在轮询间隙被漏掉 |
| [BUG-1799](bugs/BUG-1799-texthooker-mined-badge-never-revalidated.md) | ✅ | ✅ | galgame 台词列表「已制卡」徽章是单向内存 latch，Anki 删卡后永不复核 |
| [BUG-1798](bugs/BUG-1798-video-lookup-controls-autohide-race.md) | ✅ | ✅ | 查词浮层与控制条自动显隐竞态 |
| [BUG-1797](bugs/BUG-1797-reader-padding-hit-leak.md) | ✅ | ✅ | 阅读器页边距能点到相邻页的词查词（不可见却可命中） |
| [BUG-1794](bugs/BUG-1794-video-scrape-cleanup-entry-hidden.md) | ✅ | ✅ | 视频导入页看不到清理全部刮削记录入口 |
| [BUG-1793](bugs/BUG-1793-gal-ingame-lookup-hides-clipboard-history.md) | ✅ | ✅ | 游戏浮窗查词不应显示复制历史入口 |
| [BUG-1792](bugs/BUG-1792-recommended-dictionary-font-size-cap.md) | ✅ | ✅ | 推荐字体超过8MiB导致词典字体静默不生效 |
| [BUG-1791](bugs/BUG-1791-recommended-font-library-reentry.md) | ✅ | ✅ | 推荐字体重进字体库显示未持久化 |
| [BUG-1790](bugs/BUG-1790-gal-resource-poll-freeze.md) | ✅ | ✅ | 资源语音待匹配全量轮询导致 Fushi 与浮窗冻结 |
| [BUG-1789](bugs/BUG-1789-pdf-import-whitelists.md) | ✅ | ✅ | PDF 导入白名单三处漏抄：漫画框选不中、拖放不认、文件夹扫描跳过 |
| [BUG-1788](bugs/BUG-1788-popup-kanji-chip-row-never-deleted.md) | ✅ | ✅ | 查词弹窗词头下方的单字 chip 行仍在渲染：删除提交从未合并进 develop |
| [BUG-1787](bugs/BUG-1787-font-library-scope-target-dead-param.md) | ✅ | ✅ | 字体库作用域参数不生效：从游戏入口导入的字体挂到小说正文 |
| [BUG-1786](bugs/BUG-1786-win-update-launcher-self-lock.md) | ✅ | ✅ | 自更新永远装不上 app.so：launcher 占着自己的文件让 Inno 整包回滚 |
| [BUG-1785](bugs/BUG-1785-download-organize-tv-preview-blocks-batch.md) | ✅ | ✅ | TV 整理被无集号特典文件整批卡死 |
| [BUG-1784](bugs/BUG-1784-download-nyaa-retry-loses-magnet.md) | ✅ | ✅ | 下载重试丢失已选 magnet 致 nyaa notFound |
| [BUG-1783](bugs/BUG-1783-chapter-markers-safearea-basis-mismatch.md) | ✅ | ✅ | 移动端章节标记与进度条基准分叉：标记层多套一层 SafeArea，刘海横屏下整排斜切错位 |
| [BUG-1782](bugs/BUG-1782-jimaku-anilist-silent-degrade-cross-season.md) | ✅ | ✅ | Jimaku 搜索时好时坏：AniList 失败被静默吞成空结果，退化成跨季文本搜索 |
| [BUG-1780](bugs/BUG-1780-android-local-manga-ocr-gate.md) | ✅ | ✅ | 安卓本地漫画 OCR 不可用：整卷平台白名单漏掉 Android，模型下载入口被同一闸门连坐关闭 |
| [BUG-1779](bugs/BUG-1779-anki-media-filename-hibiki-prefix.md) | ✅ | ✅ | 制卡媒体文件名仍带 hibiki 旧名前缀 |
| [BUG-1778](bugs/BUG-1778-ruby-overhang-compacts-glossary-base-spacing.md) | ✅ | ✅ | 振假名横向预留拉开正文汉字间距 |
| [BUG-1777](bugs/BUG-1777-emphatic-full-collapse-phantom-match.md) | ✅ | ✅ | 查词促音丢失：强调折叠full模式常开产生吞字幻影匹配压过原形 |
| [BUG-1776](bugs/BUG-1776-subtitle-list-adjacent-chain-dup.md) | ✅ | ✅ | 字幕列表不折叠同文本时间相接的卡拉OK交替事件 |
| [BUG-1775](bugs/BUG-1775-ass-clip-cue-frame-anchor.md) | ✅ | ✅ | 带clip的ASS事件按容器基线定位与帧空间裁剪几何脱节 |
| [BUG-1774](bugs/BUG-1774-xaudio-codec-trampoline-collision.md) | ✅ | ✅ | XAudio2 WMA Hook 覆盖 ADPCM trampoline 导致游戏静音 |
| [BUG-1773](bugs/BUG-1773-phrase-lookup-truncated-at-word-end.md) | ✅ | ✅ | 点英文单词查词把查询串截到词尾导致短语词条永不匹配 |
| [BUG-1772](bugs/BUG-1772-libtorrent-2-1-drift-breaks-native-build.md) | ✅ | ✅ | vcpkg 未钉版，libtorrent 2.0→2.1 漂移打断 Windows DLL 与 Android .so 构建 |
| [BUG-1771](bugs/BUG-1771-alist-search-parent-base-path.md) | ✅ | ✅ | AList 搜索结果路径带 base_path 前缀，目录打不开、文件下不了 |
| [BUG-1770](bugs/BUG-1770-discovery-total-failure-shown-as-empty.md) | ✅ | ✅ | 发现页整源失败被显示成「无结果」 |
| [BUG-1769](bugs/BUG-1769-gal-utterance-all-sources-concat.md) | ✅ | ✅ | 非16bit游戏语音把所有音源拼成一句（卡顿重复） |
| [BUG-1768](bugs/BUG-1768-discovery-folder-infinite-nesting.md) | ✅ | ✅ | 发现页搜索后点文件夹无限自嵌套（query 压过 path） |
| [BUG-1767](bugs/BUG-1767-manga-detail-lateinit-url.md) | ✅ | ✅ | 点开漫画作品报 RUNTIME_FAILURE：详情解析结果被当完整条目读 lateinit url |
| [BUG-1766](bugs/BUG-1766-download-priority-menu-not-md3.md) | ✅ | ✅ | 排队优先级菜单未走MD3共享原语 |
| [BUG-1765](bugs/BUG-1765-download-source-subtitle-row-misaligned.md) | ✅ | ✅ | 下载来源与字幕下拉底边不对齐 |
| [BUG-1764](bugs/BUG-1764-audiobook-next-page-first-cue-no-turn.md) | ✅ | ✅ | 有声书跟随：下一页第一句不自动翻页 |
| [BUG-1763](bugs/BUG-1763-video-subtitle-chars-paused-seek.md) | ✅ | ✅ | 视频字幕字数暂停拖进度条也计无播放停留判据 |
| [BUG-1762](bugs/BUG-1762-epub-jump-and-arrival-chars-inflate.md) | ✅ | ✅ | EPUB字数到达即计且四类跳转不播种水位整段前缀误计 |
| [BUG-1761](bugs/BUG-1761-manga-stats-recount-on-reopen.md) | ✅ | ✅ | 漫画统计重开书重复计页170页卷记成400页 |
| [BUG-1760](bugs/BUG-1760-manga-wheel-zoomed-misturn.md) | ✅ | ✅ | 漫画放大态滚轮误翻页应页内平移贴边才翻 |
| [BUG-1759](bugs/BUG-1759-manga-zoom-out-aliasing.md) | ✅ | ✅ | 漫画缩放低于100%锯齿严重需放大到150%才恢复清晰 |
| [BUG-1758](bugs/BUG-1758-manga-resize-stale-projection.md) | ✅ | ✅ | 漫画阅读器调整窗口大小后显示错误跨页直到翻页 |
| [BUG-1757](bugs/BUG-1757-popup-close-latch-native-callback-race.md) | ✅ | ✅ | 安卓独立查词窗连续查词后卡死关不掉——原生关闭回调被销毁中的旧 Activity 清掉，Dart 闭锁随即锁死 |
| [BUG-1756](bugs/BUG-1756-dict-delete-mmap-lock.md) | ✅ | ✅ | 词典删除/覆盖更新失败：引擎 mmap 未卸载就删目录 |
| [BUG-1755](bugs/BUG-1755-ass-wrap-width-anchored-to-window.md) | ✅ | ✅ | 字幕换行宽度锚在窗口而非视频画面，最大化后排版突变（BUG-1730 续） |
| [BUG-1754](bugs/BUG-1754-drop-video-folder-ignored.md) | ✅ | ✅ | 视频页拖入文件夹完全静默 |
| [BUG-1753](bugs/BUG-1753-drop-multi-video-only-first.md) | ✅ | ✅ | 拖入多个视频只导入第一个 |
| [BUG-1752](bugs/BUG-1752-drop-fires-on-hidden-tabs.md) | ✅ | ✅ | 拖放同时命中隐藏 tab：视频页拖文件夹弹出「导入漫画」 |
| [BUG-1751](bugs/BUG-1751-manga-wheel-zoom-step-unpredictable.md) | ✅ | ✅ | 漫画滚轮缩放步进取决于本机 deltaY，与右键菜单不同口径 |
| [BUG-1750](bugs/BUG-1750-manga-rtl-slide-direction-inverted.md) | ✅ | ✅ | 漫画 RTL 翻页滑动动画方向与输入语义相反 |
| [BUG-1749](bugs/BUG-1749-extension-hidden-dict-still-shown.md) | ✅ | ✅ | 浏览器扩展里被关闭的词典仍然出释义 |
| [BUG-1748](bugs/BUG-1748-browser-extension-page-no-back.md) | ✅ | ✅ | 浏览器扩展页被设置 push 进来时没有返回键 |
| [BUG-1747](bugs/BUG-1747-subtitle-source-settings-width-tear.md) | ✅ | ✅ | 字幕来源设置三种行各有一套左右边界 |
| [BUG-1746](bugs/BUG-1746-subscription-never-retries-failed-episode.md) | ✅ | ✅ | 订阅只看 jobId 存在就跳过，故障集永久卡死不再下载 |
| [BUG-1745](bugs/BUG-1745-trackpad-vertical-wheel-multi-page.md) | ✅ | ✅ | 纵向触摸板惯性绕过手势闸门，一次滑动连翻多页 |
| [BUG-1744](bugs/BUG-1744-macos-reader-fullscreen-top-band.md) | ✅ | ✅ | macOS 阅读器全屏下顶部残留 28pt 拖拽横带 |
| [BUG-1743](bugs/BUG-1743-vn-scroll-to-search-match-missing.md) | ✅ | ✅ | VN 缺 scrollToSearchMatch 且调用点无存在性守卫 |
| [BUG-1742](bugs/BUG-1742-vn-non-sasayaki-audiobook-follow.md) | ✅ | ✅ | VN 模式下非 sasayaki 书的有声书自动跟随失效 |
| [BUG-1741](bugs/BUG-1741-interconnect-pair-probe-reason-lost.md) | ✅ | ✅ | 互联配对报错文案完全误导：三层静默吞异常 + TLS host 回落 v1 死路 |
| [BUG-1740](bugs/BUG-1740-collection-card-continue-label-clock.md) | ✅ | ✅ | 合集卡续播标签没用统一时钟与详情页差一集 |
| [BUG-1739](bugs/BUG-1739-scan-resurrects-deleted-collection.md) | ✅ | ✅ | 来源重扫按自然键复活用户已删除的playlist合集 |
| [BUG-1738](bugs/BUG-1738-download-proxy-kills-pipeline.md) | ✅ | ✅ | 自定义下载代理未填时切换发现网络永久杀死下载管线 |
| [BUG-1737](bugs/BUG-1737-popup-dict-masonry-dead-branch.md) | ✅ | ✅ | 查词弹窗词典方框在支持原生masonry的WebKit上塌成行对齐grid |
| [BUG-1736](bugs/BUG-1736-audiobook-stop-deadlock-darwin.md) | ✅ | ✅ | 播放中退出有声书音频永不停止且无法手动关闭 |
| [BUG-1735](bugs/BUG-1735-artifact-thread-indistinguishable-in-picker.md) | ✅ | ✅ | 伪影文本线程在选择器里与健康线程无法区分，预览还被折叠成干净句子 |
| [BUG-1734](bugs/BUG-1734-ingame-mining-silent-failure.md) | ✅ | ✅ | 游戏内卡片制卡拿不到台词行时静默失败，无任何提示 |
| [BUG-1733](bugs/BUG-1733-kirikiriz-thread-lines-never-ingested.md) | 🚧 | 🚧 | 选中 KiriKiriZ 文本线程后实时台词恒 0，且没有任何东西告诉用户这条线程不可能产出台词 |
| [BUG-1732](bugs/BUG-1732-manga-ocr-engine-picker-and-model-accounting.md) | ✅ | ✅ | manga-ocr-engine-picker-and-model-accounting |
| [BUG-1731](bugs/BUG-1731-host-video-progress-reverse-sync.md) | ✅ | ✅ | 互联子端看片进度不反向推进 host 的继续观看/下一集 |
| [BUG-1730](bugs/BUG-1730-ass-word-wrap-midword-break.md) | ✅ | ✅ | ass 字幕英文单词中间断行（Wrap 逐字符换行无词边界） |
| [BUG-1729](bugs/BUG-1729-waveform-cue-strip-overlap.md) | ✅ | ✅ | 波形对轴弹窗字幕条带重叠cue叠画 |
| [BUG-1728](bugs/BUG-1728-ext-netflix-fulltrack-fetch.md) | ✅ | ✅ | Netflix 字幕列表只剩「实时采集」——整轨拦截静默失败 |
| [BUG-1727](bugs/BUG-1727-ext-popup-masonry-overlap.md) | ✅ | ✅ | 扩展弹窗渲染中间态多卡片重叠 |
| [BUG-1726](bugs/BUG-1726-ext-popup-viewport-clip.md) | ✅ | ✅ | 扩展查词弹窗超出视口底部被截断 |
| [BUG-1725](bugs/BUG-1725-i18n-sync-swallows-extra-args.md) | ✅ | ✅ | i18n_sync 多个 --remove 只生效第一个，多余参数被静默吞掉 |
| [BUG-1724](bugs/BUG-1724-kirikiri-lookup-install-off-main-thread.md) | ✅ | ✅ | kirikiri-lookup-install-off-main-thread |
| [BUG-1723](bugs/BUG-1723-android-predictive-back-gesture-freezes-taps.md) | ✅ | ✅ | 安卓侧滑返回后全屏点击失效 |
| [BUG-1722](bugs/BUG-1722-manga-default-store-needs-network.md) | ✅ | ✅ | 默认 keiyoushi 扩展仓库绑死在首次启动能连上 github，手机上永远看不到 |
| [BUG-1721](bugs/BUG-1721-scrape-history-no-rescrape-entry.md) | ✅ | ✅ | 后台任务历史条目无法重新刮削或手动指定作品 |
| [BUG-1720](bugs/BUG-1720-scrape-pending-confirmation-no-entry.md) | ✅ | ✅ | 视频刮削「待确认 N」没有任何确认入口 |
| [BUG-1719](bugs/BUG-1719-capture-workbench-topbar-sink.md) | ✅ | ✅ | 游戏捕获工作台顶栏分段条下沉跳动 |
| [BUG-1718](bugs/BUG-1718-browser-extension-missing-dictionary-css.md) | ✅ | ✅ | 浏览器扩展查词拿不到词典自带 CSS 与词典内嵌图片，mdx 词典在插件里样式全失效 |
| [BUG-1717](bugs/BUG-1717-manga-default-keiyoushi-store.md) | — | — | 漫画缺少默认 keiyoushi 扩展仓库（核查：develop 已内置） |
| [BUG-1716](bugs/BUG-1716-mihon-store-remove-no-confirm.md) | ✅ | ✅ | 删除漫画扩展仓库没有确认提示，一点即删 |
| [BUG-1715](bugs/BUG-1715-desktop-extension-icons-bypass-proxy.md) | ✅ | ✅ | 桌面漫画扩展列表不显示图标：图标请求绕过应用代理出口 |
| [BUG-1714](bugs/BUG-1714-subtitle-policy-required-wrong-string.md) | ✅ | ✅ | 「附带字幕 · 必选」选项复用播放器控件文案，选项读不通 |
| [BUG-1713](bugs/BUG-1713-resource-search-empty-state-hides-missing-indexer.md) | ✅ | ✅ | 未配置索引器时资源/字幕搜索显示「没有匹配的作品」，把配置缺失伪装成搜不到 |
| [BUG-1712](bugs/BUG-1712-external-subtitle-sources-missing-jimaku.md) | ✅ | ✅ | 「外部资源与字幕来源」只列用户自配项，Jimaku 与内置 Nyaa 全不可见 |
| [BUG-1711](bugs/BUG-1711-discovery-all-sources-shows-single-source.md) | ✅ | ✅ | 发现页「全部源」透出单个源的目录列表 |
| [BUG-1710](bugs/BUG-1710-manga-duplicate-discover-tabs.md) | ✅ | ✅ | 漫画库两个 tab 都叫「发现」 |
| [BUG-1709](bugs/BUG-1709-mihon-install-uses-stale-index-snapshot.md) | ✅ | ✅ | 默认 keiyoushi 仓库安装扩展报 STORE_HTTP_404：安装用的是过期索引快照 |
| [BUG-1708](bugs/BUG-1708-update-blocked-by-self-held-files.md) | ✅ | ✅ | 自更新被自己造成的文件占用挡住且失败后 app 不回来 |
| [BUG-1707](bugs/BUG-1707-mihon-store-legacy-index-v2.md) | ✅ | ✅ | Mihon 扩展仓库填 index.min.json 后安装必 404（legacy 分支吞掉 repo.json 的 index_v2） |
| [BUG-1706](bugs/BUG-1706-downloads-resource-gate-message.md) | ✅ | ✅ | 下载页资源标签把「无受管视频来源」误报成「请先配置下载后端」 |
| [BUG-1705](bugs/BUG-1705-qb-login-204.md) | ✅ | ✅ | qBittorrent 5.2+ 登录成功返回 204 被判成登录失败 |
| [BUG-1704](bugs/BUG-1704-interconnect-collection-detail-remote-members.md) | ✅ | ✅ | 互联客户端打开合集详情显示「合集为空」：详情页只认本地视频行，丢弃 host 侧成员 |
| [BUG-1703](bugs/BUG-1703-manga-extension-error-truncated-toast.md) | ✅ | ✅ | 扩展安装/加载失败的根因被 Android 原生 toast 截成 2 行，用户永远看不到 |
| [BUG-1702](bugs/BUG-1702-mihon-r8-kotlin-keep.md) | ✅ | ✅ | release APK 的 R8 混淆掉宿主 Kotlin 运行时，所有 Mihon 漫画扩展 LOAD_FAILED |
| [BUG-1701](bugs/BUG-1701-manga-webtoon-pinch-vs-scroll.md) | ✅ | ✅ | 手机端漫画条漫模式捏合缩放与上下滚动互相干扰 |
| [BUG-1700](bugs/BUG-1700-subtitle-default-language-not-video-language.md) | ✅ | ✅ | 自动下字幕的默认语言是「不限」，实际拿到的语言随缘，不跟视频自身语言 |
| [BUG-1699](bugs/BUG-1699-interconnect-collections-not-grouping.md) | ✅ | ✅ | 互联对端合集在客户端库页不成组显示 |
| [BUG-1698](bugs/BUG-1698-subtitle-backfill-after-scrape.md) | ✅ | ✅ | 刮削解析出的规范身份没被字幕侧使用，且自动配字幕能力对用户完全不可见 |
| [BUG-1697](bugs/BUG-1697-subtitle-content-never-verified.md) | ✅ | ✅ | 自动下载的字幕从不校验内容，整季合并文件被当成单集装上去 |
| [BUG-1696](bugs/BUG-1696-subscription-blocks-download-without-subtitle.md) | ✅ | ✅ | 番剧订阅：当集 Jimaku 字幕还没上传就整条不下载，生肉早于字幕导致订阅长期不动 |
| [BUG-1695](bugs/BUG-1695-jimaku-batch-wrong-episode-fallback.md) | ✅ | ✅ | 合集批量字幕：集号一条都对不上时静默取第一个文件，整季挂同一个错字幕 |
| [BUG-1694](bugs/BUG-1694-jimaku-anime-filter.md) | ✅ | ✅ | Jimaku 搜索永不传 anime 参数，真人剧/日剧字幕永远 0 结果 |
| [BUG-1693](bugs/BUG-1693-interconnect-peer-offline-misreported-as-network-error.md) | ✅ | ✅ | 互联对端关闭时误报为网络错误 |
| [BUG-1692](bugs/BUG-1692-macos-lookup-popup-webview-ignores-pointer.md) | ✅ | ✅ | macOS 查词浮层 WebView 完全收不到指针事件（点击/拖拽全失效，Flutter 外壳正常） |
| [BUG-1691](bugs/BUG-1691-gal-japanese-locale-invisible.md) | ✅ | ✅ | 转区静默生效解坏多语言版游戏文字，用户无从发现 |
| [BUG-1690](bugs/BUG-1690-startup-audio-warmup-interrupts-music.md) | ✅ | ✅ | 启动静音预热在音频设备上开流,打断其他应用正在播放的音乐 |
| [BUG-1689](bugs/BUG-1689-lookup-grip-activates-main-window.md) | ✅ | ✅ | 点剪贴板查词面板把 Hibiki 主界面抬到用户窗口之上 |
| [BUG-1688](bugs/BUG-1688-vn-chrome-inset-viewport.md) | ✅ | ✅ | VN 模式忽略 chrome inset 与页面尺寸，正文被顶栏/底栏与刘海压住（iOS 最严重） |
| [BUG-1687](bugs/BUG-1687-qb-category-legacy-hibiki.md) | 🚧 | 🚧 | 存量 qBittorrent 分类仍是改名前的 hibiki |
| [BUG-1686](bugs/BUG-1686-video-home-rows-not-interconnected.md) | ✅ | ✅ | 视频首页「下一集」「最近添加」两行不含互联远端条目 |
| [BUG-1685](bugs/BUG-1685-video-subtitle-fetch-two-implementations.md) | ✅ | ✅ | 播放页找字幕只搜 Jimaku，与下载管线的统一 registry 是两套实现 |
| [BUG-1684](bugs/BUG-1684-outbound-user-agent-still-hibiki.md) | ✅ | ✅ | 对外 User-Agent 仍报旧名 Hibiki |
| [BUG-1683](bugs/BUG-1683-interconnect-service-config-misses-bangumi-token.md) | ✅ | ✅ | 互联不同步 Bangumi 追番令牌与刮削/字幕/索引器凭据 |
| [BUG-1682](bugs/BUG-1682-remote-mining-media-dedup-delegates-local.md) | ✅ | ✅ | 制卡到已配对设备时媒体去重委派本地仓库，手机上整区隐藏 |
| [BUG-1681](bugs/BUG-1681-ankiconnect-remote-media-dedup-phantom-section.md) | ✅ | ✅ | 手机连局域网 AnkiConnect 时显示一个必然不可用的媒体存储优化区 |
| [BUG-1680](bugs/BUG-1680-ankidroid-note-type-editing.md) | ✅ | ✅ | AnkiDroid 能改已存在 note type，Lapis 样式区却在手机上整区隐藏 |
| [BUG-1679](bugs/BUG-1679-audiobook-audio-replace-stale-position.md) | ✅ | ✅ | 换音频后沿用旧时间轴的播放进度导致不响/乱跳页 |
| [BUG-1678](bugs/BUG-1678-audiobook-reimport-wipes-existing-audio.md) | ✅ | ✅ | 有声书换字幕时把现有音频删光并中止导入 |
| [BUG-1677](bugs/BUG-1677-expansiontile-outline-label-clipped.md) | ✅ | ✅ | 折叠区首个下拉框的浮动标签被展开动画的 ClipRect 削掉上半截 |
| [BUG-1676](bugs/BUG-1676-anki-gloss-image-overflows-card.md) | ✅ | ✅ | 制卡词典插图撑出卡片跑到屏幕右外 |
| [BUG-1675](bugs/BUG-1675-gal-helper-stale-after-locked-update.md) | ✅ | ✅ | galgame 捕获组件 protocol_mismatch：更新时游戏开着导致 helper 被静默跳过 |
| [BUG-1674](bugs/BUG-1674-mining-still-format.md) | ✅ | ✅ | 视频卡片图片：描述不准，且静态截图格式不可选 |
| [BUG-1673](bugs/BUG-1673-ext-side-panel-click-lookup-lost.md) | ✅ | ✅ | 侧边栏行内点击查词在迁移原生 Side Panel 时丢失 |
| [BUG-1672](bugs/BUG-1672-ext-paste-blocked-by-selection-clear.md) | ✅ | ✅ | 开着浏览器扩展时网页粘贴间歇性失效 |
| [BUG-1671](bugs/BUG-1671-ext-side-panel-subtitle-incomplete.md) | ✅ | ✅ | 浏览器扩展侧边栏获取字幕不全 |
| [BUG-1670](bugs/BUG-1670-ext-pause-on-lookup-no-resume.md) | ✅ | ✅ | 浏览器扩展查词不暂停视频且关闭弹窗不恢复播放 |
| [BUG-1669](bugs/BUG-1669-ext-side-panel-lookup-stuck-loading.md) | ✅ | ✅ | 浏览器扩展侧边栏高频查词后「正在查词」永久卡死 |
| [BUG-1668](bugs/BUG-1668-macos-ffmpeg-arm64-only.md) | ✅ | ✅ | macOS 随包 ffmpeg 是 arm64-only 瘦二进制，Intel Mac 上制卡/封面/内封字幕全线失效 |
| [BUG-1667](bugs/BUG-1667-local-audio-android-db-import-double-copy.md) | ✅ | ✅ | 安卓上用 android.db 配本地音频跑不通：导入被复制两次（cache + 库目录），峰值需 2 倍体积 |
| [BUG-1666](bugs/BUG-1666-anki-card-crossref-links-localhost.md) | ✅ | ✅ | 制卡后卡片释义交叉引用链接跳向127本地地址 |
| [BUG-1665](bugs/BUG-1665-english-mining-term-not-lemma.md) | ✅ | ✅ | 英语查词制卡词头不还原原形（MDX 重定向别名词条盖过原形） |
| [BUG-1664](bugs/BUG-1664-mine-abort-root-cause.md) | ✅ | ✅ | 制卡中止只报症状不报根因（macOS 缺 ffmpeg 时批量制卡整批失败且不可诊断） |
| [BUG-1663](bugs/BUG-1663-ios-update-lands-on-github-not-testflight.md) | ✅ | ✅ | iOS「检查更新」把 TestFlight 用户送到 GitHub 未签名 ipa |
| [BUG-1662](bugs/BUG-1662-collection-rescrape-entry.md) | ✅ | ✅ | 合集缺重新刮削入口：详情页无刮削项、单集无条目信息、菜单文案不含刮削 |
| [BUG-1661](bugs/BUG-1661-corretto-x64-sha256-typo.md) | ✅ | ✅ | macOS 构建挂在「下载 pinned JDK 失败」，真因是 sha256 抄成 65 位 |
| [BUG-1660](bugs/BUG-1660-aidoku-image-reader-compat.md) | ✅ | ✅ | Aidoku 图源图片与章节兼容及阅读器返回入口缺失 |
| [BUG-1659](bugs/BUG-1659-inline-level-box-scan-boundary.md) | ✅ | ✅ | 查词浮窗 glossary 里带振假名的词只能查到第一个汉字 |
| [BUG-1658](bugs/BUG-1658-module-settings-header-inset.md) | ✅ | ✅ | 模块设置子页顶栏与其他子页边距不一致 |
| [BUG-1657](bugs/BUG-1657-angle-surface-fallback-loses-shaders.md) | ✅ | ✅ | 画质增强/超分静默失效：ANGLE device-backed display 之后任一步失败即掉软件渲染，而 SW 路径下 glsl-shaders 完全不生效 |
| [BUG-1656](bugs/BUG-1656-apple-manga-reader-images.md) | ✅ | ✅ | Apple 漫画阅读器图片黑屏 |
| [BUG-1655](bugs/BUG-1655-ruby-double-scale.md) | ✅ | ✅ | 查词浮窗振假名显示过小（疑双重 0.5em 缩放） |
| [BUG-1653](bugs/BUG-1653-popup-dictionary-itest-desktop-drift.md) | ✅ | ✅ | popup_dictionary 应用级测试在桌面端因平台与导航假设失效 |
| [BUG-1652](bugs/BUG-1652-windows-webview-click-stale-cursor.md) | ✅ | ✅ | Windows WebView 点击使用旧光标坐标导致词条操作无响应 |
| [BUG-1651](bugs/BUG-1651-popup-auto-fit-height.md) | ✅ | ✅ | 查词弹窗忽略内容高度导致底部大面积留白 |
| [BUG-1650](bugs/BUG-1650-sync-pulled-progress-stale-until-restart.md) | ✅ | ✅ | 同步拉回更远进度后首页继续与书架不刷新须重启 |
| [BUG-1649](bugs/BUG-1649-manga-folder-epub-import.md) | ✅ | ✅ | 漫画页选文件夹导入：目录内是 epub 卷时报 Manga image folder has no pages |
| [BUG-1648](bugs/BUG-1648-embedded-torrent-idle-discovery.md) | ✅ | ✅ | 已完成任务恢复后 DHT 常驻导致网关周期性高延迟 |
| [BUG-1647](bugs/BUG-1647-bangumi-sync-stuck-in-backoff.md) | ✅ | ✅ | Bangumi 同步失败后卡在退避窗口且无自动重试，只能手动同步 |
| [BUG-1646](bugs/BUG-1646-manosaba-scene-switch-subtitle-lane.md) | ✅ | 🚧 | 魔法少女的魔女审判切换场景后字幕线程断开 |
| [BUG-1645](bugs/BUG-1645-nested-latin-lookup.md) | ✅ | ✅ | 嵌套查词查不了英语单词（跨节点粘连成拉丁串） |
| [BUG-1644](bugs/BUG-1644-d3d11va-zero-copy-interop.md) | ✅ | ✅ | Windows 视频硬解走 d3d11va-copy：ANGLE 用自己的隐藏 D3D11 device，mpv d3d11-egl interop 加载不了 |
| [BUG-1643](bugs/BUG-1643-settings-width-cap.md) | ✅ | ✅ | 设置页宽屏被 960px 强制限宽 |
| [BUG-1642](bugs/BUG-1642-favorite-unfavorite-never-propagates.md) | ✅ | ✅ | 取消收藏词句不跨端传播对端永远删不掉 |
| [BUG-1641](bugs/BUG-1641-anki-open-not-foreground.md) | ✅ | ✅ | 制卡后「在 Anki 中打开」只闪任务栏，Anki 不到前台 |
| [BUG-1640](bugs/BUG-1640-interconnect-manga-bad-package-and-noise.md) | ✅ | ✅ | 互联把EPUB转化漫画打成坏包且漫画行每轮刷推送错误 |
| [BUG-1639](bugs/BUG-1639-hwdec-nvdec-cuda-crash.md) | ✅ | ✅ | Windows+NVIDIA 起播闪退：hwdec=auto-safe 在 GL 渲染路径下必然回退 nvdec(CUDA)，nvcuda64 空指针整进程崩（BUG-1545 未根治） |
| [BUG-1638](bugs/BUG-1638-dashboard-remote-continue-dead-end-card.md) | ✅ | ✅ | 首页远端继续卡对不可下载条目是死路 |
| [BUG-1637](bugs/BUG-1637-standalone-srt-audiobook-position-never-syncs.md) | ✅ | ✅ | 纯SRT有声书听书进度跨设备完全不同步 |
| [BUG-1636](bugs/BUG-1636-remote-audio-track-not-persisted.md) | ✅ | ✅ | 互联远端视频音轨选择不持久化 |
| [BUG-1635](bugs/BUG-1635-gal-ingame-nested-popup-height-clipped.md) | ✅ | ✅ | 游戏内嵌套查词卡被父弹窗锚点空间裁短 |
| [BUG-1634](bugs/BUG-1634-gal-ingame-card-capture-includes-popup.md) | ✅ | 🚧 | 游戏内查词制卡截图包含查词框 |
| [BUG-1633](bugs/BUG-1633-gal-ingame-popup-input-rendering.md) | ✅ | 🚧 | 游戏内查词位图卡渲染错位且滚轮、按钮与制卡失效 |
| [BUG-1632](bugs/BUG-1632-gal-ingame-native-popup-ownership.md) | ✅ | ✅ | 游戏内查词离屏卡被钳回桌面导致重复弹窗 |
| [BUG-1631](bugs/BUG-1631-gal-ingame-kag-anchor-primary-coordinates.md) | ✅ | ✅ | 游戏内查词把 KAG 消息锚点误判为脱离 primary 导致字形恒不命中 |
| [BUG-1620](bugs/BUG-1620-interconnect-remote-delay-not-persisted.md) | ✅ | ✅ | 互联远端视频字幕偏移不持久化（退出重进归 0） |
| [BUG-1619](bugs/BUG-1619-panel-drag-steals-foreground.md) | ✅ | ✅ | 拖剪贴板查词面板顶栏把主窗抢到前台 |
| [BUG-1613](bugs/BUG-1613-apple-coreml-ep-detector-empty.md) | ✅ | ✅ | Apple CoreML EP 上 int8 检测模型静默返回空结果且更慢 |
| [BUG-1610](bugs/BUG-1610-bangumi-search-rating-null.md) | ✅ | ✅ | Bangumi 搜索候选评分恒空：映射器读扁平 score，真实响应只有嵌套 rating.score |
| [BUG-1609](bugs/BUG-1609-global-lookup-card-right-corners-square.md) | ✅ | ✅ | app 外全局查词卡片右上/右下圆角变方角 |
| [BUG-1608](bugs/BUG-1608-mobile-ankiconnect-ios-missing-and-silent-fallback.md) | ✅ | ✅ | iOS 没接 AnkiConnect（Lapis 区永远隐藏）；移动端清空 API key 后开关静默失效 |
| [BUG-1607](bugs/BUG-1607-danmaku-exit-relayout.md) | ✅ | ✅ | 弹幕退场时其余弹幕整屏重排 |
| [BUG-1606](bugs/BUG-1606-gal-ingame-lookup-card-dismissed-by-other-text-layer.md) | ✅ | ✅ | gal 游戏内查词卡片被无关文本层重绘打掉（说话人切换时闪没） |
| [BUG-1605](bugs/BUG-1605-gal-multi-voice-resources-single-pick.md) | ✅ | ✅ | gal 制卡：同句多个语音资源只取一个（多角色同时说话丢声） |
| [BUG-1604](bugs/BUG-1604-sync-channel-isolation-remaining-loops.md) | ✅ | ✅ | 合集同步与退出书同步的通道循环仍无逐通道隔离：云通道抛异常，互联通道整轮不跑 |
| [BUG-1603](bugs/BUG-1603-srt-subtitle-shadow-directional-offset.md) | ✅ | ✅ | SRT 字幕柔和投影方向性偏下，真机上观感为阴影错位 |
| [BUG-1596](bugs/BUG-1596-release-sequence-workdir.md) | ✅ | ✅ | release.yml 序号脚本在 working-directory: fushi 下解析成不存在路径，恢复自动发布首跑 exit 127 |
| [BUG-1595](bugs/BUG-1595-dict-update-not-replacing.md) | ✅ | ✅ | 词典更新入口遇新包标题变化仍判新增两版并存 |
| [BUG-1594](bugs/BUG-1594-ring-probe-readonly-map-crash.md) | ✅ | ✅ | ring_probe 只读映射下枚举文本槽必崩（Interlocked 写只读页） |
| [BUG-1593](bugs/BUG-1593-gal-utterance-head-clipped.md) | ✅ | ✅ | galgame 制卡语音每句都少一截开头（提交时刻 vs 播放时刻） |
| [BUG-1592](bugs/BUG-1592-secondary-subtitle-mining-black-cover.md) | ✅ | ✅ | 只开副字幕时制卡：无区间→封面抽片头黑帧 |
| [BUG-1591](bugs/BUG-1591-download-priority-has-no-write-entry.md) | ✅ | ✅ | priority 列参与排序却无写入口，排队退化成先来后到 |
| [BUG-1590](bugs/BUG-1590-subscription-candidate-list-not-aggregated.md) | ✅ | ✅ | 订阅候选列表按发布逐条列，与订阅生效单位不一致 |
| [BUG-1589](bugs/BUG-1589-windows-release-build-red-and-invisible.md) | ✅ | ✅ | Windows 发布构建固定红，且真错误被 MSBuild 折叠得看不见 |
| [BUG-1588](bugs/BUG-1588-tmdb-key-missing-in-release-builds.md) | ✅ | ✅ | 发布 workflow 漏注入 TMDB key，发出去的包 TMDB 恒未配置 |
| [BUG-1587](bugs/BUG-1587-download-queued-reported-as-torrent-missing.md) | ✅ | ✅ | 排队等槽位的下载任务被误报成「torrent 已不在引擎中」 |
| [BUG-1586](bugs/BUG-1586-release-seq-floor-after-history-rewrite.md) | ✅ | ✅ | 历史重写让发布序号倒退，全部已装用户永久收不到更新 |
| [BUG-1585](bugs/BUG-1585-golden-cross-platform-raster-false-red.md) | ✅ | ✅ | golden 基准图跨平台光栅必红：非 Windows 开发机全量套件恒 33 条伪红 |
| [BUG-1584](bugs/BUG-1584-ios-archive-strip-drops-ffi-exports.md) | ✅ | ✅ | iOS archive 的 STRIP_STYLE=all 抹掉 fushidicts FFI 导出符号，上架包启动即 Initialisation failed |
| [BUG-1583](bugs/BUG-1583-manga-ocr-test-platform-gate.md) | ✅ | ✅ | manga OCR 编排测试硬读 Platform，macOS/iOS 宿主上结构性必红 |
| [BUG-1582](bugs/BUG-1582-log-panel-longpress-blank-line-crash.md) | ✅ | ✅ | 错误日志面板长按空行崩溃（选区端点空断言） |
| [BUG-1581](bugs/BUG-1581-fushi-rename-residual-brand-labels.md) | ✅ | ✅ | 互联设备名与下载文件名仍播报 Hibiki 品牌词 |
| [BUG-1580](bugs/BUG-1580-interconnect-cooldown-and-hash-shared.md) | ✅ | ✅ | 同步冷却戳与聚合快照哈希共用：一条通道压住另一条 |
| [BUG-1579](bugs/BUG-1579-interconnect-baselines-shared-across-channels.md) | ✅ | ✅ | 合集与删除墓碑因果基线三方共用：对端移出被自己另一条通道撤销 |
| [BUG-1578](bugs/BUG-1578-interconnect-auth-error-cross-channel-signout.md) | ✅ | ✅ | 互联 401 登出的是云会话：鉴权错误不带通道身份 |
| [BUG-1577](bugs/BUG-1577-audio-package-missing-resource-silent.md) | ✅ | ✅ | 有声书资产包缺资源被两侧静默 fail-open 掩盖（导出跳过 + 导入编 basename 路径） |
| [BUG-1576](bugs/BUG-1576-interconnect-folder-cache-cross-backend.md) | ✅ | ✅ | 互联/云双通道共用 folder 缓存：跨后端串味 + 凭据外发到对端主机 |
| [BUG-1575](bugs/BUG-1575-srt-path-rebase-missing.md) | ✅ | ✅ | 合并导入不 rebase srt_books 路径：迁移后有声书有字幕没声音 |
| [BUG-1574](bugs/BUG-1574-srt-audio-picker-const-list.md) | ✅ | ✅ | 书架「重新定位 SRT 音频」取消选择器崩溃：pickRealFilePaths 返回不可变常量空列表，调用方 sort 抛 UnsupportedError |
| [BUG-1573](bugs/BUG-1573-server-lifecycle-manual-isolation.md) | ✅ | ✅ | 互联 host 启动前段异常逃逸 + dispose 顺序 + 手动同步通道未隔离 |
| [BUG-1572](bugs/BUG-1572-aggregate-push-tombstone.md) | ✅ | ✅ | 聚合上行快照不过墓碑导致已删统计/收藏复活 |
| [BUG-1571](bugs/BUG-1571-prompt-queue-cross-channel.md) | ✅ | ✅ | 双通道同步弹窗单飞槽跨通道丢候选 |
| [BUG-1570](bugs/BUG-1570-remote-lookup-drops-fields.md) | ✅ | ✅ | 远端查词响应的 truncated/headwordCount/kanjiResults 被 client 丢弃 |
| [BUG-1569](bugs/BUG-1569-sync-auto-trigger-lifecycle.md) | ✅ | ✅ | 互联自动同步触发层三缺口：离线探测零退避·合集观察者关库不卸载·sweep 丢弃退出书同步 |
| [BUG-1568](bugs/BUG-1568-video-stream-token-unbounded.md) | ✅ | ✅ | 视频流 token 签发侧无上限无过期清理 |
| [BUG-1567](bugs/BUG-1567-interconnect-request-timeouts.md) | ✅ | ✅ | 互联小型请求普遍缺超时且挂死请求占住远端清单缓存槽 |
| [BUG-1566](bugs/BUG-1566-interconnect-channel-consumers-cloud-only.md) | ✅ | ✅ | 词典删除只传播云通道、比较对话框只解析云后端：只开互联的用户两条路都断 |
| [BUG-1565](bugs/BUG-1565-remote-book-delete-partial-no-refresh.md) | ✅ | ✅ | 远端书删除半成功不刷新列表：书已删仍留幽灵卡，提示语与实情相反 |
| [BUG-1564](bugs/BUG-1564-cover-backfill-m3u8-churn.md) | ✅ | ✅ | 封面回填对m3u8清单反复ffmpeg抽帧失败重试白烧CPU |
| [BUG-1563](bugs/BUG-1563-interconnect-host-failure-swallowed.md) | ✅ | ✅ | 互联 host 换 token/开 TLS 的重启结果被丢弃、设为备份后端无 catch，失败静默把 host 打没 |
| [BUG-1562](bugs/BUG-1562-interconnect-client-panel-stale-and-race.md) | ✅ | ✅ | 互联客户端面板：已连接状态不刷新、手动配对探测窗口无忙态可并发、弹窗返回后无 mounted 守卫 |
| [BUG-1561](bugs/BUG-1561-interconnect-download-failure-invisible.md) | ✅ | ✅ | 互联下载失败态只写进内存永不上屏，任务表只增不减、页面 dispose 后零提示 |
| [BUG-1560](bugs/BUG-1560-interconnect-enable-toggle-stale-cache.md) | ✅ | ✅ | 来源页互联开关绕过设置页状态：模块级缓存永不重读，设置页开关与 section 显隐显示旧值到重启 |
| [BUG-1559](bugs/BUG-1559-interconnect-restore-auth-resets-resolved-address.md) | ✅ | ✅ | restoreAuth 把已解析地址打回候选[0] 而 _sessionResolved 仍为 true，不再重探 |
| [BUG-1558](bugs/BUG-1558-interconnect-paired-peer-list-stale.md) | ✅ | ✅ | 配对成功后已配对设备列表不刷新（controller 落库不通知） |
| [BUG-1557](bugs/BUG-1557-interconnect-tofu-fingerprint-check-order.md) | ✅ | ✅ | TOFU 指纹比对顺序倒置 + 编辑地址留旧指纹且无清除入口 |
| [BUG-1556](bugs/BUG-1556-interconnect-pair-session-ttl-before-approval.md) | ✅ | ✅ | 配对会话 TTL 从审批前起算：host 审批慢就必配不上，且过期被报成「对端拒绝」 |
| [BUG-1555](bugs/BUG-1555-interconnect-v1-pair-pin-bypass.md) | ✅ | ✅ | v1 /api/pair 绕过 PIN 强制：公网入站一次「允许」即拿到权限最大的共享 token |
| [BUG-1554](bugs/BUG-1554-lan-discovery-browser-orphan.md) | ✅ | ✅ | LAN 发现 startDiscovery 无幂等/无 dispose 守卫，重扫与关页竞态留下孤儿 Bonsoir browser |
| [BUG-1553](bugs/BUG-1553-interconnect-pair-failure-reason-lost.md) | ✅ | ✅ | 配对失败原因被压平：限速 429 / TLS 指纹不符 / 超时全说成「配对失败」且不留日志 |
| [BUG-1552](bugs/BUG-1552-sync-channel-failure-cascades.md) | ✅ | ✅ | 云备份通道抛异常直接终止通道循环，互联通道整轮不跑（「并存互不干扰」不成立） |
| [BUG-1551](bugs/BUG-1551-interconnect-server-start-race.md) | ✅ | ✅ | 互联服务开关竞态：并发 start 抢同一端口、catch 清掉别人的句柄，host 在跑却显示已停止且关不掉 |
| [BUG-1550](bugs/BUG-1550-interconnect-peer-token-single-slot.md) | ✅ | ✅ | 互联配对第二台对端后整体瘫痪：per-peer token 只有一个全局槽 + 401 株连全部候选 |
| [BUG-1549](bugs/BUG-1549-anki-toast-empty-deckname.md) | ✅ | ✅ | AnkiConnect 制卡成功 toast 牌组名为空——成功结果不带实际落卡牌组名，调用点事后从 selectedDeckName 猜 |
| [BUG-1548](bugs/BUG-1548-resource-search-wrong-season-ranking.md) | ✅ | ✅ | 资源搜索结果错季混排：结果只按 seeders 排序，无标题/季号相关度 |
| [BUG-1547](bugs/BUG-1547-tmdb-unconfigured-scrape-all-fails.md) | ✅ | ✅ | TMDB 未配置时全部刮削整批失败：resolver 不回退到零密钥的 Bangumi/AniList，且错误是英文裸串 |
| [BUG-1546](bugs/BUG-1546-settings-width-text-truncation.md) | ✅ | ✅ | 设置页限宽与描述/集标题截断显示不全 |
| [BUG-1545](bugs/BUG-1545-kon-collection-detail-crash.md) | ✅ | ✅ | 视频起播时 hwdec=auto 抢先下发，CUDA 硬解初始化崩溃整个进程（Windows/NVIDIA） |
| [BUG-1544](bugs/BUG-1544-episode-number-follow-parsed.md) | ✅ | ✅ | 选集卡片序号用导入顺位号而非文件名解析出的真实集数 |
| [BUG-1543](bugs/BUG-1543-season-split-not-splitting.md) | ✅ | ✅ | 合集分季识别吃不下「标题 2 - 集号」形态，多季全挤进第 1 季 |
| [BUG-1542](bugs/BUG-1542-collection-continue-wrong-episode.md) | ✅ | ✅ | 合集继续播放选错集：选条目层只按位置取最靠后有痕迹成员，忽略最近播放时刻 |
| [BUG-1541](bugs/BUG-1541-gamepad-bt-idle-dead.md) | ✅ | ✅ | 蓝牙手柄待机断连后按键永久失效，必须重启 app |
| [BUG-1540](bugs/BUG-1540-download-task-error-detail.md) | ✅ | ✅ | 下载任务卡错误展示：英文裸串整句铺开、无点击详情、chip 未本地化 |
| [BUG-1539](bugs/BUG-1539-resource-search-button-dead.md) | ✅ | ✅ | 下载资源页手动搜索按钮禁用但无任何原因提示 |
| [BUG-1538](bugs/BUG-1538-download-proxy-default-direct.md) | ✅ | ✅ | 下载域默认走系统代理而非直连，发现聚合来源需钉死不随代理分叉 |
| [BUG-1537](bugs/BUG-1537-settings-subtitle-ellipsis-single-line.md) | ✅ | ✅ | 设置行说明文字被压成单行省略号（ellipsis + maxLines:null） |
| [BUG-1536](bugs/BUG-1536-horizontal-row-steals-vertical-wheel.md) | ✅ | ✅ | 视频首页横滚行抢走整页纵向滚动（应 Shift+滚轮才横滚） |
| [BUG-1535](bugs/BUG-1535-download-task-details-service-unavailable.md) | ✅ | ✅ | 下载服务未启动时任务详情打不开 |
| [BUG-1534](bugs/BUG-1534-download-task-detail-path-overflow.md) | ✅ | ✅ | 下载任务详情长路径溢出 |
| [BUG-1533](bugs/BUG-1533-video-discovery-filter-height.md) | ✅ | ✅ | 视频发现筛选控件高度不一致 |
| [BUG-1532](bugs/BUG-1532-download-task-details-offline-backend.md) | ✅ | ✅ | 下载任务详情被离线原后端阻断 |
| [BUG-1531](bugs/BUG-1531-video-discovery-long-anime-movie-dedup.md) | ✅ | ✅ | 发现页同一单集长篇动画电影被重复展示 |
| [BUG-1530](bugs/BUG-1530-mihon-cover-disk-cache.md) | ✅ | ✅ | Mihon 在线漫画封面刷新重复下载 |
| [BUG-1529](bugs/BUG-1529-video-discovery-genre-facet-pollution.md) | ✅ | ✅ | 视频发现页类型菜单混入年份日期 |
| [BUG-1528](bugs/BUG-1528-video-discovery-cover-disk-cache.md) | ✅ | ✅ | 视频发现与系列页封面刷新重复下载 |
| [BUG-1527](bugs/BUG-1527-video-discovery-card-overflow-year-input.md) | ✅ | ✅ | 视频发现卡片溢出且年份下拉过长 |
| [BUG-1526](bugs/BUG-1526-extension-side-panel-row-seek.md) | ✅ | ✅ | 浏览器侧边栏字幕行点击不能跳转 |
| [BUG-1525](bugs/BUG-1525-extension-side-panel-lookup-latency.md) | ✅ | ✅ | 浏览器侧边栏查词存在可感知延迟 |
| [BUG-1524](bugs/BUG-1524-download-task-delete-pause.md) | ✅ | ✅ | Task deletion is blocked when backend pause fails |
| [BUG-1523](bugs/BUG-1523-download-task-resume.md) | ✅ | ✅ | Cancelled download tasks cannot be resumed |
| [BUG-1522](bugs/BUG-1522-torrent-tracker-utf8.md) | ✅ | ✅ | Tracker detail JSON rejects localized backend errors |
| [BUG-1521](bugs/BUG-1521-torrent-tracker-refresh-coupled.md) | ✅ | ✅ | 详情Tracker刷新被其他请求阻塞 |
| [BUG-1520](bugs/BUG-1520-torrent-detail-dropped-tab-refresh.md) | ✅ | ✅ | 下载详情切换标签时Tracker刷新被丢弃 |
| [BUG-1519](bugs/BUG-1519-video-download-missing-embedded-recovery.md) | ✅ | ✅ | 内置下载任务丢失后无法重新入队 |
| [BUG-1518](bugs/BUG-1518-download-task-delete-service-unavailable.md) | ✅ | ✅ | 下载服务未启动时任务删除无效 |
| [BUG-1517](bugs/BUG-1517-download-detail-missing-backend-task.md) | ✅ | ✅ | 下载详情未区分后端任务已丢失 |
| [BUG-1516](bugs/BUG-1516-update-manifest-dead-asset-404.md) | ✅ | ✅ | 更新清单保留已被 prune 的资产条目，客户端下载必 404 |
| [BUG-1515](bugs/BUG-1515-parent-extras-split-series.md) | ✅ | ✅ | 父作品短篇被错误拆成独立系列卡 |
| [BUG-1514](bugs/BUG-1514-subscription-episode-selection-order.md) | ✅ | ✅ | 订阅选集季号错误、重复下载且顺序按完成时间乱序 |
| [BUG-1513](bugs/BUG-1513-subscription-first-episode-skipped.md) | ✅ | ✅ | 发现订阅跳过所选首集 |
| [BUG-1512](bugs/BUG-1512-download-task-empty-overlay-metrics.md) | ✅ | ✅ | 下载任务空态遮挡且缺少实时指标 |
| [BUG-1511](bugs/BUG-1511-subscription-embedded-backend-missing.md) | ✅ | ✅ | 订阅创建后因内置下载引擎缺失而全部卡在需处理 |
| [BUG-1510](bugs/BUG-1510-migration-import-completion-pref-on-closed-db.md) | ✅ | ✅ | 导入完成标志写已关闭的 drift 连接：合并其实成功却谎报『校验未通过已保留待重传』，而批次文件已被删 |
| [BUG-1509](bugs/BUG-1509-jimaku-dialog-size-search-jank.md) | ✅ | ✅ | Jimaku 字幕框偏小且搜索首帧卡顿 |
| [BUG-1508](bugs/BUG-1508-migration-v79-legacy-video-tag-column.md) | ✅ | ✅ | v79 标签迁移不兼容旧 video_book_uid 列导致启动失败 |
| [BUG-1507](bugs/BUG-1507-video-shader-nested-cards.md) | ✅ | ✅ | 视频画质增强嵌入设置重复嵌套卡片 |
| [BUG-1506](bugs/BUG-1506-video-drag-seek-guard-stale-anchor.md) | ✅ | ✅ | 视频横滑 seek 守卫锚点在 BUG-1485 后失效 |
| [BUG-1505](bugs/BUG-1505-migration-import-failure-force-restart.md) | ✅ | ✅ | 迁移导入失败被强制重启带走：页面与失败原因一起消失，错误日志 0 条 |
| [BUG-1504](bugs/BUG-1504-subtitle-drop-attach-silent-failure.md) | ✅ | ✅ | 拖放字幕到视频卡失败无任何提示 |
| [BUG-1503](bugs/BUG-1503-sync-push-book-no-display-title.md) | ✅ | ✅ | 本端把书 push 给 host 时不带显示名（裸 epub 上传无元数据） |
| [BUG-1502](bugs/BUG-1502-sync-override-title-lww.md) | ✅ | ✅ | 书改名跨端合并无时刻列做不了 LWW（第二次改名传不到子设备） |
| [BUG-1501](bugs/BUG-1501-video-episode-click-outside-close.md) | ✅ | ✅ | 选集横轨只能点 X 关闭，点击视频区域无效 |
| [BUG-1500](bugs/BUG-1500-dict-concurrent-import-temp-race.md) | ✅ | ✅ | 词典手动下载与静默自动更新无互斥，共用 import_temp 互相删除 |
| [BUG-1499](bugs/BUG-1499-dict-download-no-cancel-no-background.md) | ✅ | ✅ | 词典下载进度框无法取消也无法后台化 |
| [BUG-1498](bugs/BUG-1498-outbound-links-bypass-app-proxy.md) | ✅ | ✅ | 多条出站链路绕过统一代理层 |
| [BUG-1497](bugs/BUG-1497-remote-download-progress-fake-importer-no-db-row.md) | ✅ | ✅ | 远端书下载进度回填测试假 importer 不落库，v82 uid 闸门后回填永不发生 |
| [BUG-1496](bugs/BUG-1496-collection-member-entrykey-uid-test-stale.md) | ✅ | ✅ | 合集详情焦点测试用 bookKey 加成员，v83 entryKey 切 uid 后合集行不渲染 |
| [BUG-1495](bugs/BUG-1495-dashboard-drift-watch-teardown-timer.md) | ✅ | ✅ | 首页 dashboard widget 测试全挂：drift .watch() 隔离清单漏了新增消费方 |
| [BUG-1494](bugs/BUG-1494-mining-guards-stale-addminingcount.md) | ✅ | ✅ | 制卡记账守卫仍钉 addMiningCount，P4 写侧收敛后把红带进 develop |
| [BUG-1493](bugs/BUG-1493-dict-download-no-proxy-no-progress.md) | ✅ | ✅ | 词典下载不走系统代理、无超时，且下载/导入阶段无可归因进度 |
| [BUG-1492](bugs/BUG-1492-dict-update-stale-lookup-cache.md) | ✅ | ✅ | 词典覆盖导入/在线更新后查词缓存不失效，更新完的词典查不到词 |
| [BUG-1491](bugs/BUG-1491-anki-dedup-serial-delete.md) | ✅ | ✅ | Anki 媒体去重逐个删除过慢 |
| [BUG-1490](bugs/BUG-1490-desktop-non-utf8-subtitle-unsupported.md) | ✅ | ✅ | 桌面端非 UTF-8 字幕全被误报为不支持 |
| [BUG-1489](bugs/BUG-1489-media-kind-guard-frozen-migration.md) | ✅ | ✅ | MediaKind 复合键守卫误判迁移冻结字面量 |
| [BUG-1488](bugs/BUG-1488-sync-book-rename-display-title.md) | ✅ | ✅ | 母设备重命名的书同步到子设备仍显示原书名 |
| [BUG-1487](bugs/BUG-1487-ios-popup-furigana-webkit.md) | ✅ | ✅ | iOS 查词弹窗振假名渲染异常 |
| [BUG-1486](bugs/BUG-1486-waveform-align-strip-list-out-of-sync.md) | ✅ | ✅ | 波形对轴面板上下字幕不一致 |
| [BUG-1485](bugs/BUG-1485-mobile-video-drag-seek-sensitivity.md) | ✅ | ✅ | 移动端视频横滑 seek 灵敏度过高 |
| [BUG-1484](bugs/BUG-1484-subtitle-list-follow-nearest-cue.md) | ✅ | ✅ | 字幕列表打开时未定位到最近字幕 |
| [BUG-1483](bugs/BUG-1483-webview2-userdata-readonly-install.md) | ✅ | ✅ | Windows 装进不可写目录后 WebView2 数据目录建不出来（启动必弹错 + 更新失败） |
| [BUG-1482](bugs/BUG-1482-video-resource-dropdown-overflow.md) | ✅ | ✅ | 资源搜索对话框下拉框横向溢出 |
| [BUG-1481](bugs/BUG-1481-rolling-channel-shared-across-products.md) | ✅ | ✅ | fushi 与 hibiki 共用同一套发布通道，hibiki 自更新被结构性阻断 |
| [BUG-1480](bugs/BUG-1480-gal-passthrough-click-lookup.md) | ✅ | ✅ | 穿透态点不了文字查词：整窗 WS_EX_TRANSPARENT 让字和背景一视同仁 |
| [BUG-1479](bugs/BUG-1479-gal-lookup-card-covered-by-game.md) | ✅ | ✅ | gal 查词卡被游戏盖住：置顶只设一次、永不重申 |
| [BUG-1478](bugs/BUG-1478-gal-workbench-char-level-lookup.md) | ✅ | ✅ | 捕获工作台只能点整词、点不了单个字；加载更多按 glossary 行递增上限 |
| [BUG-1477](bugs/BUG-1477-gal-japanese-locale-no-switch.md) | ✅ | ✅ | 汉化版被强制转区后启动即闪退：转区没有开关，判据把「32 位」当成「日文原版」 |
| [BUG-1476](bugs/BUG-1476-migration-settings-never-merged.md) | ✅ | ✅ | 跨包名迁移不搬任何设置：merge 引擎从不消费 settings 类别 |
| [BUG-1475](bugs/BUG-1475-gal-utterance-settle-drops-closing-tail.md) | ✅ | ✅ | 切句时收敛裸 return，最后 250ms 已进环的 PCM 从未被读走 |
| [BUG-1474](bugs/BUG-1474-gal-picker-dialog-cramped-and-single-line-preview.md) | ✅ | ✅ | hook 选择弹窗过小/标题截断/预览只有一句 |
| [BUG-1473](bugs/BUG-1473-gal-mining-serial-capture-and-raw-png.md) | ✅ | ✅ | gal 制卡慢：画面与语音串行 + 静态截图全分辨率 PNG 直送 Anki |
| [BUG-1472](bugs/BUG-1472-lookup-term-budget-counts-glossaries.md) | ✅ | ✅ | 查词只出一个读音：maximumTerms 按 glossary 行计预算吃掉其它读音 |
| [BUG-1471](bugs/BUG-1471-gal-overlay-gesture-state-stuck.md) | ✅ | ✅ | galgame 浮窗跑久了失去点击响应：手势事务只认 WM_LBUTTONUP 一个终止条件 |
| [BUG-1470](bugs/BUG-1470-gal-selected-thread-publish-filter.md) | ✅ | ✅ | 选中台词线程后工作台正文为空：发布期过滤器丢掉同 hook 面兄弟行 |
| [BUG-1469](bugs/BUG-1469-futamata-kirikiri-launch-av.md) | ✅ | ✅ | 恋爱成双由 Hibiki 早注入后 Access Violation |
| [BUG-1468](bugs/BUG-1468-video-home-card-footer-spacing.md) | ✅ | ✅ | 视频主页卡片底部信息留白过多 |
| [BUG-1467](bugs/BUG-1467-video-home-badge-semantics.md) | ✅ | ✅ | 视频主页角标语义不一致 |
| [BUG-1466](bugs/BUG-1466-re-zero-metadata-match.md) | ✅ | ✅ | Re Zero 罗马字标题无法通过 TMDB 严格识别 |
| [BUG-1465](bugs/BUG-1465-video-series-poster.md) | ✅ | ✅ | 系列页未使用规范作品竖版海报 |
| [BUG-1464](bugs/BUG-1464-video-re0-scrape-planning.md) | ✅ | ✅ | re0 特典误作作品且主剧季标题识别失败 |
| [BUG-1463](bugs/BUG-1463-video-series-detail-layout.md) | ✅ | ✅ | 系列详情重复、底部窄栏与首页播放目标错误 |
| [BUG-1462](bugs/BUG-1462-mushoku-metadata-backfill.md) | ✅ | ✅ | 无职转生严格匹配无法人工确认且详情与剧集标题未回填 |
| [BUG-1461](bugs/BUG-1461-himouto-tmdb-localized-title.md) | ✅ | ✅ | Himouto 罗马字标题被 TMDB 本地化结果严格门控拒绝 |
| [BUG-1460](bugs/BUG-1460-win-installer-legacy-delete-rollback.md) | ✅ | ✅ | Windows 升级中途失败后 app 彻底消失：[InstallDelete] 先删旧名二进制且不可回滚 |
| [BUG-1459](bugs/BUG-1459-installer-appdir-process-lock.md) | ✅ | ✅ | 安装器无法替换被残留子进程锁定的文件 |
| [BUG-1458](bugs/BUG-1458-sync-collections-tombstone-day-red.md) | 🚧 | 🚧 | 集合同步墓碑用例在develop稳定红-疑日期敏感 |
| [BUG-1457](bugs/BUG-1457-ai6-clean-voice.md) | ✅ | ✅ | AI6 制卡误用混合 BGM |
| [BUG-1456](bugs/BUG-1456-manga-source-preview-loading.md) | ✅ | ✅ | 漫画源预览并发拉图、超时与重复操作 |
| [BUG-1455](bugs/BUG-1455-lookup-popup-reactivates-main-window.md) | ✅ | ✅ | 拖动或缩放查词弹窗会把主窗口抬到前台 |
| [BUG-1454](bugs/BUG-1454-kana-compound-popup-selection.md) | ✅ | ✅ | 查词结果正文含假名词被 ruby 占位文本截断 |
| [BUG-1453](bugs/BUG-1453-video-gamepad-synthetic-right-click.md) | ✅ | ✅ | 手柄按键同时触发视频动作与右键菜单 |
| [BUG-1452](bugs/BUG-1452-gal-unselected-thread-implies-audio.md) | ✅ | ✅ | 未选择台词线程时仍显示正在监听与句级音频 |
| [BUG-1451](bugs/BUG-1451-popup-copy-shortcut-and-context-menu.md) | ✅ | ✅ | 查词弹窗无法复制（Ctrl+C 与右键「复制」都无效） |
| [BUG-1450](bugs/BUG-1450-windows-ime-swallows-shortcuts.md) | ✅ | ✅ | 中文输入法激活时全表面快捷键失效（IME 吞键） |
| [BUG-1449](bugs/BUG-1449-gal-helper-bundled-as-plain-files.md) | ✅ | ✅ | helper 改为构建期解压随包，消灭需与本体同步的第二份副本 |
| [BUG-1448](bugs/BUG-1448-gal-helper-version-check-short-circuited.md) | ✅ | ✅ | injector 存在即跳过 ensureInjector，随包新组件永不换入 |
| [BUG-1447](bugs/BUG-1447-manga-remote-ocr-probe-ignores-models-ready.md) | ✅ | ✅ | 远端 OCR probe 只校验 supported 不校验 modelsReady，模型未下载的主机照样可选，白传一整卷才报错 |
| [BUG-1446](bugs/BUG-1446-gal-fallback-detail-dropped-in-session-card.md) | ✅ | ✅ | galgame 降级状态卡丢弃 injectorDetail，版本对照证据永远看不到 |
| [BUG-1445](bugs/BUG-1445-ffmpeg-min-macos-arch-and-dead-dlls.md) | ✅ | ✅ | ffmpeg-min：macOS 二进制 arm64-only 无守卫钉住，Windows 两个 MinGW 运行时 DLL 是死重 |
| [BUG-1444](bugs/BUG-1444-v68-media-images-fk-parent-missing.md) | ✅ | ✅ | v68 迁移 INSERT media_images 在外键开启时因 FK 父表缺席抛 no such table，整条 onUpgrade 中断 |
| [BUG-1443](bugs/BUG-1443-macos-vendored-ffmpeg-homebrew-dylib.md) | ✅ | ✅ | macOS 随包 ffmpeg 动态依赖 Homebrew dylib，干净机器上 dyld 崩溃 |
| [BUG-1442](bugs/BUG-1442-spread-key-bridge-single-scope.md) | ✅ | ✅ | 双页 spread 键桥只能解析 reader scope，跨 scope 动作在 spread 里恒解析不到 |
| [BUG-1441](bugs/BUG-1441-manga-extension-filter-and-lag.md) | ✅ | ✅ | 漫画扩展列表筛选不生效 + 语言下拉卡顿 |
| [BUG-1440](bugs/BUG-1440-video-subtitle-frz-origin-not-anchor.md) | ✅ | ✅ | \frz 绕盒中心而非 \an 锚点旋转，竖排整列左移出框 |
| [BUG-1439](bugs/BUG-1439-video-subtitle-list-karaoke-chain-merge.md) | ✅ | ✅ | 字幕列表把整首 OP 歌词链式合并成一条逐字交错的乱码 |
| [BUG-1438](bugs/BUG-1438-context-menu-ui-scale.md) | ✅ | ✅ | 右键/上下文菜单不吃界面大小：漫画菜单错位 + 阅读器菜单双重缩放 |
| [BUG-1437](bugs/BUG-1437-renumber-selfcheck-blind.md) | ✅ | ✅ | renumber 自校验与替换共用同一扫描器，漏改文件被谎报零残留 |
| [BUG-1436](bugs/BUG-1436-collection-combine-uses-selection-order.md) | ✅ | ✅ | 批量组合成合集：成员按点选顺序落 sortIndex，选集列表乱序 |
| [BUG-1435](bugs/BUG-1435-video-folder-import-episode-title-in-series.md) | ✅ | ✅ | 按文件夹导入：SxxExx 后的分集标题并进系列名，同一部番分不到一组 |
| [BUG-1434](bugs/BUG-1434-mokuro-book-ocr-no-images.md) | ✅ | ✅ | 已导入的 mokuro 漫画在 OCR 向导被误判为没有找到图片 |
| [BUG-1433](bugs/BUG-1433-mokuro-download-no-retry.md) | ✅ | ✅ | mokuro.moe 卷下载失败后既无自动重试也无手动重试入口 |
| [BUG-1432](bugs/BUG-1432-ime-physical-key-ledger.md) | ✅ | ✅ | TODO-2652「三处快捷键台账仍记裸 logicalKey」经查证伪：`LogicalKeyboardKey.process` 在 5 个出包平台上根本不可达 |
| [BUG-1431](bugs/BUG-1431-mokuro-source-belongs-with-extensions.md) | ✅ | ✅ | mokuro.moe 挂在本地扫描根下，应与漫画扩展同级 |
| [BUG-1430](bugs/BUG-1430-subtitle-obscure-switch-lag.md) | ✅ | ✅ | 切换字幕遮罩模式卡顿：两次事务落盘 + UI 等落盘 + 全局广播重建全 app |
| [BUG-1429](bugs/BUG-1429-bug-tool-number-pool-misses-uncommitted-worktrees.md) | ✅ | ✅ | bug.dart 取号扫不到并发工作区未提交的 bug 文件，一天连撞六次 |
| [BUG-1428](bugs/BUG-1428-zero-context-patch-drift-silent.md) | ✅ | ✅ | 零上下文补丁漂移无声：git apply --unidiff-zero 对上游漂移 exit 0 后盲插 |
| [BUG-1427](bugs/BUG-1427-mobile-mining-ffmpeg-stuck-6-0.md) | ✅ | 🚧 | 移动端制卡链 FFmpeg 停在 6.0，上游已迁到 ffmpeg-kit-next (FFmpeg 8.1.2) |
| [BUG-1426](bugs/BUG-1426-spread-input-bridges.md) | ✅ | ✅ | 双页 spread 页滚轮与左右翻页失效 |
| [BUG-1425](bugs/BUG-1425-md3-guard-allowlist-drift.md) | ✅ | ✅ | MD3 守卫豁免与实际命中脱节：四处裸 Material chrome 静默放行 + fontSizeFactor 绕过判据 + 过期豁免 |
| [BUG-1424](bugs/BUG-1424-manga-escape-dead-key.md) | ✅ | ✅ | 漫画阅读器里 Esc 是死键：无词典弹窗时退不出漫画 |
| [BUG-1423](bugs/BUG-1423-reader-floating-chrome-shortcut.md) | ✅ | ✅ | 阅读器悬浮控制栏快捷键未驱动临时显隐状态 |
| [BUG-1422](bugs/BUG-1422-shortcut-capture-ime-physical.md) | ✅ | ✅ | 快捷键录入在 IME 下把物理 Z 存成 Process |
| [BUG-1421](bugs/BUG-1421-macos-release-no-bundled-ffmpeg.md) | ✅ | ✅ | macOS 发布产物从不捆绑 ffmpeg，桌面制卡全链在未装 ffmpeg 的 Mac 上失效 |
| [BUG-1420](bugs/BUG-1420-desktop-ffprobe-never-bundled.md) | ✅ | ✅ | 桌面 ffprobe 从未被构建或捆绑，内封字幕字体与音频元数据在干净机器上静默失效 |
| [BUG-1419](bugs/BUG-1419-webview2-sticky-mouse-buttons-block-lookup.md) | ✅ | ✅ | Windows 阅读器右键后左键点击只出蓝色选区、查词失效（WebView2 鼠标键状态粘滞） |
| [BUG-1418](bugs/BUG-1418-manga-reader-ocr-paired-host-missing.md) | ✅ | ✅ | 阅读器整卷 OCR 看不到「配对主机」选项：openBookOcr 漏传 remoteRunner |
| [BUG-1417](bugs/BUG-1417-anime-download-added-activity.md) | ✅ | ✅ | 番剧下载自动入库不记 added 活动事件 |
| [BUG-1416](bugs/BUG-1416-netflix-still-frame-at-mine-time.md) | ✅ | ✅ | Netflix 沉浸捕获选静态帧时取的是片段首帧，不是制卡那一刻的帧 |
| [BUG-1415](bugs/BUG-1415-ci-mextension-upstream-404.md) | ✅ | ✅ | CI macos/windows/publish 全红：Mihon 桌面 runtime 构建 git clone 已 404 的 M-Extension-Server |
| [BUG-1414](bugs/BUG-1414-md3-manga-fontsize-guard.md) | ✅ | ✅ | manga.json 回写触发 MD3 fontSize 守卫，develop CI 单测门变红 |
| [BUG-1413](bugs/BUG-1413-local-audio-busy-swallowed-as-miss.md) | ✅ | ✅ | 本地音频库 SQLITE_BUSY 被吞成与「真没这词」同形的 null |
| [BUG-1412](bugs/BUG-1412-activity-identity-gates.md) | ✅ | ✅ | 游戏活动身份回退过宽：同名条目取第一个 / 脏 key 误绑封面 |
| [BUG-1406](bugs/BUG-1406-libmpv-ffmpeg-version-guard-first-match.md) | ✅ | ✅ | libmpv FFmpeg 版本守卫只校验第一个匹配，单 ABI 静默降级不报红 |
| [BUG-1400](bugs/BUG-1400-appaths-prefs-channel-fakeasync-deadlock.md) | ✅ | ✅ | AppPaths 解析穿真实 prefs 通道，fake async 相位一次调用钉死整个 isolate（互联下载登记测试 flaky） |
| [BUG-1394](bugs/BUG-1394-cover-write-guard-cross-file.md) | ✅ | ✅ | 封面写盘守卫的跨文件派生覆盖洞：番剧下载封面绕过 BUG-1118 收口 |
| [BUG-1393](bugs/BUG-1393-collection-member-poster.md) | ✅ | ✅ | 合集子篇被自动刮成作品级竖版海报，且作品海报被整个丢弃 |
| [BUG-1392](bugs/BUG-1392-md3-chrome-guard-collection-prs.md) | ✅ | ✅ | 合集三 PR 绕过 MD3 页面 chrome 守卫：CheckboxListTile / 手抄封面角标 / 硬编码 fontSize 直接把 develop 打红 |
| [BUG-1386](bugs/BUG-1386-webview-renderer-gone-kills-app.md) | ✅ | ✅ | Android renderer 被回收时未接管 onRenderProcessGone，整个 app 被系统杀掉 |
| [BUG-1381](bugs/BUG-1381-lyrics-bottom-reserve-guard.md) | ✅ | ✅ | 歌词底栏预留守卫锚在实现写法上，PR#670 合并 Padding 后 develop 单测红 |
| [BUG-1380](bugs/BUG-1380-wheel-gate-token-consumed-before-paginate.md) | ✅ | ✅ | 分页滚轮闸门在换章加载期消费手势 token，整段横向惯性被吞 |
| [BUG-1373](bugs/BUG-1373-ios-pod-install-license-file-type.md) | ✅ | ✅ | iOS pod install 断在 license 校验：LICENSE.GPLv3 扩展名不被 CocoaPods 接受 |
| [BUG-1372](bugs/BUG-1372-android-appsmoke-prewarm-webview-renderer-kills-app.md) | ✅ | ✅ | Android appSmoke：预热 headless WebView 永不销毁，renderer 被 OOM kill 后连坐杀整个 app 进程 |
| [BUG-1365](bugs/BUG-1365-local-audio-query-races-binding-index-build.md) | ✅ | ✅ | 桌面本地音频查询与绑定期建索引竞态：撞锁被吞成 null＝「暂无发音」（CI flaky） |
| [BUG-1364](bugs/BUG-1364-search-placeholder-covers-dialog.md) | ✅ | ✅ | 搜索中占位层未接对话框隐藏计数，可能盖住对话框 |
| [BUG-1358](bugs/BUG-1358-schema-guard-handwritten-comment-strip.md) | ✅ | ✅ | PR#679 新守卫手写 startsWith('//') 剥注释，违反 source_guard 纪律，develop 单测门红 |
| [BUG-1353](bugs/BUG-1353-ci-macos-bsd-sed-inplace.md) | ✅ | ✅ | CI macos/ios 作业固定红：TMDB key 注入用了 GNU-only 的裸 sed -i |
| [BUG-1352](bugs/BUG-1352-ci-package-tests-schema-literal.md) | ✅ | ✅ | CI Run package tests 红：packages 侧 schemaVersion 等值断言漏跟 v66 |
| [BUG-1351](bugs/BUG-1351-scan-playlist-import-no-added-activity.md) | ✅ | ✅ | 扫描导入新播放列表合集不落 added 活动事件 |
| [BUG-1350](bugs/BUG-1350-dashboard-activity-cross-series-merge.md) | ✅ | ✅ | 首页活动时间轴同日同集号跨作品被合并吞掉观看记录 |
| [BUG-1349](bugs/BUG-1349-collection-detail-escape-dead.md) | ✅ | ✅ | 合集详情页按Esc不退出（焦点导航开启时全局Esc解析不到路由被吞） |
| [BUG-1348](bugs/BUG-1348-gdrive-signin-token-exchange-direct-connect.md) | ✅ | ✅ | 谷歌云盘桌面登录：token 交换裸直连不走代理，浏览器已授权但 app 超时 |
| [BUG-1347](bugs/BUG-1347-dismiss-dict-mouse-popup-surface.md) | ✅ | ✅ | 关词典的鼠标键/快捷键在查词弹窗表面无效（Windows 指针与焦点所有权） |
| [BUG-1346](bugs/BUG-1346-gal-text-lane-v13-squeeze.md) | ✅ | ✅ | galgame 文本捕获：256 槽全局 FIFO 挤压导致放开非胜出线程必然复现 BUG-1159（IPC v13 按线程分道根治） |
| [BUG-1345](bugs/BUG-1345-gal-ipc-contract-host-copy-drift.md) | ✅ | ✅ | galgame 捕获报「捕获组件版本与 Hibiki 不一致」：IPC 契约在 host 侧有手抄副本，且处置指向已不存在的动作 |
| [BUG-1344](bugs/BUG-1344-macos-reader-selection-stale.md) | ✅ | ✅ | macOS查词关闭后原文选区高亮残留 |
| [BUG-1343](bugs/BUG-1343-macos-reader-window-drag.md) | ✅ | ✅ | macOS窗口化阅读器缺少可拖拽区域 |
| [BUG-1342](bugs/BUG-1342-macos-trackpad-paged-wheel.md) | ✅ | ✅ | macOS触控板一次滑动连续翻三到四页 |
| [BUG-1341](bugs/BUG-1341-mihon-detail-layout.md) | ✅ | ✅ | Mihon 漫画详情页路由触发布局断言 |
| [BUG-1340](bugs/BUG-1340-mihon-extension-catalog-restart.md) | ✅ | ✅ | 漫画扩展重启后可下载目录消失且无法安装新扩展 |
| [BUG-1339](bugs/BUG-1339-clip-export-mobile-h264-encoder.md) | ✅ | ✅ | 移动端片段导出缺 H.264 编码器导致静默产出不可播文件 |
| [BUG-1338](bugs/BUG-1338-delete-everywhere-srt-and-no-backend.md) | ✅ | ✅ | 「从所有设备删除」两个死角：纯字幕书无效、无同步后端时静默无效 |
| [BUG-1337](bugs/BUG-1337-video-subtitle-list-per-char-karaoke.md) | ✅ | ✅ | 字幕列表把 OP 逐字卡拉OK 列成整屏单字 |
| [BUG-1336](bugs/BUG-1336-mihon-online-ocr-niratan-parity.md) | ✅ | ✅ | Mihon 在线漫画 OCR 横竖排错位且加载缓存调度未对齐 Niratan |
| [BUG-1335](bugs/BUG-1335-video-subtitle-first-frame-font-scale-jump.md) | ✅ | ✅ | 字幕出现后位置动一下才正常（高分屏，特定句子） |
| [BUG-1334](bugs/BUG-1334-manga-card-wrong-spread-page.md) | ✅ | ✅ | 漫画双页模式制卡图片取错成跨页首页 |
| [BUG-1333](bugs/BUG-1333-manga-sentence-fragmented-blocks.md) | ✅ | ✅ | 漫画 Lens 同一气泡被拆成多列导致制卡句子残缺 |
| [BUG-1332](bugs/BUG-1332-video-pos-subtitle-no-controls-dodge.md) | ✅ | ✅ | 带 \pos 的字幕不避让控制条、盖住暂停键 |
| [BUG-1331](bugs/BUG-1331-video-ass-vertical-font-not-supported.md) | ✅ | ✅ | \fn@ 竖排字体未支持导致整行躺倒出屏 |
| [BUG-1330](bugs/BUG-1330-remote-mining-animated-format.md) | ✅ | ✅ | 浏览器扩展远端制卡（YouTube/Netflix）不吃制卡图片格式偏好，恒出 GIF |
| [BUG-1329](bugs/BUG-1329-video-subtitle-menu-not-refreshed-after-download.md) | ✅ | ✅ | 下载/导入字幕后字幕轨列表不刷新，且重新枚举时长时间挂加载条 |
| [BUG-1328](bugs/BUG-1328-ui-font-chain-collapsed-to-single-family.md) | ✅ | ✅ | 界面字体回退链被压成单值：中文默认字形难看、日文缺字逐字乱回退、用户第2条字体永不生效 |
| [BUG-1327](bugs/BUG-1327-video-context-dialog-barrier.md) | ✅ | ✅ | 视频页制卡上下文对话框被查词浮层 barrier 吃掉点击 |
| [BUG-1326](bugs/BUG-1326-popup-ctx-modal-args-stringified.md) | ✅ | ✅ | 调整上下文回点制卡永远点第一个词条 |
| [BUG-1325](bugs/BUG-1325-scrape-all-overwrites-user-chosen-cover.md) | ✅ | ✅ | 「全部刮削」会把用户手动纠正过的封面一并覆盖 |
| [BUG-1324](bugs/BUG-1324-sync-report-auth-failure-untyped.md) | ✅ | ✅ | 同步报告把鉴权失败压成一行字符串：UI 只剩「N 项失败」 |
| [BUG-1323](bugs/BUG-1323-sync-401-403-flattened.md) | ✅ | ✅ | webdav_ops 把 401/403 压成同一个 SyncAuthError：403 被谎报成登录过期还触发登出 |
| [BUG-1322](bugs/BUG-1322-clip-export-mobile-mjpeg-unplayable.md) | ✅ | ✅ | 移动端导出片段MJPEG-MOV体积巨大且普遍无法播放 |
| [BUG-1321](bugs/BUG-1321-clip-export-mismatch-window-collapse.md) | ✅ | ✅ | 选区与字幕文本不一致时长选区导出退化为单句音频 |
| [BUG-1320](bugs/BUG-1320-clip-export-toolong-crosschapter-toast.md) | ✅ | ✅ | 片段导出超时长上限被误报为跨章且上限过紧 |
| [BUG-1319](bugs/BUG-1319-collection-delete-cover-leak.md) | ✅ | ✅ | 删合集只有 1/6 入口回收自有封面：其余五条只删 DB 行，路径随行永久丢失、GC 又扫不到该子目录 = 确定性空间泄漏 |
| [BUG-1318](bugs/BUG-1318-tracking-mapping-stale-after-format-change.md) | ✅ | ✅ | 转化后 Bangumi 映射不复核：epub→manga 后进度静默永久停报 |
| [BUG-1317](bugs/BUG-1317-override-title-key-source-asymmetry.md) | ✅ | ✅ | 漫画/PDF 书改名后首页与统计仍显示旧名：override 键读写不同源 |
| [BUG-1316](bugs/BUG-1316-reader-route-ignores-live-format.md) | ✅ | ✅ | 跳回原文按写死的 EPUB 源打开：漫画/PDF 书用错阅读器 |
| [BUG-1315](bugs/BUG-1315-texthooker-threadless-lines-never-published.md) | ✅ | ✅ | 未选线程门控把无线程身份的行（WebSocket/Textractor 端点）永久丢弃 |
| [BUG-1311](bugs/BUG-1311-interconnect-service-config-403-on-plaintext.md) | ✅ | ✅ | 互联同步每轮都报「认证失败」：明文 host 上无条件请求 service-config |
| [BUG-1310](bugs/BUG-1310-collection-scrape-metadata.md) | ✅ | ✅ | 合集刮削只落封面：作品资料无宿主、合集名不回写 |
| [BUG-1309](bugs/BUG-1309-anime-download-confirm-subs-squeezed.md) | ✅ | ✅ | 下载弹窗确认阶段：Jimaku 选择器挤掉字幕列表，RenderFlex 溢出 10px 且只剩不到一条可见 |
| [BUG-1308](bugs/BUG-1308-popup-dict-style-node-per-section.md) | ✅ | ✅ | 查词弹窗每条目×每词典新建一个 style 节点，触发 10 次全文档样式重算 |
| [BUG-1307](bugs/BUG-1307-dict-engine-max-results-overshoot.md) | ✅ | ✅ | 查词冷路径白解压 20 倍：引擎结果上限硬编码 200 而 Dart 侧只用 maximumTerms |
| [BUG-1305](bugs/BUG-1305-delete-confirm-disclosure.md) | ✅ | ✅ | 删除确认文案与真实删除范围对不上（书架递归删解压目录+有声书；合集正文说反话） |
| [BUG-1304](bugs/BUG-1304-engine-freq-pitch-enrich-before-truncate.md) | ✅ | ✅ | 词典引擎 freq/pitch 在截断前富化：中间结果被重复富化约 3 倍（实测微优化，非秒级根因） |
| [BUG-1303](bugs/BUG-1303-hoshidicts-hash-probe-unbounded.md) | ✅ | ✅ | 词典 hash 探测无界循环 + load() 零边界校验：损坏词典可致查词永久挂死/越界读 |
| [BUG-1302](bugs/BUG-1302-lookup-blocking-network-timeouts.md) | ✅ | ✅ | 查词弹窗被网络超时阻塞数秒（远端查词 remote-first + 逐词条 AnkiConnect 查重） |
| [BUG-1301](bugs/BUG-1301-video-hidden-chrome-steals-focus-ring.md) | ✅ | ✅ | 视频页隐形chrome可聚焦致空焦点框 |
| [BUG-1300](bugs/BUG-1300-focus-ring-stale-rect-on-layout-shift.md) | ✅ | ✅ | 焦点环矩形不随布局位移过期悬空 |
| [BUG-1299](bugs/BUG-1299-continue-cover-portrait-crop.md) | ✅ | ✅ | 竖版海报封面在继续/继续观看/合集详情被裁切或留灰带 |
| [BUG-1298](bugs/BUG-1298-collection-hero-portrait-cover.md) | ✅ | ✅ | 合集详情页 hero 用竖版刮削海报时被 BoxFit.cover 裁成中间一条 |
| [BUG-1297](bugs/BUG-1297-danmaku-scroll-exit.md) | ✅ | ✅ | 滚动弹幕退场突兀：没滑出屏幕就被整条抹掉 |
| [BUG-1296](bugs/BUG-1296-anime-download-task-row-progress-lost.md) | ✅ | ✅ | 下载任务行百分比/确定进度环依赖 downloadStats，「立即导入」一跑就整列消失 |
| [BUG-1295](bugs/BUG-1295-qb-test-connection-undiagnosable.md) | ✅ | ✅ | qB测试连接失败无法自查且本机免密被登录门卡死 |
| [BUG-1294](bugs/BUG-1294-download-tasks-no-speed-traffic.md) | ✅ | ✅ | 下载任务行无速度与流量显示 |
| [BUG-1293](bugs/BUG-1293-embedded-upload-mode-kills-download.md) | ✅ | ✅ | 内置引擎默认关上传误用upload_mode掐死下载 |
| [BUG-1292](bugs/BUG-1292-magpie-bundled-only.md) | ✅ | ✅ | Magpie 内置后仍显示并保留下载路径 |
| [BUG-1291](bugs/BUG-1291-destructive-confirm-checkbox-truncated.md) | ✅ | ✅ | 销毁确认弹窗勾选行文案被单行省略号截断 |
| [BUG-1290](bugs/BUG-1290-bangumi-dashboard-history.md) | ✅ | ✅ | Bangumi 首页卡把映射误当观看历史且不列待手动关联条目 |
| [BUG-1289](bugs/BUG-1289-youtube-caption-track-labels-ambiguous.md) | ✅ | ✅ | YouTube 字幕轨标签退化成语言码且人工/ASR 重名，无法分辨选哪条 |
| [BUG-1288](bugs/BUG-1288-android-video-resume-seek-overwritten.md) | ✅ | ✅ | 安卓视频进入后被踢回开头：恢复 seek 被 loadfile 覆盖 |
| [BUG-1287](bugs/BUG-1287-gal-loopback-flush-no-settle.md) | ✅ | ✅ | galgame 查词/制卡时语音只到句子前半段：loopback 提前收束后不再补全 |
| [BUG-1286](bugs/BUG-1286-gal-lookup-hook-revoked.md) | ✅ | ✅ | galgame 查词浮窗点击失效：低级鼠标钩子被系统吊销后不再重装 |
| [BUG-1285](bugs/BUG-1285-subtitle-plain-mode-inline-color.md) | ✅ | ✅ | 纯字幕模式下行内 \c 主色穿透导致 OP 字幕变黑 |
| [BUG-1284](bugs/BUG-1284-activity-game-cover.md) | ✅ | ✅ | 游戏活动身份不统一导致封面缺失 |
| [BUG-1283](bugs/BUG-1283-nested-popup-custom-font-flash.md) | ✅ | ✅ | 嵌套查词显示前闪过系统字体 |
| [BUG-1282](bugs/BUG-1282-dictionary-redirect-only-entries.md) | ✅ | ✅ | redirect-only 词典条目混入真实释义结果 |
| [BUG-1281](bugs/BUG-1281-dict-auto-update-last-check.md) | ✅ | ✅ | 词典自动更新检查成功但无新版时永远显示从未并重复检查 |
| [BUG-1280](bugs/BUG-1280-spread-chrome-unreachable.md) | ✅ | ✅ | 双页 spread 页唤不出底栏、退不出书 |
| [BUG-1279](bugs/BUG-1279-ext-nested-lookup-inplace.md) | ✅ | ✅ | 浏览器扩展嵌套查词会关掉旧弹窗、跳位并重画原文高亮 |
| [BUG-1278](bugs/BUG-1278-download-settings-content-left.md) | ✅ | ✅ | 下载设置宽屏内容整体贴左且开关被推到远端 |
| [BUG-1277](bugs/BUG-1277-reader-navigation-after-dispose.md) | ✅ | ✅ | 有声书跨章等待后触发已销毁 State 重绘 |
| [BUG-1276](bugs/BUG-1276-dashboard-heatmap-dark-contrast.md) | ✅ | ✅ | 黑色主题下学习活动热力图空周融进背景 |
| [BUG-1275](bugs/BUG-1275-anti-leech-blacklist-range-ban.md) | ✅ | ✅ | 反吸血身份黑名单命中升级整段连坐封禁 |
| [BUG-1274](bugs/BUG-1274-anti-leech-blacklist-download-phase.md) | ✅ | ✅ | 反吸血身份黑名单下载期无差别封禁 |
| [BUG-1273](bugs/BUG-1273-reader-back-swallowed-while-audiobook-playing.md) | ✅ | ✅ | 有声书播放中侧滑返回无效（退出链 await 停播放器） |
| [BUG-1272](bugs/BUG-1272-bangumi-scrape-no-retry.md) | 🚧 | 🚧 | Bangumi 刮削单次请求无重试，链路丢连接直接失败 |
| [BUG-1271](bugs/BUG-1271-popup-autoexpand-rows-unit-mismatch.md) | ✅ | ✅ | 自动展开默认值按本数写进行数槽位，出厂默认从3本变9本 |
| [BUG-1270](bugs/BUG-1270-youtube-live-subtitle-seek-duplicate.md) | ✅ | ✅ | YouTube 实时字幕回跳后重复且累积成长段 |
| [BUG-1269](bugs/BUG-1269-dismiss-dict-popup-surface-input.md) | ✅ | ✅ | 关闭词典的快捷键/鼠标键在弹窗表面仍然无效 |
| [BUG-1268](bugs/BUG-1268-youtube-quality-entry-self-locked.md) | ✅ | ✅ | YouTube 画质入口自锁：设置面板画质行永不显示 |
| [BUG-1267](bugs/BUG-1267-gal-attach-missing-luna-pchooks.md) | ✅ | ✅ | 捕获窗口(attach)模式硬编码不装 LunaHook PC hooks，Unity 游戏中途对接抓不到文本 |
| [BUG-1266](bugs/BUG-1266-gamepad-b-hijacked-by-back.md) | ✅ | ✅ | 手柄 B 被 Android 系统返回兜底抢占，改键无效；视频页首帧就绪前手柄键全失灵 |
| [BUG-1265](bugs/BUG-1265-anki-gaiji-cache-miss-aborts-mine.md) | ✅ | ✅ | AnkiConnect 制卡：词典外字缓存缺失导致整张卡建不出来 |
| [BUG-1264](bugs/BUG-1264-popup-perdict-collapse-outranked.md) | ✅ | ✅ | 每本词典的折叠开关对前 N 本无效（被自动展开覆盖） |
| [BUG-1263](bugs/BUG-1263-anki-dedup-progress-cancel.md) | ✅ | ✅ | Anki媒体去重真删与扫描为分钟级长任务却无进度不可取消且期间Anki无响应 |
| [BUG-1262](bugs/BUG-1262-anki-dedup-vanished-file-aborts.md) | ✅ | ✅ | 媒体文件在扫描快照后消失导致整轮去重PathNotFoundException中止 |
| [BUG-1261](bugs/BUG-1261-oald-mdd-parts-sound-play.md) | ✅ | ✅ | MDX 分卷 MDD 未挂载 + 词典内 sound:// 发音点击无反应（OALD） |
| [BUG-1260](bugs/BUG-1260-sync-progress-blank-and-silent-noop.md) | ✅ | ✅ | 同步进度条只有线没有字 + 零通道空转静默收尾 |
| [BUG-1252](bugs/BUG-1252-scrape-cover-preview-size.md) | ✅ | ✅ | 刮削候选封面预览过小 |
| [BUG-1251](bugs/BUG-1251-manual-search-confidence.md) | ✅ | ✅ | 手动搜索封面仍按原路径标题评分 |
| [BUG-1250](bugs/BUG-1250-stream-import-hides-progress.md) | ✅ | ✅ | 边下边播提前入库把下载任务直接标成已完成并丢失进度 |
| [BUG-1249](bugs/BUG-1249-download-empty-result-reason.md) | ✅ | ✅ | 下载发现把空响应或损坏 RSS 伪装成无结果且不说明筛选原因 |
| [BUG-1248](bugs/BUG-1248-bangumi-cover-original-timeout.md) | ✅ | ✅ | Bangumi封面退化图落盘且原图下载30秒超时 |
| [BUG-1247](bugs/BUG-1247-gal-unity-text-source-isolation.md) | ✅ | ✅ | Unity TextMesh 停顿拆句且绕过文本线程选择 |
| [BUG-1246](bugs/BUG-1246-galgame-helper-version-drift.md) | ✅ | ✅ | 随包 helper 已更新但完整旧安装被直接放行，native 修复永远不生效 |
| [BUG-1245](bugs/BUG-1245-vn-reveal-chrome-also-advances.md) | ✅ | ✅ | VN唤出悬浮底栏时误同时推进 |
| [BUG-1244](bugs/BUG-1244-vn-media-screen-skipped.md) | ✅ | ✅ | VN独立图片屏被逐句跳转永久略过 |
| [BUG-1243](bugs/BUG-1243-audiobook-clip-multicue-export.md) | ✅ | ✅ | 有声书片段导出多句退化并附带多余音频文件 |
| [BUG-1242](bugs/BUG-1242-dictionary-popup-scroll-gesture-stall.md) | ✅ | ✅ | 查词弹窗横滑手势阻塞正文滚动 |
| [BUG-1241](bugs/BUG-1241-reader-terminal-not-completed.md) | ✅ | ✅ | 阅读器末页停在99%不自动标记读完 |
| [BUG-1240](bugs/BUG-1240-audiobook-stop-overwrites-position.md) | ✅ | ✅ | 有声书退出停止后位置被零覆盖 |
| [BUG-1239](bugs/BUG-1239-video-ime-fullwidth-space.md) | ✅ | ✅ | 全角空格在视频页仍无法播放暂停 |
| [BUG-1238](bugs/BUG-1238-clipboard-lookup-audio.md) | ✅ | ✅ | 剪贴板变更查词不应自动播放音频 |
| [BUG-1237](bugs/BUG-1237-popup-touch-copy-actionmode-finished.md) | ✅ | ✅ | 查词弹窗触屏复制经已结束 ActionMode 失效 |
| [BUG-1236](bugs/BUG-1236-reader-selection-menu-modal-blocks-handles.md) | ✅ | ✅ | 移动端阅读器选区菜单阻断手柄拖动 |
| [BUG-1235](bugs/BUG-1235-jimaku-batch-availability.md) | ✅ | ✅ | 合集字幕匹配无法区分来源与逐集可用性 |
| [BUG-1234](bugs/BUG-1234-cover-match-source-state.md) | ✅ | ✅ | 封面匹配切换来源会自动重搜并保留旧来源结果 |
| [BUG-1233](bugs/BUG-1233-book-import-repeated-archive-probe.md) | ✅ | ✅ | 书籍导入重复整包判定 EPUB 载体 |
| [BUG-1232](bugs/BUG-1232-mihon-sidecar-exit-leak.md) | ✅ | ✅ | 桌面关闭后 Mihon Java sidecar 残留 |
| [BUG-1231](bugs/BUG-1231-cross-chapter-search-locate-race.md) | ✅ | ✅ | 跨章节书内搜索只跳到章首且不高亮 |
| [BUG-1230](bugs/BUG-1230-manga-popup-ocr-direction.md) | ✅ | ✅ | 漫画查词弹窗未按 OCR 文字方向避让 |
| [BUG-1229](bugs/BUG-1229-dictionary-css-draft.md) | ✅ | ✅ | 自定义 CSS 遮罩退出丢失草稿且关闭即保存 |
| [BUG-1228](bugs/BUG-1228-video-mining-queue.md) | ✅ | ✅ | 连续视频制卡未串行且换集可能污染在途任务 |
| [BUG-1227](bugs/BUG-1227-anki-media-upload-orphan.md) | ✅ | ✅ | 大 GIF 上传超时被吞后仍创建无图卡并留下孤儿媒体 |
| [BUG-1226](bugs/BUG-1226-anki-mining-ui-thread-stall.md) | ✅ | ✅ | 制卡前查重导致 Anki 未响应 |
| [BUG-1225](bugs/BUG-1225-shm-reader-write-access-must-stay.md) | ✅ | ✅ | 读端共享内存写权限不可收紧：SelectTextThread 的原子写落在只读页上会崩 |
| [BUG-1224](bugs/BUG-1224-video-desktop-seekbar-click-stolen-by-subtitle.md) | ✅ | ✅ | 桌面视频点进度条被字幕吸走成查词 |
| [BUG-1221](bugs/BUG-1221-manga-path-case-folded.md) | ✅ | ✅ | 漫画页图解析把路径折成小写，制卡封面名被小写化且大小写敏感平台缺页 |
| [BUG-1220](bugs/BUG-1220-bangumi-sync-invisible.md) | ✅ | ✅ | Bangumi 同步链路全静默：看完了没反应且无处查看 |
| [BUG-1219](bugs/BUG-1219-scrape-failure-detail.md) | ✅ | ✅ | 封面刮削失败只给一句笼统提示，完整报错被吞到错误日志 |
| [BUG-1218](bugs/BUG-1218-epub-path-case-folded-android.md) | ✅ | ✅ | EPUB 解析把路径折成小写，大小写敏感平台上整本章节静默失踪 |
| [BUG-1217](bugs/BUG-1217-magpie-bundle-slim-offline.md) | ✅ | ✅ | 随主包发行精简版 Magpie，超分首次使用不再下载 |
| [BUG-1216](bugs/BUG-1216-gal-shm-open-unclassified.md) | ✅ | ✅ | 共享内存打不开被压成一句「请重启 Hibiki」，真实原因（拒绝访问/版本不符/映射不存在）在 native 返回值处丢弃 |
| [BUG-1215](bugs/BUG-1215-jimaku-entry-wrong-season-auto-select.md) | ✅ | ✅ | Jimaku 条目自动选中不校验季号，S1 条目被配给 S2 包 |
| [BUG-1214](bugs/BUG-1214-waveform-align-wheel-hscroll.md) | ✅ | ✅ | 波形对轴放大视图鼠标滚轮不能左右平移时间轴 |
| [BUG-1213](bugs/BUG-1213-android-legacy-storage-permission-query.md) | ✅ | ✅ | Android 7~10 上查询侧恒判未授权，用户根本加不了本地扫描根 |
| [BUG-1212](bugs/BUG-1212-manga-stats-guard-stale.md) | ✅ | ✅ | 漫画统计守卫仍钉旧口径 charsRead: 0，PR#504 后 develop 变红 |
| [BUG-1211](bugs/BUG-1211-collection-cover-writes-members.md) | ✅ | ✅ | 合集「在线匹配封面」把封面写进全部成员而不是改合集自己的封面 |
| [BUG-1210](bugs/BUG-1210-clipboard-panel-no-auto-read.md) | ✅ | ✅ | 剪贴板面板查词不自动朗读而浮窗会开关却是全局的 |
| [BUG-1209](bugs/BUG-1209-folder-picker-requests-camera-permission.md) | ✅ | ✅ | 安卓选文件夹时顺带弹相机权限申请 |
| [BUG-1208](bugs/BUG-1208-ps51-getrelativepath-build-dist.md) | ✅ | ✅ | helper 打包脚本用 .NET Core-only 的 GetRelativePath，CI 的 PowerShell 5.1 直接崩 |
| [BUG-1207](bugs/BUG-1207-android-embedded-torrent-dead-setting.md) | ✅ | ✅ | 安卓下载设置能选「内置引擎」并改下载目录，实际静默回退外接 qBittorrent |
| [BUG-1206](bugs/BUG-1206-jimaku-season-pack-wrong-season-match.md) | ✅ | ✅ | 整季包字幕按标题猜集号导致错季配对且条数无上界 |
| [BUG-1205](bugs/BUG-1205-video-mining-cover-audio-serial.md) | ✅ | ✅ | 视频制卡封面与句子音频串行且失败来源靠调用顺序区分 |
| [BUG-1204](bugs/BUG-1204-lookup-audio-play-failure-reason-swallowed.md) | ✅ | ✅ | 浮窗单词发音首播失败且失败原因被吞无法定位 |
| [BUG-1203](bugs/BUG-1203-epub-opf-mediatype-html-classification.md) | ✅ | ✅ | EPUB 内容文档按扩展名分类导致怪扩展名章节整本渲染空白 |
| [BUG-1202](bugs/BUG-1202-remote-library-cache-source-crosstalk.md) | ✅ | ✅ | 互联与云盘共用远端清单缓存槽，换来源后看到上一个来源的条目 |
| [BUG-1201](bugs/BUG-1201-sasasa-unity-resource-pcm-not-published.md) | ✅ | ✅ | Sasasa Unity 资源音频已解码但未写入音频环 |
| [BUG-1200](bugs/BUG-1200-sasasa-unity-textmesh-glyphs.md) | ✅ | ✅ | Sasasa Unity TextMesh 对白被拆成单字 |
| [BUG-1199](bugs/BUG-1199-epub-htm-mime-blank.md) | ✅ | ✅ | EPUB 章节用 .htm 扩展名时整本渲染空白（MIME 表缺 htm/xht） |
| [BUG-1196](bugs/BUG-1196-galgame-helper-drop-network-download.md) | ✅ | ✅ | 删除 helper 网络下载与后台自更新，只保留随主包归档 |
| [BUG-1195](bugs/BUG-1195-vn-blank-tap-blocks-chrome.md) | ✅ | ✅ | 视觉小说模式点空白只翻页，控制栏（菜单）永远唤不出 |
| [BUG-1194](bugs/BUG-1194-collection-reorder-nonvideo-order.md) | ✅ | ✅ | 视频合集详情页拖拽排序打乱非 video 成员的跨种类顺序 |
| [BUG-1193](bugs/BUG-1193-galgame-luna-nonwinner-threads-dropped.md) | ✅ | ✅ | primed 后非赢家 hook 线程被 native 丢弃，无法像 LunaTranslator 那样切换 |
| [BUG-1192](bugs/BUG-1192-galgame-steam-drm-load-error.md) | 🚧 | 🚧 | Steam 游戏直接启动撞 DRM 报 Application load error 3 |
| [BUG-1191](bugs/BUG-1191-galgame-upscaling-per-game.md) | ✅ | ✅ | 窗口超分改为每游戏一档，入口挪进游戏卡右键菜单 |
| [BUG-1190](bugs/BUG-1190-jimaku-title-dropdown-no-research.md) | ✅ | ✅ | 换番剧名后字幕来源不刷新 |
| [BUG-1189](bugs/BUG-1189-season-pack-jimaku-subs-empty.md) | ✅ | ✅ | 整季包种子拿不到任何 Jimaku 字幕 |
| [BUG-1188](bugs/BUG-1188-dataroot-pick-layout-split.md) | ✅ | ✅ | 选目录迁移产出第三种布局，到不了新装形态（DB 被拖进文档目录） |
| [BUG-1187](bugs/BUG-1187-gal-unvoiced-line-gets-bgm.md) | ✅ | ✅ | galgame 无配音句被整机混音兜底成 BGM |
| [BUG-1186](bugs/BUG-1186-appbar-actions-collapse-uses-window-width.md) | ✅ | ✅ | AppBar 动作折叠判据读整窗宽，分栏/受限宽容器里永不折叠 |
| [BUG-1185](bugs/BUG-1185-remote-mining-duplicate-auth-swallowed.md) | ✅ | ✅ | 远端制卡查重吞掉认证失败，静默答「不重复」 |
| [BUG-1184](bugs/BUG-1184-narrow-screen-segmented-clipped.md) | ✅ | ✅ | 窄屏/小窗口下多处内容显示不全（说明文字、分段控件、书名、对话框标题） |
| [BUG-1183](bugs/BUG-1183-restore-auth-invalidates-session.md) | ✅ | ✅ | restoreAuth 无条件作废已解析地址，每次切页面重跑全候选探测 |
| [BUG-1182](bugs/BUG-1182-show-remote-entries-gate-too-late.md) | ✅ | ✅ | 关闭「显示远端条目」仍全额拉取远端列表后丢弃 |
| [BUG-1181](bugs/BUG-1181-manga-shelf-fetches-remote-books.md) | ✅ | ✅ | 漫画书架实例误拉远端书，切到书架触发双倍网络 |
| [BUG-1180](bugs/BUG-1180-interconnect-remote-list-no-cache.md) | ✅ | ✅ | 互联远端库列表零缓存，每次切页面全额重拉 |
| [BUG-1179](bugs/BUG-1179-updater-diagnostics-before-validation.md) | ✅ | ✅ | Windows 更新器在校验安装包前就全机枚举进程，坏包也要等十几秒 |
| [BUG-1178](bugs/BUG-1178-manifest-race-test-cascade.md) | ✅ | ✅ | update-manifest 竞态测试超时会级联带红兄弟用例 |
| [BUG-1177](bugs/BUG-1177-ankimobile-end-task-timing.md) | ✅ | ✅ | AnkiMobile 制卡测试用 10ms 定时假设等真实 I/O，36% 概率红 |
| [BUG-1176](bugs/BUG-1176-cover-scrape-silent-catch.md) | ✅ | ✅ | 封面刮削/匹配失败被静默吞掉，用户只看到「无结果」 |
| [BUG-1175](bugs/BUG-1175-gal-embedkrkrz-ruby-repeat-text.md) | ✅ | ✅ | EmbedKrkrZ ruby 双写产生重复台词，折叠只认精确二倍全部漏过 |
| [BUG-1174](bugs/BUG-1174-docroot-migrator-path-gaps.md) | ✅ | ✅ | 数据根迁移漏改 6 处路径 + 非幂等 + 无事务 |
| [BUG-1173](bugs/BUG-1173-manga-ocr-cache-model-identity.md) | ✅ | ✅ | 漫画本地 OCR 缓存不含模型身份 |
| [BUG-1172](bugs/BUG-1172-manga-lens-rotated-hit-aspect.md) | ✅ | ✅ | 漫画 Lens 旋转命中区在非方形页上算错 |
| [BUG-1171](bugs/BUG-1171-manga-reader-progress-after-dispose.md) | ✅ | ✅ | 漫画阅读器销毁后仍写页码通知器并挂 10 秒 |
| [BUG-1170](bugs/BUG-1170-manga-window-ready-stale-generation.md) | ✅ | ✅ | 漫画窗口 ready 锁被迟到旧回调解除 |
| [BUG-1169](bugs/BUG-1169-gal-launch-failed-reason-release-assert.md) | ✅ | ✅ | release 剥离 assert 后 failed(none) 被判成启动成功 |
| [BUG-1168](bugs/BUG-1168-post-frame-focus-reclaim-never-fires-on-idle-tree.md) | ✅ | ✅ | 静止树上 addPostFrameCallback 焦点回收永不触发（进出全屏/关字幕遮罩后快捷键失灵） |
| [BUG-1167](bugs/BUG-1167-video-subtitle-align-dialog-focus-not-returned.md) | ✅ | ✅ | 视频字幕波形对轴弹窗关闭后不归还键盘焦点 |
| [BUG-1166](bugs/BUG-1166-gal-lookup-wheel-passthrough-to-game.md) | ✅ | ✅ | galgame 查词卡滚轮穿透到游戏 |
| [BUG-1165](bugs/BUG-1165-gal-track-panel-silent-predicate.md) | ✅ | ✅ | 音轨面板静音判据用错字段，空白轨从不置灰 |
| [BUG-1164](bugs/BUG-1164-manga-module-orphan-i18n-and-shelf-naming.md) | ✅ | ✅ | 漫画模块化重构遗留孤儿 i18n key 与 shelf 页面名违规 |
| [BUG-1163](bugs/BUG-1163-manga-ocr-silent-provider-fallback.md) | ✅ | ✅ | 漫画 OCR GPU 加速降级到 CPU 完全静默 |
| [BUG-1162](bugs/BUG-1162-torrent-pipeline-disk-flush-race.md) | ✅ | ✅ | hibiki_torrent 端到端测试在字节落盘前就比对，CI Windows 约 24% 概率红 |
| [BUG-1161](bugs/BUG-1161-subtitle-ruby-strip.md) | ✅ | ✅ | 字幕 <rt> 注音被拼进正文，污染查词/制卡 sentence/字数统计 |
| [BUG-1160](bugs/BUG-1160-gal-card-cover-gif-only.md) | ✅ | ✅ | galgame 制卡封面只能 GIF，不能选静态截图 |
| [BUG-1159](bugs/BUG-1159-gal-textthread-ctx-strict-match.md) | ✅ | ✅ | 文本线程记忆按 ctx 严格匹配掐断文本流，连带语音资源配对失败降级 |
| [BUG-1157](bugs/BUG-1157-test-runner-zero-test-false-green.md) | ✅ | ✅ | 全量测试入口把「零测试执行」当成通过（native asset 构建失败被伪装成绿） |
| [BUG-1156](bugs/BUG-1156-manga-spread-cropped-janky.md) | ✅ | ✅ | 漫画双页图片裁切且翻页卡顿 |
| [BUG-1155](bugs/BUG-1155-manga-popup-pagination-focus.md) | ✅ | ✅ | 漫画查词弹窗吞掉滚轮和左右翻页 |
| [BUG-1154](bugs/BUG-1154-manga-page-jump-controller-lifecycle.md) | ✅ | ✅ | 漫画页码跳转关闭弹窗后红屏 |
| [BUG-1153](bugs/BUG-1153-manga-window-generation-stale-page.md) | ✅ | ✅ | 漫画页码已翻但 WebView 仍显示旧页面 |
| [BUG-1152](bugs/BUG-1152-manga-lens-top-left-rotated-hit-regions.md) | ✅ | ✅ | 漫画 Lens OCR 坐标上下镜像且旋转文字点词错位 |
| [BUG-1151](bugs/BUG-1151-manga-incremental-ocr-cache-recovery.md) | ✅ | ✅ | 漫画增量 OCR 缓存重开后未恢复 |
| [BUG-1150](bugs/BUG-1150-manga-ocr-onnx-input-contract.md) | ✅ | ✅ | 漫画 OCR 按 ONNX 元数据适配单输入模型名称 |
| [BUG-1149](bugs/BUG-1149-windows-manga-ocr-falls-back-from-unsupported-directml-provider.md) | ✅ | ✅ | Windows 漫画本地 OCR 不支持 DirectML 时未回退 CPU |
| [BUG-1148](bugs/BUG-1148-manga-ocr-character-hit-zoom.md) | ✅ | ✅ | 漫画 OCR 横竖排字符在缩放后查词偏移 |
| [BUG-1147](bugs/BUG-1147-manga-ocr-coordinate-cache.md) | ✅ | ✅ | 漫画 OCR 查词坐标偏移且重启重复识别 |
| [BUG-1146](bugs/BUG-1146-manga-ocr-blocks-reader.md) | ✅ | ✅ | 漫画 OCR 模态阻塞阅读且完成页不能立即查词 |
| [BUG-1145](bugs/BUG-1145-clipboard-history-never-captured.md) | ✅ | ✅ | 桌面剪贴板复制历史永远为空（采集回调从未触发） |
| [BUG-1144](bugs/BUG-1144-manga-dense-ocr-black-screen.md) | ✅ | ✅ | 漫画全卷 OCR 后密集命中层导致阅读器黑屏 |
| [BUG-1143](bugs/BUG-1143-manga-high-frequency-turn-queue.md) | ✅ | ✅ | 漫画高频翻页跨窗口时丢失输入 |
| [BUG-1142](bugs/BUG-1142-gal-launch-failure-unclassified.md) | ✅ | ✅ | gal 启动失败只报无信息兜底文案，失败原因在 launchGame 的 bool 返回值处被丢弃 |
| [BUG-1141](bugs/BUG-1141-download-discovery-timeout-too-short.md) | ✅ | ✅ | 代理下「发现」搜索 20s 超时太短，请求本可成功却被掐断 |
| [BUG-1140](bugs/BUG-1140-cross-chapter-turn-latency.md) | ✅ | ✅ | 跨章翻页耗时实测与提速（遮罩口径） |
| [BUG-1139](bugs/BUG-1139-overlay-ctrl-wheel-zoom.md) | ✅ | ✅ | app 外查词浮窗 Ctrl+滚轮触发 WebView2 原生页面缩放，窗口/region 几何按 zoom=1 计算导致卡片被切、露出底下应用 |
| [BUG-1138](bugs/BUG-1138-gal-clipboard-overlay-ruby-markup.md) | ✅ | ✅ | gal 台词浮窗/剪切板文字窗把注音标记当正文显示，污染查词与字数 |
| [BUG-1137](bugs/BUG-1137-gal-mining-video-tag.md) | ✅ | ✅ | gal 制卡分类标签误标 video：来源枚举缺 game 且默认值静默兜底 |
| [BUG-1136](bugs/BUG-1136-ios-reader-scroll-lookup.md) | ✅ | ✅ | iPhone 阅读滑动被误判为点词查词 |
| [BUG-1135](bugs/BUG-1135-gal-clipnear-bypasses-track-exclusion.md) | ✅ | ✅ | gal 制卡兜底 grabClipNear 绕过选轨/排除集——排除的 BGM 轨会从兜底混回卡片 |
| [BUG-1134](bugs/BUG-1134-gal-line-track-preview-timestamp.md) | ✅ | ✅ | 逐句选轨试听与确认使用了不同台词时间戳 |
| [BUG-1133](bugs/BUG-1133-gal-capture-parallel-text-duplicate.md) | ✅ | ✅ | 全部文本线程把同一台词显示两遍 |
| [BUG-1132](bugs/BUG-1132-gal-capture-stale-text-thread.md) | ✅ | ✅ | 捕获工作台混入上次进程的 TextRender 文本线程 |
| [BUG-1131](bugs/BUG-1131-book-tracking-status-semantics.md) | ✅ | ✅ | Bangumi 小说/漫画阅读进度未按语义切换在读与读过 |
| [BUG-1130](bugs/BUG-1130-bangumi-watched-progress-stays-wish.md) | ✅ | ✅ | Bangumi 已有想看收藏在记录进度后未切换为在看 |
| [BUG-1129](bugs/BUG-1129-gal-textthread-list-luna-parity.md) | ✅ | ✅ | 文本线程列表对齐 Luna 选择文本：预览折叠/排序/重名消歧 + TextRender 0 行 |
| [BUG-1128](bugs/BUG-1128-gal-workbench-bgm-when-no-voice.md) | ✅ | ✅ | 无语音台词误配 BGM：捕获工作台补排除音轨入口 |
| [BUG-1127](bugs/BUG-1127-external-lookup-autoread-slow-swallowed.md) | ✅ | ✅ | app 外查词自动发音走 libmpv 慢路径且失败被静默吞掉 |
| [BUG-1126](bugs/BUG-1126-video-episode-panel-missing-covers.md) | ✅ | ✅ | 视频剧集侧栏只传标题导致本地与互联封面全部丢失 |
| [BUG-1125](bugs/BUG-1125-home-video-sanitize-missing-backslash.md) | ✅ | ✅ | home-video-sanitize-missing-backslash |
| [BUG-1124](bugs/BUG-1124-local-audio-cache-weak-hash.md) | ✅ | ✅ | local-audio-cache-weak-hash |
| [BUG-1123](bugs/BUG-1123-video-error-copy-says-bookshelf.md) | ✅ | ✅ | video-error-copy-says-bookshelf |
| [BUG-1122](bugs/BUG-1122-sync-webp-octet-stream.md) | ✅ | ✅ | sync-webp-octet-stream |
| [BUG-1121](bugs/BUG-1121-bmp-manga-ocr-skipped.md) | ✅ | ✅ | bmp-manga-ocr-skipped |
| [BUG-1120](bugs/BUG-1120-favorite-sentence-kind-downcast.md) | ✅ | ✅ | favorite-sentence-kind-downcast |
| [BUG-1119](bugs/BUG-1119-remote-continue-kind-downcast.md) | ✅ | ✅ | remote-continue-kind-downcast |
| [BUG-1118](bugs/BUG-1118-scrape-cover-cache-not-evicted.md) | ✅ | ✅ | scrape-cover-cache-not-evicted |
| [BUG-1117](bugs/BUG-1117-video-import-swallowed-errors.md) | ✅ | ✅ | 视频导入四方法 try/finally 无 catch：异常静默逃逸，用户只见 spinner 停住 |
| [BUG-1116](bugs/BUG-1116-reader-settings-prefcodec-one-way.md) | ✅ | ✅ | reader-settings-prefcodec-one-way |
| [BUG-1115](bugs/BUG-1115-default-documents-root-flat.md) | ✅ | ✅ | 默认数据根时 16 个 Hibiki 目录直接摊在用户文档根下 |
| [BUG-1114](bugs/BUG-1114-local-rig-rate-limit-flake.md) | 🚧 | 🚧 | 内置引擎本地 rig 测试：限速对 loopback peer 不生效导致 peer 观察窗口消失（flaky） |
| [BUG-1113](bugs/BUG-1113-galgame-no-tags.md) | ✅ | ✅ | 游戏没有标签：schema 缺 GalgameTagMappings 表 |
| [BUG-1112](bugs/BUG-1112-activity-timeline-game-no-cover.md) | ✅ | ✅ | 活动时间轴游戏条目只有图标没有封面 |
| [BUG-1111](bugs/BUG-1111-dashboard-continue-recent-missing-games.md) | ✅ | ✅ | 首页继续与最近添加装不下游戏：_ContinueEntry 用 isVideo 二元标志 |
| [BUG-1110](bugs/BUG-1110-narrow-screen-hides-degrade-reason.md) | ✅ | ✅ | 捕获工作台窄屏时藏掉降级原因，只留一个「已降级」徽章 |
| [BUG-1109](bugs/BUG-1109-gal-mining-audio-truncated-tail.md) | ✅ | ✅ | galgame 制卡音频尾部被截断：引擎 PCM 首取即冻结 + 资源 dump 写完前就转码 |
| [BUG-1108](bugs/BUG-1108-shelf-continue-hero-raw-title.md) | ✅ | ✅ | 改名后书架继续阅读条仍显示旧名 |
| [BUG-1107](bugs/BUG-1107-reading-stats-phantom-chars-lost-duration.md) | ✅ | ✅ | 阅读统计速度爆表：幻象字数+纯时长行被拒 |
| [BUG-1106](bugs/BUG-1106-desktop-settings-smoke-focus-gate-broken.md) | ✅ | ✅ | `desktop_settings_smoke_test.dart`（Windows 离屏 itest 默认门）在全新 profile 上必红 |
| [BUG-1105](bugs/BUG-1105-inapp-popup-webview2-status-bar-url.md) | ✅ | ✅ | app 内查词弹窗仍会冒 WebView2 链接地址预览（BUG-1097 只修了一半） |
| [BUG-1104](bugs/BUG-1104-lookup-overlay-webview2-dpi-inconsistent.md) | ✅ | ✅ | 查词浮窗两条 WebView2 创建路径的 DPI 处理不一致（且无 WM_DPICHANGED） |
| [BUG-1103](bugs/BUG-1103-helper-supply-chain.md) | ✅ | ✅ | galgame helper 安装器：sha256 侧车拉不到就不校验照装 + 侧车与产物同源第三方镜像（注入器/hook DLL 供应链后门） |
| [BUG-1102](bugs/BUG-1102-gal-audio-track-panel-dead-controls.md) | ✅ | ✅ | 兼容性诊断页「活跃音轨」面板全无效：选轨/排除点了没反应，空轨照样占位 |
| [BUG-1101](bugs/BUG-1101-gal-loopback-line-audio-off-by-one.md) | ✅ | ✅ | 降级到系统 Loopback 时逐行语音永远配到上一句 |
| [BUG-1100](bugs/BUG-1100-gal-degrade-unrecoverable-engine-pcm.md) | ✅ | ✅ | galgame 刚启动就误报「降级运行 · engine_pcm_unavailable」，且永远回不到引擎 PCM |
| [BUG-1099](bugs/BUG-1099-passive-clipboard-stream-clobbers-lookup.md) | ✅ | ✅ | 查完词后剪贴板一更新，浮窗释义就被清空「缩回去」 |
| [BUG-1098](bugs/BUG-1098-popup-headword-furigana-clipped.md) | ✅ | ✅ | 查词弹窗词头的假名（furigana）被垂直压扁 / 裁掉 |
| [BUG-1097](bugs/BUG-1097-lookup-overlay-webview2-status-bar-url.md) | ✅ | ✅ | 查词浮窗左下角冒出 `https://hibiki.popup/popup.html?query=…&wildcards=off` |
| [BUG-1096](bugs/BUG-1096-window-capture-two-mouse-cursors.md) | ✅ | ✅ | 画面捕获出现两个鼠标指针 |
| [BUG-1095](bugs/BUG-1095-gal-overlay-font-size-coupled-to-window-height.md) | ✅ | ✅ | galgame 台词浮窗拖动窗口时字号跟着变，「放不下」怎么拖都放不下 |
| [BUG-1094](bugs/BUG-1094-gal-manual-recapture-fixed-8s.md) | ✅ | ✅ | 手动录音 ⏺ 固定 8 秒自动关闭，且回取长度被同一个错误常量夹住 |
| [BUG-1093](bugs/BUG-1093-first-lookup-audio-missing.md) | ✅ | ✅ | 第一次查词音频容易没有：WebView autoplay 拦截+兜底失效 |
| [BUG-1092](bugs/BUG-1092-gal-locale-resume-skipped.md) | ✅ | ✅ | galgame 启动后留下永久挂起的僵尸进程：窗口永不出现，injector 却报 OK hooked |
| [BUG-1091](bugs/BUG-1091-gal-injector-diagnostics-mojibake.md) | ✅ | ✅ | injector 诊断按系统代码页解码：会话事件乱码且中文失败分类永久失配 |
| [BUG-1090](bugs/BUG-1090-audio-source-url-not-editable.md) | ✅ | ✅ | 管理音频来源弹窗里已有远端 URL 无法编辑，只能删了重加 |
| [BUG-1089](bugs/BUG-1089-gal-launch-silent-no-feedback.md) | ✅ | ✅ | 点启动游戏无任何提示：注入降级/窗口未出现都静默走成功路径 |
| [BUG-1088](bugs/BUG-1088-sync-host-hides-cloud-upload-and-interconnect-backend.md) | ✅ | ✅ | host 模式误藏云备份上传开关，互联从同步方式消失且无入口 |
| [BUG-1087](bugs/BUG-1087-jimaku-episode-label-truncated.md) | ✅ | ✅ | 番剧下载确认页集号输入框在界面缩放下 label 截断成「集…」 |
| [BUG-1086](bugs/BUG-1086-nyaa-search-error-swallowed.md) | ✅ | ✅ | Nyaa 搜索网络错误被吞成统一文案，真实报错不可见（生肉分类超时无从定位） |
| [BUG-1085](bugs/BUG-1085-gal-charcount-inflated.md) | ✅ | ✅ | galgame 字数统计虚高：标点全算/重复行重计/递增重发重计/外部通道双计 |
| [BUG-1084](bugs/BUG-1084-torrent-settings-field-full-width.md) | ✅ | ✅ | 下载设置输入框在宽屏详情面板被拉满整宽 |
| [BUG-1083](bugs/BUG-1083-manga-author-edit-missing.md) | ✅ | ✅ | 漫画编辑对话框缺作者字段(未覆盖supportsAuthorEdit) |
| [BUG-1082](bugs/BUG-1082-scrape-poster-lowres.md) | ✅ | ✅ | TMDB刮削海报w500缩略图发糊非满分辨率 |
| [BUG-1081](bugs/BUG-1081-poster-use-no-feedback.md) | ✅ | ✅ | 海报匹配弹窗点使用没反应无进度反馈 |
| [BUG-1080](bugs/BUG-1080-poster-match-cm-rank.md) | ✅ | ✅ | 视频海报离线匹配把联动CM排到正片前 |
| [BUG-1079](bugs/BUG-1079-extension-update-silent-stale.md) | ✅ | ✅ | 扩展自更新失败永久静默无重试且无任何更新提示 |
| [BUG-1078](bugs/BUG-1078-extension-passive-wheel-scroll-drag.md) | ✅ | ✅ | 扩展在所有网页常驻非passive wheel监听拖慢浏览器滚动 |
| [BUG-1077](bugs/BUG-1077-nested-lookup-mouse-hook-starvation.md) | ✅ | ✅ | 嵌套查词瞬间全局鼠标卡顿：钩子线程无优先级+嵌套路径卸装钩子churn |
| [BUG-1076](bugs/BUG-1076-galgame-helper-update-tied-to-launch.md) | ✅ | ✅ | galgame helper 自动更新绑死游戏启动时刻且 6s 硬超时弱网永远静默放弃 |
| [BUG-1075](bugs/BUG-1075-daily-goal-no-unit-no-hint.md) | ✅ | ✅ | 每日目标弹窗无单位无口径说明 |
| [BUG-1074](bugs/BUG-1074-cover-update-button-windows-noop.md) | ✅ | ✅ | 书籍编辑封面更新按钮Windows无反应 |
| [BUG-1073](bugs/BUG-1073-dashboard-layout-imbalance.md) | ✅ | ✅ | 首页dashboard排版失衡热力图大片空白 |
| [BUG-1072](bugs/BUG-1072-profile-snapshot-credential-leak.md) | ✅ | ✅ | 备份/Profile 分享泄漏凭据：判定散落三处且兜底锁死 sync_ 前缀，profile_settings 通道无判定 |
| [BUG-1071](bugs/BUG-1071-dismiss-dictionary-mouse-and-keyboard-fails.md) | ✅ | ✅ | 关闭词典鼠标键失效+键盘经常失效(弹窗无Flutter焦点) |
| [BUG-1070](bugs/BUG-1070-galgame-overlay-lyric-spills-into-control-band.md) | ✅ | ✅ | galgame浮窗台词溢出到顶部控制条按钮带遮住UI |
| [BUG-1069](bugs/BUG-1069-video-top-subtitle-covers-chrome.md) | ✅ | ✅ | 视频顶部字幕盖住标题栏和菜单UI |
| [BUG-1068](bugs/BUG-1068-subtitle-blur-reveal-latched-after-gap.md) | ✅ | ✅ | 字幕听力沉浸模糊在字幕间隙后锁死显形不再变模糊 |
| [BUG-1067](bugs/BUG-1067-favorite-video-jump-loses-track-memory.md) | ✅ | ✅ | 收藏句子跳视频丢失系列音轨/字幕调轴记忆 |
| [BUG-1066](bugs/BUG-1066-gal-hook-launch-degrade.md) | ✅ | ✅ | 已支持游戏总是启动失败或音频降级到整机混音 |
| [BUG-1065](bugs/BUG-1065-inapp-wheel-dpr-parity.md) | ✅ | ✅ | app 内查词弹窗滚轮比 app 外慢 1/dpr（native sendScroll 未还原 DPR） |
| [BUG-1064](bugs/BUG-1064-external-mined-card-action-dead.md) | ✅ | ✅ | app 外查词浮窗点已制卡 ✓ 无反应（重复卡操作面板被 native 降级成 null） |
| [BUG-1063](bugs/BUG-1063-gal-hook-line-display-latency.md) | ✅ | ✅ | galgame hook 台词显示慢：文本推进被逐行语音抓取阻塞 |
| [BUG-1062](bugs/BUG-1062-anki-glossary-image-size-vs-yomitan.md) | ✅ | ✅ | 制卡词典图片比 Yomitan 卡片小很多（导出把 em 折算成物理 px） |
| [BUG-1061](bugs/BUG-1061-anki-glossary-label-extra-index.md) | ✅ | ✅ | 制卡 {glossary} 词典名前多出自造序号「1」 |
| [BUG-1060](bugs/BUG-1060-gal-loopback-engine-pcm-cache.md) | ✅ | ✅ | Loopback 制卡误用引擎 PCM 碎片导致音频异常 |
| [BUG-1059](bugs/BUG-1059-galgame-x86-helper.md) | ✅ | ✅ | 残缺的 x86 galgame helper 被当成已安装，自动转区失效 |
| [BUG-1058](bugs/BUG-1058-ffmpeg-min-vendored-missing-movtext.md) | ✅ | ✅ | 入库精简 ffmpeg 缺 movtext 编码器，桌面片段导出永远封不进字幕 |
| [BUG-1057](bugs/BUG-1057-danmaku-comment-fetch-timeout-and-swallowed-status.md) | ✅ | ✅ | 手动匹配弹幕「弹幕加载失败」：拉弹幕与搜索共用 8s 超时，且非 2xx 被吞成空列表 |
| [BUG-1056](bugs/BUG-1056-jimaku-source-subscription.md) | ✅ | ✅ | 字幕来源不可选且连载订阅无法绑定合集字幕 |
| [BUG-1055](bugs/BUG-1055-anilist-segmented-title.md) | ✅ | ✅ | AniList 罗马字分词差异导致番剧误报无结果 |
| [BUG-1054](bugs/BUG-1054-download-discovery-proxy.md) | ✅ | ✅ | 下载发现未读取环境与系统代理导致搜索超时 |
| [BUG-1053](bugs/BUG-1053-embedded-torrent-dht-always-on.md) | ✅ | ✅ | 空闲也常驻 libtorrent/DHT（6881），整机网络周期性高延迟 |
| [BUG-1052](bugs/BUG-1052-reading-time-lost-session-clock-reanchor.md) | ✅ | ✅ | 阅读时长被会话时钟重锚吃掉，速度/统计爆表（今日 0 分钟 / 125666 字·时⁻¹） |
| [BUG-1051](bugs/BUG-1051-series-audio-subtitle-memory-lost.md) | ✅ | ✅ | 同系列音轨选择与字幕调轴记忆丢失（统一合集迁移回归） |
| [BUG-1050](bugs/BUG-1050-video-mine-word-audio-datauri-dropped.md) | ✅ | ✅ | 视频/沉浸制卡本地源单词发音被当 data: URI 丢弃 |
| [BUG-1049](bugs/BUG-1049-gal-hook-window-autobind-late.md) | ✅ | ✅ | 捕获目标没有自动选中 Hibiki 启动的游戏（窗口迟到即永久停在 window_not_found） |
| [BUG-1048](bugs/BUG-1048-galgame-lookup-mouse-hook-lag.md) | ✅ | ✅ | galgame 查词后鼠标移动全局卡顿（WH_MOUSE_LL 装在 Flutter 主线程） |
| [BUG-1047](bugs/BUG-1047-ext-reload-orphans-content-script.md) | ✅ | ✅ | 扩展自更新reload孤立已开页content script需手动刷新 |
| [BUG-1046](bugs/BUG-1046-hook-overlay-transparent-hittest.md) | ✅ | ✅ | 隐藏背景后Hook文本浮窗点不动文字 |
| [BUG-1045](bugs/BUG-1045-ext-connection-heartbeat.md) | ✅ | ✅ | 扩展未连接:app内存last-seen无心跳+MV3 SW空闲回收 |
| [BUG-1044](bugs/BUG-1044-popup-auto-expand-rows-vs-columns.md) | ✅ | ✅ | 折叠词典「自动展开词典数」与「词典列数」冲突：绝对本数不随列数对齐致顶部参差 |
| [BUG-1043](bugs/BUG-1043-ios-smoke-update-dialog-steals-focus.md) | ✅ | ✅ | iOS冒烟测试焦点断言被启动期更新弹窗与恒真判定掩盖 |
| [BUG-1042](bugs/BUG-1042-ios-generated-xcconfig-tracked.md) | ✅ | ✅ | iOS Flutter 生成文件误入库导致 Mac 上 pod install 失败 |
| [BUG-1041](bugs/BUG-1041-global-lookup-card-corner-asymmetry.md) | ✅ | ✅ | 查词浮窗卡片左侧圆角右侧直角 |
| [BUG-1040](bugs/BUG-1040-mined-card-dialog-centered-and-above-popup.md) | ✅ | ✅ | 「卡片已在 Anki 中」是底部 sheet 且层级低于查词弹窗（被盖住看不见） |
| [BUG-1039](bugs/BUG-1039-native-tier-gif-explodes-mining.md) | ✅ | ✅ | 制卡「原片档」把 GIF 按源分辨率+源帧率导出 → 制卡/覆盖巨慢、Anki 无响应 |
| [BUG-1038](bugs/BUG-1038-galgame-auto-locale.md) | ✅ | ✅ | Hibiki 启动日文非 Unicode 游戏时界面乱码 |
| [BUG-1037](bugs/BUG-1037-steam-launch-duplicate-instance.md) | ✅ | ✅ | Steam 游戏启动并捕获触发重复实例且晚附着漏音频 |
| [BUG-1036](bugs/BUG-1036-extension-connection-reopen-stale.md) | ✅ | ✅ | 浏览器扩展重开后连接检测误报 API 未开启 |
| [BUG-1035](bugs/BUG-1035-glossary-first-ignores-selected-dict.md) | ✅ | ✅ | 长按选中词典对制卡无效：{glossary-first} 恒取第一本，Lapis 默认无字段消费 {selected-glossary} |
| [BUG-1034](bugs/BUG-1034-subtitle-row-extent-clip.md) | ✅ | ✅ | 视频字幕列表当前行末行文字被裁掉一半 |
| [BUG-1033](bugs/BUG-1033-popup-zoom-tooltip-misfire.md) | ✅ | ✅ | 嵌套查词弹出时 A- 的「缩小查词字号」tooltip 自动弹出遮挡正文 |
| [BUG-1032](bugs/BUG-1032-qb-webui-no-request-timeout.md) | ✅ | ✅ | qB WebUI 请求缺少超时 |
| [BUG-1031](bugs/BUG-1031-download-default-config-no-completion-poll.md) | ✅ | ✅ | 默认下载配置未传给完成轮询 |
| [BUG-1030](bugs/BUG-1030-extension-subtitle-panel-overlay.md) | ✅ | ✅ | 浏览器扩展字幕列表覆盖页面而非挤压画面 |
| [BUG-1029](bugs/BUG-1029-extension-subtitle-live-cumulative.md) | ✅ | ✅ | 浏览器扩展 YouTube 字幕列表逐字累积为重复行 |
| [BUG-1028](bugs/BUG-1028-texthooker-popup-cold-webview.md) | ✅ | ✅ | 捕获工作台查词弹窗每次冷建WebView加载缓慢 |
| [BUG-1027](bugs/BUG-1027-gal-diagnostics-audio-tracks-stale.md) | ✅ | ✅ | 兼容性诊断音轨快照不自动拉取且资源音频模式误报尚无数据 |
| [BUG-1026](bugs/BUG-1026-popup-wheel-speed-config.md) | ✅ | ✅ | 查词弹窗滚轮滚动慢，缺可配置速度项 |
| [BUG-1025](bugs/BUG-1025-clipboard-recopy-same-word-dedup.md) | ✅ | ✅ | 浏览器查词复制同一个词无法重复查（内容去重挡住手动重复复制） |
| [BUG-1024](bugs/BUG-1024-ext-shift-hover-pending-deadlock.md) | ✅ | ✅ | 浏览器扩展 Shift 悬停查词在途闸永久死锁致弹窗不敏感 |
| [BUG-1023](bugs/BUG-1023-drive-transient-408-not-retried.md) | ✅ | ✅ | Google Drive 瞬时故障(408/429/5xx)被判非重试整本skip |
| [BUG-1022](bugs/BUG-1022-galgame-helper-dialog-latency-and-restack.md) | ✅ | ✅ | galgame 引擎组件下载确认弹窗点击不立即出现且多次点击叠出多个弹窗 |
| [BUG-1021](bugs/BUG-1021-galgame-cardimage-alias-false-warning.md) | ✅ | ✅ | galgame 场景制卡误报缺少 {card-image}（旧别名瞎眼） |
| [BUG-1020](bugs/BUG-1020-clipboard-watcher-pref-flip-desync.md) | ✅ | ✅ | Windows剪贴板监听页内翻转开关后永久失效 |
| [BUG-1019](bugs/BUG-1019-profile-swallows-audiobook-progress.md) | ✅ | ✅ | profile 切换吞听书进度/倍速：进度型 pref 被快照/prune/回灌 |
| [BUG-1018](bugs/BUG-1018-rename-not-applied-everywhere.md) | ✅ | ✅ | 改名/改作者不生效：override title 消费面缺口 + 作者保存不刷新 + SRT 空 bookKey 互踩 + profile 吞 override |
| [BUG-1017](bugs/BUG-1017-reader-fixed-layout-svg-blank.md) | 🚧 | ✅ | 固定版式SVG竖排EPUB打开白屏·cloak被init同步异常卡住 |
| [BUG-1016](bugs/BUG-1016-webdav-anonymous-empty-credentials.md) | ✅ | ✅ | WebDAV/FTP 匿名同步：空用户名密码被硬拦 |
| [BUG-1015](bugs/BUG-1015-desktop-lookup-autoread-first-silent.md) | ✅ | ✅ | 桌面首次查词自动发音无声·media_kit播放器冷启动 |
| [BUG-1014](bugs/BUG-1014-win-update-desktop-icon-move.md) | ✅ | ✅ | Windows 更新后桌面快捷方式移位 |
| [BUG-1013](bugs/BUG-1013-external-window-attach-ready-race.md) | ✅ | ✅ | 外部窗口挖矿在helper就绪前打开共享内存导致降级 |
| [BUG-1012](bugs/BUG-1012-ext-shadow-dom-lookup.md) | ✅ | ✅ | 浏览器扩展无法读取Shadow DOM内文字(B站评论区) |
| [BUG-1011](bugs/BUG-1011-interconnect-video-collection-playlist-autoplay.md) | ✅ | ✅ | 互联视频合集列表缺失+无自动连播·客户端合集播放 |
| [BUG-1010](bugs/BUG-1010-video-controls-autohide-focus-loss.md) | 🚧 | 🚧 | 视频控制条自动隐藏后键盘焦点疑似丢失 |
| [BUG-1009](bugs/BUG-1009-collection-detail-focus-id-clash.md) | ✅ | ✅ | 合集详情页返回后书架同名卡手柄焦点不可达 |
| [BUG-1008](bugs/BUG-1008-shelf-tag-filter-contradictory-empty.md) | ✅ | ✅ | 标签筛选下 SRT 命中仍显示无匹配空态且丢失下拉刷新 |
| [BUG-1007](bugs/BUG-1007-texthooker-anki-health-hardcoded.md) | ✅ | ✅ | 游戏工作台健康卡 Anki 行恒显未配置 |
| [BUG-1006](bugs/BUG-1006-anime-download-embedded-pop.md) | ✅ | 🚧 | 下载页内嵌推送成功后误 pop 宿主路由 |
| [BUG-1005](bugs/BUG-1005-mining-word-audio-remote-source.md) | ✅ | ✅ | 制卡缺单词音频·扩展needsAudio门+制卡器忽略远程发音源 |
| [BUG-1004](bugs/BUG-1004-interconnect-mining-audio-host-clip.md) | ✅ | ✅ | 互联视频制卡句子音频改 host 端裁绕开 client ffmpeg 抓远端流 |
| [BUG-1003](bugs/BUG-1003-download-kb-inset.md) | ✅ | ✅ | 下载页输入apikey时软键盘顶掉贴底下载任务区 |
| [BUG-1002](bugs/BUG-1002-jimaku-download-anilist-only-no-query-fallback.md) | ✅ | ✅ | 下载页字幕搜索仅按AniList id无文本回退致误报无字幕 |
| [BUG-1001](bugs/BUG-1001-lookup-panel-pin-block-off-faint-light.md) | ✅ | ✅ | 桌面查词浮窗顶栏图钉/防截屏关闭态浅色下太淡 |
| [BUG-1000](bugs/BUG-1000-floating-lyric-tap-dropped-stale-reader-handler.md) | ✅ | ✅ | 桌面悬浮字幕点词后台听书时静默丢弃(reader卸载后channel残留!mounted handler) |
| [BUG-999](bugs/BUG-999-lookup-slide-class-leak-invisible-cards.md) | ✅ | ✅ | app外查词第二张卡永远不可见——滑出class泄漏在复用根壳上 |
| [BUG-998](bugs/BUG-998-backup-audiobooks-untick-not-stripped.md) | ✅ | ✅ | 覆盖导入取消勾选有声书仍恢复幽灵有声书 |
| [BUG-997](bugs/BUG-997-video-import-uninvited-unskippable.md) | ✅ | ✅ | 覆盖导入视频强行进且无法取消勾选 |
| [BUG-996](bugs/BUG-996-remote-video-resume-and-subtitle-delay-sync.md) | ✅ | ✅ | 互联远端视频不续播(从头)+ 字幕调轴(delay)不同步 |
| [BUG-995](bugs/BUG-995-video-overview-hero-excludes-remote.md) | ✅ | ✅ | 视频页「继续观看」+「媒体库概览」在只有远端视频时不显示且不计入远端 |
| [BUG-994](bugs/BUG-994-video-auto-refresh-remote-on-tab-return.md) | ✅ | ✅ | 切回视频 tab 不自动拉远端视频(远端视频要手动下拉刷新才出来) |
| [BUG-992](bugs/BUG-992-shelf-auto-refresh-remote-on-tab-return.md) | ✅ | ✅ | 切回书架 tab 不自动拉远端书(远端书+书库概览总数要手动下拉刷新才补齐) |
| [BUG-991](bugs/BUG-991-shelf-overview-total-excludes-remote.md) | ✅ | ✅ | 书架「书库概览」总数漏算远端书(只数本地卡,不数书架上可见的互联远端占位卡) |
| [BUG-990](bugs/BUG-990-interconnect-audiobook-download-loading-gap.md) | ✅ | ✅ | 互联下载有声书两阶段之间露出「无转圈的普通书」(空窗期本地卡缺加载指示) |
| [BUG-989](bugs/BUG-989-interconnect-book-collection-count-remote.md) | ✅ | ✅ | 互联书籍合集行计数未计入远端占位书 |
| [BUG-988](bugs/BUG-988-interconnect-upload-toggles.md) | ✅ | ✅ | 互联解耦后失去「独立控制上不上传到互联对端」的能力 |
| [BUG-987](bugs/BUG-987-interconnect-pair-dialog-latch.md) | ✅ | ✅ | 互联首次配对失败后刷新不再弹申请框、只提示失败 |
| [BUG-973](bugs/BUG-973-macos-traffic-light-video-overlap.md) | ✅ | ✅ | macOS 交通灯遮挡视频退出按钮/左上角OSD |
| [BUG-972](bugs/BUG-972-popup-css-ctx-adjust-unclosed-brace.md) | ✅ | ✅ | popup.css .ctx-adjust-button 缺闭合括号吞掉 .global-lookup-ext-hit 高亮规则 |
| [BUG-971](bugs/BUG-971-ankiconnect-host-scheme.md) | ✅ | ✅ | AnkiConnect 主机字段吞掉 http:// 变成 http: |
| [BUG-970](bugs/BUG-970-reading-goal-first-set-no-entry.md) | ✅ | ✅ | 统计页每日/每周目标从未设置时无任何设置入口 |
| [BUG-969](bugs/BUG-969-reader-settings-sheet-120fps.md) | ✅ | ✅ | 阅读设置抽屉滚动与拖动跑不满120fps |
| [BUG-968](bugs/BUG-968-audiobook-export-text-audio.md) | ✅ | ✅ | 有声书片段导出文字与选区不符且移动端缺少音频 |
| [BUG-967](bugs/BUG-967-reader-context-menu-stack.md) | ✅ | ✅ | Windows 查词弹窗后右键菜单位于底层且重复累加 |
| [BUG-966](bugs/BUG-966-subtitle-list-mining-audio.md) | ✅ | ✅ | 字幕列表点词查词制卡音频截错句(锚到播放位置而非被点cue) |
| [BUG-965](bugs/BUG-965-longpress-speed-drag-jank.md) | ✅ | ✅ | 长按倍速拖动卡顿：每步全页 setState 掉帧 |
| [BUG-964](bugs/BUG-964-interconnect-video-subtitle-not-synced.md) | ✅ | ✅ | 互联视频live push不带外挂字幕 |
| [BUG-963](bugs/BUG-963-shelf-filter-collection-cover.md) | ✅ | ✅ | 筛选时合集内有声书成员丢封面 |
| [BUG-962](bugs/BUG-962-space-textfield-swallowed.md) | ✅ | ✅ | 文本框物理键盘空格被全局 DoNothingIntent 吞掉 |
| [BUG-961](bugs/BUG-961-voice-hook-helper-release-missing.md) | ✅ | ✅ | galgame voice hook helper 引擎组件下载 404（release 从未产出） |
| [BUG-960](bugs/BUG-960-textrender-thread-catalog.md) | ✅ | ✅ | 9nine 的 Luna 线程列表缺少 TextRender |
| [BUG-959](bugs/BUG-959-local-media-shelf-perf.md) | ✅ | ✅ | 本地视频/书籍页首屏慢：封面全分辨率解码+合集N+1查询+首帧同步stat |
| [BUG-958](bugs/BUG-958-gal-hook-ready-signal-late.md) | ✅ | ✅ | Galgame helper 已注入但 ready 信号过晚导致 engine_attach_failed |
| [BUG-957](bugs/BUG-957-galgame-dead-session-controller-leftover.md) | ✅ | ✅ | 旧 GalgameSessionController 死代码残留致查词面板 galgame 制卡出口失效 |
| [BUG-956](bugs/BUG-956-gal-mining-serial-queue-poisoning.md) | ✅ | ✅ | galgame 制卡串行队列异常毒化后所有后续制卡永久挂起 |
| [BUG-955](bugs/BUG-955-gal-mining-historical-line-media-mismatch.md) | ✅ | ✅ | 历史行制卡错配当前语音与当前画面且无降级标记 |
| [BUG-954](bugs/BUG-954-texthooker-mine-sentence-empty-non-windows.md) | ✅ | ✅ | 非外部窗口模式制卡 sentence 字段恒空 |
| [BUG-953](bugs/BUG-953-texthooker-popup-overlay-cross-tab-residue.md) | ✅ | ✅ | games tab 保活时查词弹窗与 barrier 跨 tab 残留遮挡 |
| [BUG-952](bugs/BUG-952-texthooker-thread-dropdown-value-mismatch.md) | ✅ | ✅ | texthooker 线程下拉 value 与动态 items 失配触发 debug 断言红屏 |
| [BUG-951](bugs/BUG-951-gal-overlay-click-through-cross-process.md) | 🚧 | 🚧 | Hook 浮窗鼠标穿透 HTTRANSPARENT 跨进程不生效存疑须真机验证 |
| [BUG-950](bugs/BUG-950-gal-hook-session-stale-line-bleed.md) | ✅ | ✅ | galgame hook 会话重启后旧行串入新会话且新文本被当重复静默丢弃 |
| [BUG-949](bugs/BUG-949-unity-resource-audio-extractor-stall.md) | ✅ | ✅ | Unity 资源音频提取队列阻塞后持续降级 |
| [BUG-948](bugs/BUG-948-dual-game-capture-acceptance.md) | ✅ | ✅ | Galgame 捕获不能稳定将正确文本与游戏资源语音一一配对并制卡 |
| [BUG-947](bugs/BUG-947-manosaba-text-loopback-hybrid.md) | ✅ | ✅ | Manosaba 正确文本 Hook 与 Loopback 音频不能同时保留 |
| [BUG-946](bugs/BUG-946-database-schema-v48-compat.md) | ✅ | ✅ | 游戏分支无法打开 schema v48 用户数据库 |
| [BUG-945](bugs/BUG-945-texthooker-popup-ui-scale.md) | ✅ | ✅ | 捕获工作台非默认缩放下查词断言 |
| [BUG-944](bugs/BUG-944-gal-text-thread-selector.md) | ✅ | ✅ | Galgame 捕获文本缺少 Luna 风格线程选择 |
| [BUG-943](bugs/BUG-943-video-card-bottom-gap.md) | ✅ | ✅ | 视频卡底部常驻空白（续 BUG-926 16:9 封面修复） |
| [BUG-942](bugs/BUG-942-prev-cue-button-always-jump.md) | ✅ | ✅ | 上/下一句字幕按钮太远时退化成 3 秒 seek |
| [BUG-941](bugs/BUG-941-texthooker-popup-platform-view-reparent.md) | ✅ | ✅ | 捕获工作台查词 WebView 重建后空白卡死 |
| [BUG-940](bugs/BUG-940-tag-filter-collection-rescue.md) | ✅ | ✅ | 标签筛选:打了标签的合集筛不出来(成员级过滤先于折叠剥空合集组) |
| [BUG-939](bugs/BUG-939-subtitle-menu-reenumerate.md) | ✅ | ✅ | 字幕轨菜单每次打开都重跑ffprobe显加载条+已有字幕先消失 |
| [BUG-938](bugs/BUG-938-collections-sync-trigger-gap.md) | ✅ | ✅ | 合集经常没同步：合集维度只搭载低频全量 sweep，日常关书/切后台路径从不推送合集 |
| [BUG-937](bugs/BUG-937-interconnect-video-cover-n2.md) | ✅ | ✅ | 互联视频浏览极慢：封面端点每张封面重跑整份 listVideos 清单（O(N²)） |
| [BUG-936](bugs/BUG-936-video-ime-space-playpause.md) | ✅ | ✅ | 日文IME激活时视频页空格无法播放暂停（BUG-853 修复真机仍失效） |
| [BUG-935](bugs/BUG-935-stats-chars-wan-unit.md) | ✅ | ✅ | 阅读统计字符数汇总缺万单位 |
| [BUG-934](bugs/BUG-934-prev-sentence-dup.md) | ✅ | ✅ | 前加一句制卡把当前句重复采集两遍 |
| [BUG-933](bugs/BUG-933-mining-ui-jank-isolate.md) | ✅ | ✅ | 制卡媒体处理阻塞UI线程未响应 |
| [BUG-932](bugs/BUG-932-popup-mine-plus-size.md) | ✅ | ✅ | 查词弹窗制卡加号(+)比相邻图标小 |
| [BUG-931](bugs/BUG-931-video-favorite-osd-topleft.md) | ✅ | ✅ | 视频收藏快捷键唤起进度条+底部提示统一左上角OSD |
| [BUG-930](bugs/BUG-930-subtitle-list-resize-cursor.md) | ✅ | ✅ | 视频字幕列表左缘调宽把手 hover 不显 resizeLeftRight（左右箭头）光标 |
| [BUG-929](bugs/BUG-929-ass-mpv-windows-font-fallback.md) | ✅ | ✅ | ASS 缺失字体在 Windows 上与 mpv 回退不一致 |
| [BUG-928](bugs/BUG-928-video-card-16x9-gap.md) | ✅ | ✅ | 视频卡对标准 16:9 封面留空隙·封面比例随标题长短浮动 |
| [BUG-927](bugs/BUG-927-reader-native-selection-blocks-lookup-and-rightclick-crash.md) | ✅ | ✅ | 阅读器原生选区残留卡住查词 + 右键闪退 |
| [BUG-926](bugs/BUG-926-popup-touch-copy-disabled.md) | ✅ | ✅ | 词典弹窗触屏无法复制释义(撤回BUG-762全量禁选) |
| [BUG-925](bugs/BUG-925-settings-all-sections-collapsible.md) | ✅ | ✅ | 设置所有带标题分区都应可折叠，默认展开/收起互不影响 |
| [BUG-924](bugs/BUG-924-video-dict-dismiss-shortcut.md) | ✅ | ✅ | 视频词典浮层无法用快捷键关闭·浮层开着时快捷键穿透控制视频 |
| [BUG-923](bugs/BUG-923-immersive-cursor-lock-button-no-idle-rehide.md) | ✅ | ✅ | 沉浸模式鼠标光标与沉浸退出按钮静止时不隐藏（缺「空闲重隐」路径，除非把鼠标移到别处） |
| [BUG-922](bugs/BUG-922-scm-landscape-sentence-collapsed.md) | ✅ | ✅ | 制卡·选择句子上下文对话框横屏塌陷只剩选项看不见句子 |
| [BUG-921](bugs/BUG-921-mining-collection-tag.md) | ✅ | ✅ | 制卡缺少所属合集名标签 |
| [BUG-920](bugs/BUG-920-media-source-open-folder-forward-slash.md) | ✅ | ✅ | 管理来源打开文件夹按钮路径不对 |
| [BUG-919](bugs/BUG-919-anilist-macron-search.md) | ✅ | ✅ | 番剧下载AniList搜索:带macron长音的罗马字全无结果 |
| [BUG-918](bugs/BUG-918-subtitle-offset-input-no-live-update.md) | ✅ | ✅ | 字幕偏移输入框不按回车不更新·退格没反应 |
| [BUG-917](bugs/BUG-917-video-clip-mp4-muxer.md) | ✅ | ✅ | 视频片段导出 exit -22（捆绑 ffmpeg-min 无 matroska muxer，输出跟随源容器） |
| [BUG-916](bugs/BUG-916-subtitle-list-shift-hover-offset.md) | ✅ | ✅ | 视频字幕列表Shift悬停查词偏左一格 |
| [BUG-915](bugs/BUG-915-ass-user-scale-and-plain-off-mode.md) | ✅ | ✅ | 尊重字幕不能调字号；关闭尊重时 ASS 特效层叠印乱字 |
| [BUG-914](bugs/BUG-914-remove-release-diagnostic-noise.md) | ✅ | ✅ | 发布版残留诊断日志/性能打点（查词·弹窗·按句同步热路径） |
| [BUG-913](bugs/BUG-913-asymmetric-disposal-leak.md) | ✅ | ✅ | 常驻服务/Notifier/provider 未对称释放（泄漏） |
| [BUG-912](bugs/BUG-912-state-not-reset-on-exception-path.md) | ✅ | ✅ | 异常/取消路径状态不复位（Windows 弹窗资产永久闩 + 长按缺 onLongPressCancel） |
| [BUG-911](bugs/BUG-911-fail-open-swallow-add-logging.md) | ✅ | ✅ | fail-open 静默吞异常致线上不可诊断（补 ErrorLogService 日志） |
| [BUG-910](bugs/BUG-910-video-subtitle-dismiss-halo-reloop.md) | ✅ | ✅ | 视频字幕查词点空白想关闭却重复查同一个词 |
| [BUG-909](bugs/BUG-909-remove-vertical-forensic-probes.md) | ✅ | ✅ | 移除发布版残留的竖排取证探针（TODO-792/753 系列 + 753-DIAG） |
| [BUG-908](bugs/BUG-908-lan-sync-server-hardening.md) | ✅ | ✅ | LAN 局域网同步服务器健壮性欠账（token 膨胀 / PROPFIND 同步阻塞 / 写无互斥） |
| [BUG-907](bugs/BUG-907-danmaku-layout-binary-and-isolate-parse.md) | ✅ | ✅ | 弹幕两项性能缺陷：布局每帧 O(N) 全量扫描 + 20MB sidecar 主 isolate 同步解析 |
| [BUG-906](bugs/BUG-906-prefs-version-txn-and-indexes.md) | ✅ | ✅ | 偏好版本并发自增丢失 + 查询热路径缺索引 |
| [BUG-905](bugs/BUG-905-ffmpegkit-precise-cancel.md) | ✅ | ✅ | 移动端 ffmpeg 超时用 FFmpegKit.cancel() 误杀全部并发会话 |
| [BUG-904](bugs/BUG-904-anki-gaiji-cache-key-per-dict.md) | ✅ | ✅ | Anki 外字(gaiji)媒体缓存键漏词典名 → 跨词典串味 |
| [BUG-903](bugs/BUG-903-audiobook-manual-seek-explicit-flag.md) | ✅ | ✅ | 有声书暂停态手动 seek 后显式 seek 抑制旗不复位，cue/高亮卡住 |
| [BUG-902](bugs/BUG-902-anki-dict-media-path-normalize.md) | ✅ | ✅ | 制卡词典图片脏path未归一化导致坏图 |
| [BUG-901](bugs/BUG-901-subtitle-seekbar-tap-proximity.md) | ✅ | ✅ | 字幕点击与进度条点击命中区重叠误触 |
| [BUG-900](bugs/BUG-900-secondary-subtitle-same-list.md) | ✅ | ✅ | 副字幕无法添加外挂字幕·应与主字幕共用同一可用字幕列表 |
| [BUG-899](bugs/BUG-899-collection-tag-drop-target.md) | ✅ | ✅ | 标签拖到合集行头无接收（合集打标签仅详情页按钮入口） |
| [BUG-898](bugs/BUG-898-audio-follow-image-pause-mask-persist.md) | ✅ | ✅ | 音频跟随遇图片暂停失效且遮罩未揭，遮罩揭开状态应持久化并与图片库双向同步 |
| [BUG-897](bugs/BUG-897-ass-size-outline-mpv-parity.md) | ✅ | ✅ | ASS 字幕字号偏小、描边偏细：cell 校准含 lineGap + 居中描边只显一半，与 mpv/libass 不齐 |
| [BUG-896](bugs/BUG-896-ankidroid-open-note-view-uri.md) | ✅ | ✅ | AnkiDroid 中打开卡片失败：ACTION_VIEW note URI 无 activity 处理 |
| [BUG-895](bugs/BUG-895-video-cards-too-large-on-phone.md) | ✅ | ✅ | 手机端视频卡片过大（窄屏只出 1 列铺满整屏） |
| [BUG-894](bugs/BUG-894-remote-video-reload-on-return.md) | ✅ | ✅ | 互联远端视频看完返回即重拉列表 |
| [BUG-893](bugs/BUG-893-favorited-sentences-stat-zero.md) | ✅ | ✅ | 阅读统计「收藏语句」计数恒为 0 |
| [BUG-892](bugs/BUG-892-reading-time-suspend-inflation.md) | ✅ | ✅ | 阅读时长记账把后台/挂起/睡眠时长计为阅读（34h 的书 / 单小时 >1h / 凌晨幻影 / 纵轴 "2h 2h"） |
| [BUG-891](bugs/BUG-891-remote-mining-audio-tls.md) | ✅ | ✅ | 远端流媒体制卡句子音频 ffmpeg-kit 无 https/自签 Protocol not found |
| [BUG-890](bugs/BUG-890-paused-audio-follow-image-snap.md) | ✅ | ✅ | 暂停/图片等待时有声书跟随把阅读器拽回音频位置 |
| [BUG-889](bugs/BUG-889-book-completed-status.md) | ✅ | ✅ | 书/有声书无「已读完」状态·概览 Completed 恒 0·无手动标记入口 |
| [BUG-888](bugs/BUG-888-tag-count-multimedia.md) | ✅ | ✅ | 标签管理器对有声书/视频标签显示 0 本 |
| [BUG-887](bugs/BUG-887-top-progress-squeeze-frost.md) | ✅ | ✅ | 挤压模式顶部进度不应有毛玻璃且不应压住正文首行 |
| [BUG-886](bugs/BUG-886-collapse-header-center.md) | ✅ | ✅ | 折叠设置分组标题头文字与箭头未垂直居中 |
| [BUG-885](bugs/BUG-885-ext-shift-hover-miss.md) | 🚧 | 🚧 | 浏览器扩展 Shift 悬停查词约 80% 不弹（机器相关，本机未复现） |
| [BUG-884](bugs/BUG-884-extension-lookup-compact-result.md) | ✅ | ✅ | 浏览器扩展查词响应重复携带原始词条导致冷链路慢 |
| [BUG-883](bugs/BUG-883-extension-shadow-text-align.md) | ✅ | ✅ | 浏览器扩展弹窗继承宿主页居中对齐 |
| [BUG-882](bugs/BUG-882-lyrics-restore-position.md) | ✅ | ✅ | 歌词模式重开书高亮跳回开头 |
| [BUG-881](bugs/BUG-881-video-subtitle-list-lookup-barrier.md) | ✅ | ✅ | 查词浮层开着时列表下一个词被 dismiss barrier 吞掉 |
| [BUG-880](bugs/BUG-880-video-shift-lookup-static-cursor.md) | ✅ | ✅ | Shift 查词静止光标不触发（"按了不出"） |
| [BUG-879](bugs/BUG-879-video-subtitle-list-shift-hover.md) | ✅ | ✅ | 字幕列表单词无法 Shift 悬停查词 |
| [BUG-878](bugs/BUG-878-video-subtitle-list-font-persist.md) | ✅ | ✅ | 字幕列表字号每次重开重置且上限太小 |
| [BUG-877](bugs/BUG-877-video-subtitle-list-panel-resize.md) | ✅ | ✅ | 字幕列表面板大小不可自定义 |
| [BUG-876](bugs/BUG-876-favorite-jump-missing-offset-text-fallback.md) | ✅ | ✅ | 书内点收藏「有时」跳不到句子位置（normCharOffset 缺失时静默失败/落章首） |
| [BUG-875](bugs/BUG-875-reader-vertical-single-char-line-end-flip.md) | ✅ | ✅ | 竖排有声书读到「句首是行尾单字」的句子时凭空前翻一页、下一句又翻回 |
| [BUG-874](bugs/BUG-874-subtitle-list-lookup-barrier.md) | ✅ | ✅ | 查词浮层打开时点字幕列表下一个词被 dismiss barrier 吞掉，必须先关弹窗 |
| [BUG-873](bugs/BUG-873-macos-trafficlight-overlap.md) | ✅ | ✅ | macOS 交通灯按钮与顶部导航/返回按钮重叠 |
| [BUG-872](bugs/BUG-872-update-channel-pingpong.md) | ✅ | ✅ | 调试版与正式版来回更新 |
| [BUG-871](bugs/BUG-871-win-touch-popup-scroll-primary.md) | ✅ | ✅ | Windows 触屏手指滑不动查词弹窗：注入触点缺 POINTER_FLAG_PRIMARY |
| [BUG-870](bugs/BUG-870-popup-touchpad-scroll-native.md) | ✅ | ✅ | 查词弹窗触控板滚不动 / 很难滚：native sendScroll 无残差截断 + JS 0.24 过度降速 |
| [BUG-869](bugs/BUG-869-fscx-line-level-squash.md) | ✅ | ✅ | 静态 \fscx/\fscy 被按行级「最后值生效」建模，句尾/前缀压扁标签把整行压扁 |
| [BUG-868](bugs/BUG-868-reader-content-ready-timeout-pagination-wedge.md) | ✅ | ✅ | 开EPUB偶发卡住·内容就绪兜底超时漏复位导航态致翻页永久失效 |
| [BUG-867](bugs/BUG-867-ass-fontname-gdi-fullname.md) | ✅ | ✅ | 装了字幕指定字体 hibiki 仍用回退字体（ASS Fontname=GDI 全名解析缺失） |
| [BUG-866](bugs/BUG-866-reader-live-margin-theme-gate.md) | ✅ | ✅ | 阅读器余白/主题改完不实时生效须退出重进(样式重锚就绪门控静默丢CSS) |
| [BUG-865](bugs/BUG-865-anki-popup-engine-missing-channel.md) | ✅ | ✅ | 外部查词面制卡 MissingPluginException 副engine未注册anki channel |
| [BUG-864](bugs/BUG-864-gdrive-sync-transient-no-retry.md) | ✅ | ✅ | Google Drive 聚合同步瞬时网络超时不重试整轮放弃 |
| [BUG-863](bugs/BUG-863-embedded-sub-poison-track.md) | ✅ | ✅ | 内嵌字幕单遍抽取被一条毒轨整批击穿 |
| [BUG-861](bugs/BUG-861-video-shift-hover-switch.md) | ✅ | ✅ | 视频按住Shift无法连续切换查词 |
| [BUG-860](bugs/BUG-860-popup-link-overflow.md) | ✅ | ✅ | 查词弹窗长URL链接出框 |
| [BUG-859](bugs/BUG-859-global-lookup-nested-popup-position.md) | ✅ | ✅ | 全局查词嵌套弹窗弹出位置不对 |
| [BUG-858](bugs/BUG-858-anki-overwrite-sentence.md) | ✅ | ✅ | Anki 覆盖卡片只覆盖图片和语音，原文句子未覆盖 |
| [BUG-857](bugs/BUG-857-horizontal-swipe-direction-not-flipped.md) | ✅ | ✅ | 横排滑动翻页方向未随书写方向翻转（和竖排一样，应与日语相反） |
| [BUG-856](bugs/BUG-856-mobile-swipe-insensitive-lookup.md) | ✅ | ✅ | 手机滑动翻页迟钝且短滑误触查词 |
| [BUG-855](bugs/BUG-855-ass-fontsize-em-vs-cell.md) | ✅ | ✅ | ASS Fontsize 被当 em 用，字号比 mpv 整体大一截 |
| [BUG-854](bugs/BUG-854-selection-menu-favorite.md) | ✅ | ✅ | 移动端选区菜单缺少收藏项 |
| [BUG-853](bugs/BUG-853-video-ime-space-pause.md) | ✅ | ✅ | 日语输入法激活时视频页按空格无法暂停 |
| [BUG-852](bugs/BUG-852-lyrics-blur-exposes-context.md) | ✅ | ✅ | 歌词模式模糊只盖当前句，前后文暴露 |
| [BUG-851](bugs/BUG-851-dict-dark-usage-tag-washed.md) | ✅ | ✅ | ダークモードで辞書の使い方タグがライト背景のまま浮く |
| [BUG-850](bugs/BUG-850-dict-ruby-hspacing-overlap.md) | ✅ | ✅ | 辞書例文の逐字ルビが横方向に重なる |
| [BUG-849](bugs/BUG-849-reader-paginated-live-style.md) | ✅ | ✅ | 分页模式改字号/边距/主题不实时生效需重开书 |
| [BUG-848](bugs/BUG-848-continue-watching-nextup-hero.md) | ✅ | ✅ | 继续观看hero不前进下一集停在旧集/不认远端进度 |
| [BUG-847](bugs/BUG-847-remote-cover-disk-cache.md) | ✅ | ✅ | 远端封面无磁盘缓存每次冷启动重下 |
| [BUG-846](bugs/BUG-846-nested-update-channels.md) | ✅ | ✅ | 测试版/调试版通道应收到正式版更新（嵌套合集） |
| [BUG-845](bugs/BUG-845-webdav-folder-slash-spill.md) | ✅ | ✅ | WebDAV book folderId 缺尾斜杠致进度文件溢出根目录并删除对端 in-folder 副本 |
| [BUG-844](bugs/BUG-844-lyrics-shift-hover-lookup.md) | ✅ | ✅ | 歌词模式不支持Shift/悬停查词 |
| [BUG-843](bugs/BUG-843-top-progress-overlaps-first-line.md) | ✅ | ✅ | 顶部阅读进度毛玻璃pill压住正文首行 |
| [BUG-842](bugs/BUG-842-popup-native-title-tooltip-flies.md) | ✅ | ✅ | Windows查词弹窗调整上下文等按钮原生title提示飞到窗口角落 |
| [BUG-841](bugs/BUG-841-subtitle-list-effect-dup.md) | ✅ | ✅ | 字幕列表特效叠加ASS未去重 |
| [BUG-840](bugs/BUG-840-bilingual-bottom-overlap.md) | ✅ | ✅ | 双语底部对白跨层/边距重叠 |
| [BUG-839](bugs/BUG-839-fullscreen-autoplay-esc-stack.md) | ✅ | ✅ | 全屏连播换集漏栈致ESC逐层回退 |
| [BUG-838](bugs/BUG-838-video-subtitle-lookup-seek-steal.md) | ✅ | ✅ | 视频字幕点字查词被进度条隐形热区抢成seek跳走 |
| [BUG-837](bugs/BUG-837-video-fullscreen-desktop-lock.md) | ✅ | ✅ | 桌面视频全屏独占锁死桌面无法切到其他软件 |
| [BUG-836](bugs/BUG-836-video-ultra-anime4k-ul-windows-black.md) | ✅ | ✅ | 视频画质增强极高档(Anime4K UL)在 Windows ANGLE 后端黑屏 |
| [BUG-835](bugs/BUG-835-ffmpeg-failure-summary-tail.md) | ✅ | ✅ | 制卡句子音频失败toast只显示ffmpeg版本banner看不到真因 |
| [BUG-834](bugs/BUG-834-remote-card-timer-leak.md) | ✅ | ✅ | HomeVideoPage的videoBooks watch订阅dispose取消时遗留drift缓存保留Timer致isolate不退出+CI全量单测挂死60min |
| [BUG-833](bugs/BUG-833-ass-karaoke-layers-stacked.md) | ✅ | ✅ | OP 多层卡拉 OK 同句三层被竖排堆叠成「三个字幕」 |
| [BUG-832](bugs/BUG-832-backup-media-sources-dict-history-leak.md) | ✅ | ✅ | 备份导出泄漏 media_sources 本地路径与 dictionary_history 查词记录 |
| [BUG-831](bugs/BUG-831-develop-md3-guard-red.md) | ✅ | ✅ | develop md3_static 守卫红:jimaku ListTile + collection-delete CheckboxListTile 2处既存违规 |
| [BUG-830](bugs/BUG-830-playlist-collection-not-reconciled.md) | ✅ | ✅ | m3u8播放列表增删视频后合集成员不更新 |
| [BUG-829](bugs/BUG-829-ffprobe-missing-logged-as-error.md) | ✅ | ✅ | 内封字幕字体枚举缺 ffprobe 被当错误记日志 |
| [BUG-828](bugs/BUG-828-backup-orphan-tables-leak.md) | ✅ | ✅ | 备份导出泄漏合集/标签/书架/搜索历史/删除墓碑等未受类别控制的孤儿表 |
| [BUG-827](bugs/BUG-827-android-mine-cover-fileprovider.md) | ✅ | ✅ | 安卓阅读器制卡书籍封面缺失(FileProvider 未覆盖 app_flutter 解压目录) |
| [BUG-826](bugs/BUG-826-popup-topbar-overlap-narrow.md) | ✅ | ✅ | 查词弹窗顶栏按钮窄宽时重叠 |
| [BUG-825](bugs/BUG-825-subtitle-hit-seekbar.md) | ✅ | ✅ | 点视频进度条被误判成点字幕触发查词 |
| [BUG-824](bugs/BUG-824-ankidroid-mine-permission-prompt.md) | ✅ | ✅ | AnkiDroid 权限未授予制卡失败无明显提醒 |
| [BUG-823](bugs/BUG-823-episode-switch-dualplay.md) | ✅ | ✅ | 切换剧集时上一个视频仍在播放（过渡期双音轨） |
| [BUG-822](bugs/BUG-822-subtitle-group-order-padding-slide.md) | ✅ | ✅ | 换句时字幕组序翻转致避让 padding 动画重播（每句对白入场滑跳） |
| [BUG-821](bugs/BUG-821-debug-update-check-plain-version.md) | ✅ | ✅ | beta/debug通道装无后缀X.Y.Z包永判已是最新 |
| [BUG-820](bugs/BUG-820-ass-scale-letterbox-container.md) | ✅ | ✅ | ASS 字号/描边缩放基准误用播放器容器高（应为 fit:contain 视频内容矩形） |
| [BUG-819](bugs/BUG-819-ass-bold0-fake-bold.md) | ✅ | ✅ | ASS `Bold=0` 被用户统一字重假粗体化（字号/描边观感全毁） |
| [BUG-818](bugs/BUG-818-popup-surface-translucent-wallpaper.md) | ✅ | ✅ | 查词浮窗卡片背景半透明透出壁纸浅色下看不清 |
| [BUG-817](bugs/BUG-817-merge-text-image-spread-mispair.md) | ✅ | ✅ | 自动跨页把文本章与固定布局插画章错配成spread导致合并插图失效 |
| [BUG-816](bugs/BUG-816-backup-export-category-gating.md) | ✅ | ✅ | 导出未按功能类别剥离个人数据(收藏句/音频源路径/字体路径/sync开关/配对token泄漏) |
| [BUG-815](bugs/BUG-815-init-retry-race.md) | ✅ | ✅ | 启动数据根不可达/看门狗重试致「数据全空」观感(移动端竞态 + 桌面静默回退空默认库) |
| [BUG-814](bugs/BUG-814-interconnect-video-list-empty.md) | ✅ | ✅ | 互联开启后手机视频列表为空(host listVideos 每视频串行 ffmpeg 探测超过 client 15s 超时) |
| [BUG-813](bugs/BUG-813-interconnect-download-no-reading-progress.md) | ✅ | ✅ | 互联手动下载远端书不带回阅读记录(阅读进度/有声书断点) |
| [BUG-812](bugs/BUG-812-interconnect-audiobook-not-in-collection.md) | ✅ | ✅ | 互联开启后手机上有声书不进合集(host listBooks 只用 epub\|bookKey 查归属，漏 srt-backed 有声书的 srt\|uid 成员键) |
| [BUG-811](bugs/BUG-811-remote-video-list-timeout-toast.md) | ✅ | ✅ | 远端视频清单超时把异常原文泄漏进 toast |
| [BUG-810](bugs/BUG-810-backup-import-overlay-no-progress.md) | ✅ | ✅ | 备份导入复制阶段无进度条遮罩 |
| [BUG-809](bugs/BUG-809-audiobook-clip-mjpeg-mov-size.md) | ✅ | ✅ | 有声书导出片段桌面仍用mjpeg/.mov无帧间压缩导致30秒200MB且非通用格式 |
| [BUG-808](bugs/BUG-808-audiobook-clip-highlight-reflow.md) | ✅ | ✅ | 有声书导出片段竖排逐句高亮撑大盒子导致整段文字重新排版抖动 |
| [BUG-807](bugs/BUG-807-multiselect-combine-icon-tooltip.md) | ✅ | ✅ | 多选栏组合成系列图标与收藏夹雷同且无tooltip |
| [BUG-806](bugs/BUG-806-dict-columns-autofit.md) | ✅ | ✅ | 词典最多列数自动调整对方框布局不生效 |
| [BUG-805](bugs/BUG-805-video-missing-reimport-noop.md) | ✅ | ✅ | 视频缺失态重新导入空操作没反应 |
| [BUG-804](bugs/BUG-804-shelf-continue-excludes-audiobook.md) | ✅ | ✅ | 书架继续阅读hero排除有声书永不更新 |
| [BUG-803](bugs/BUG-803-inline-gaiji-width.md) | ✅ | ✅ | 词典行内外字图标撑开相邻链接 |
| [BUG-802](bugs/BUG-802-popup-copy-search-selection.md) | ✅ | ✅ | 查词弹窗选中后复制/搜索无效 |
| [BUG-801](bugs/BUG-801-android-native-subtitleview-duplicate.md) | ✅ | ✅ | 安卓视频原生SubtitleView与可点浮层字幕重复(控制条显示时上下两条) |
| [BUG-800](bugs/BUG-800-subtitle-group-element-reuse-flicker.md) | ✅ | ✅ | 双语字幕重叠进出场时在屏字幕元素被跨 cue 复用导致闪烁 |
| [BUG-799](bugs/BUG-799-ass-blur-border-only.md) | ✅ | ✅ | ASS `\blur` 有描边时整字被糊成一团（应只糊描边、留锐利字面） |
| [BUG-798](bugs/BUG-798-exotic-audio-layout-silence.md) | ✅ | ✅ | 特殊多声道音频布局(6.1 FLC)无声 |
| [BUG-797](bugs/BUG-797-sentence-context-dialog-behind-popup.md) | ✅ | ✅ | 制卡「选择句子上下文」原生对话框被查词弹窗盖住（层级不对） |
| [BUG-796](bugs/BUG-796-video-seek-gap-subtitle-linger.md) | ✅ | ✅ | 视频普通 seek（±秒键）跳到无字幕段后旧字幕不消失 |
| [BUG-795](bugs/BUG-795-subtitle-list-empty-hint.md) | ✅ | ✅ | 字幕列表收藏/已选档结果为空误显示未加载字幕 |
| [BUG-793](bugs/BUG-793-video-import-no-refresh.md) | ✅ | ✅ | 视频导入后库页不自动刷新(外部打开等路径) |
| [BUG-792](bugs/BUG-792-subtitle-list-hover-popover-close.md) | ✅ | ✅ | 悬停底栏音量/倍速图标误关 push-aside 字幕列表 |
| [BUG-791](bugs/BUG-791-popup-empty-reading-split.md) | ✅ | ✅ | 查词弹窗同词因空读音拆成两张卡 |
| [BUG-790](bugs/BUG-790-video-collection-count-remote.md) | ✅ | ✅ | 视频合集行计数只数本地成员导致全云端合集显示0集 |
| [BUG-789](bugs/BUG-789-reader-chrome-inset-stale-pagination-metrics.md) | ✅ | ✅ | 底栏 inset 后分页终点过期导致章尾不可读 |
| [BUG-788](bugs/BUG-788-fractional-page-boundary-premature-limit.md) | ✅ | ✅ | 亚像素页距在第31页误判边界提前停翻 |
| [BUG-787](bugs/BUG-787-vertical-pagination-drift-recurrence.md) | ✅ | ✅ | 竖排累计漂移探针取整假阳性（当前 develop 未复现） |
| [BUG-786](bugs/BUG-786-md3-macos-double-shell.md) | ✅ | ✅ | macOS 自动/MD3 仍套原生侧栏形成双壳 |
| [BUG-785](bugs/BUG-785-lyrics-mode-persist-reentry.md) | ✅ | ✅ | 重新进入书籍不再是歌词模式（歌词模式跨会话不恢复） |
| [BUG-784](bugs/BUG-784-lyrics-follow-scroll-window-noop.md) | ✅ | ✅ | 歌词模式音频跟随「高亮变但不滚动」（window.scrollBy 空转，Windows/桌面复现） |
| [BUG-783](bugs/BUG-783-youtube-timedtext-format3.md) | ✅ | ✅ | YouTube 字幕失效: androidVr 返回 timedtext format3 <p t d> 而解析器只认 srv1 <text> |
| [BUG-782](bugs/BUG-782-reader-sheet-exit-bypasses-popscope.md) | ✅ | ✅ | 快捷面板退出按钮直接pop绕过PopScope致hero不更新且不触发同步 |
| [BUG-781](bugs/BUG-781-collection-member-menu-ui-scale-offset.md) | ✅ | ✅ | 合集详情页成员右键菜单未按界面缩放换算坐标错位 |
| [BUG-780](bugs/BUG-780-backup-keep-settings-local-audio-wipe.md) | ✅ | ✅ | 覆盖整库保留设置冲掉本地音频注册 |
| [BUG-779](bugs/BUG-779-local-audio-import-invalid-file.md) | ✅ | ✅ | 本地音频源导入无效文件假成功 |
| [BUG-778](bugs/BUG-778-collection-detail-drag-ui-scale-offset.md) | ✅ | ✅ | 合集详情页拖拽排序不吃界面大小缩放拖动位置错位 |
| [BUG-777](bugs/BUG-777-shelf-continue-hero-imported-order.md) | ✅ | ✅ | 继续阅读hero与书架最近阅读按导入序选书而非最近阅读序 |
| [BUG-776](bugs/BUG-776-sentence-context-native-dialog.md) | ✅ | ✅ | 制卡「选择句子上下文」应为 app 原生顶层对话框（不是画在查词弹窗内） |
| [BUG-775](bugs/BUG-775-ext-expression-scroll-scrollbar.md) | ✅ | ✅ | 扩展弹窗词头旁多出迷你滚动条：标准scrollbar-color继承使::-webkit-scrollbar隐藏失效 |
| [BUG-774](bugs/BUG-774-mine-button-global-lookup.md) | ✅ | ✅ | 剪贴板/选中查词缺少制卡按钮 |
| [BUG-773](bugs/BUG-773-clipboard-sentence-hit-offset.md) | ✅ | ✅ | 剪贴板面板句子横幅整词高亮左移吞句首标点 |
| [BUG-772](bugs/BUG-772-video-startup-freeze.md) | ✅ | ✅ | 快速进出视频后 Windows 启动冻死在 loading |
| [BUG-771](bugs/BUG-771-lyrics-reload-flicker-first-cue.md) | ✅ | ✅ | 歌词模式进入后一直闪烁 + 高亮恒第一句（不是正在听的那句） |
| [BUG-770](bugs/BUG-770-ext-popup-covers-word.md) | ✅ | ✅ | 网页扩展 Shift 查词弹窗遮住被查词 |
| [BUG-769](bugs/BUG-769-nf-postmessage-file-origin.md) | ✅ | ✅ | Netflix字幕面板file://下postMessage因opaque origin报错致列表空 |
| [BUG-768](bugs/BUG-768-clipboard-panel-btn-invisible.md) | ✅ | ✅ | 剪贴板面板图钉/关闭按钮暗背景不可见 |
| [BUG-767](bugs/BUG-767-reader-mdx-crossref-link.md) | ✅ | ✅ | MDX词典类义语交叉引用链接点击后面板空白 |
| [BUG-766](bugs/BUG-766-video-batch-book-counter.md) | ✅ | ✅ | 视频页批量删除/打标签文案误用「本书」量詞 |
| [BUG-765](bugs/BUG-765-reader-selection-handles-cannot-drag.md) | ✅ | ✅ | 阅读器移动端自绘选区两端手柄拖不动 |
| [BUG-764](bugs/BUG-764-scm-cross-paragraph-no-next.md) | ✅ | ✅ | 制卡「后加一句/前退一句」跨段落无反应（不支持跨 `<p>`） |
| [BUG-763](bugs/BUG-763-scm-modal-clipped.md) | ✅ | ✅ | 制卡「选择句子上下文」模态显示不全（预览被按钮区遮挡） |
| [BUG-762](bugs/BUG-762-popup-native-selection-freeze.md) | ✅ | ✅ | 词典弹窗长按释义弹原生选择菜单后卡住 |
| [BUG-759](bugs/BUG-759-anime4k-shader-noop.md) | ✅ | ✅ | Anime4K 着色器开了跟没开一样（glsl-shaders-append 非法 property 空下发） |
| [BUG-758](bugs/BUG-758-local-video-card-right-click.md) | ✅ | ✅ | 本地视频卡不支持右键弹菜单 |
| [BUG-757](bugs/BUG-757-lyrics-audio-follow-snap.md) | ✅ | ✅ | 歌词模式音频跟随失效（followAudio 门控 + snap 回中不生效） |
| [BUG-756](bugs/BUG-756-lyrics-input-no-chrome-no-esc.md) | ✅ | ✅ | 歌词模式唤不出隐藏底栏 + esc 退不出 |
| [BUG-755](bugs/BUG-755-interconnect-token-label-clipped.md) | ✅ | ✅ | 互联对端访问令牌浮动标签上半截被折叠区裁剪 |
| [BUG-754](bugs/BUG-754-clipboard-transient-banner-dup.md) | ✅ | ✅ | 剪贴板面板释义子查词瞬态窗顶部重复贴剪贴板整句横幅 |
| [BUG-753](bugs/BUG-753-header-pill-crushes-title.md) | ✅ | ✅ | 页头标签药丸按本地宽降级失败·挤压书架标题重叠 |
| [BUG-752](bugs/BUG-752-ext-content-css-reset-specificity.md) | ✅ | ✅ | 扩展查词弹窗与app内完全不一样：content.css生成器把通用reset抬到ID特异性压死低特异性margin/padding |
| [BUG-751](bugs/BUG-751-panel-header-buttons-washed-out.md) | ✅ | ✅ | 剪贴板半透明面板顶部按钮(制卡/音频/收藏)几乎不可见 |
| [BUG-750](bugs/BUG-750-remote-tab-reload.md) | ✅ | ✅ | 远端视频/书切 tab 每次重新加载（顶层 tab 无保活） |
| [BUG-749](bugs/BUG-749-lookup-window-floor-region-eats-clicks.md) | ✅ | ✅ | app外查词覆盖窗铺满工作区吞掉下一次点击 |
| [BUG-748](bugs/BUG-748-vn-blank-tap-advance-vertical.md) | ✅ | ✅ | VN居中竖排布局下点击空白翻页永不触发(caret clamp到文字) |
| [BUG-747](bugs/BUG-747-desktop-restart-button-only-exits.md) | ✅ | ✅ | 桌面导入后点立即重启只退出不重启 |
| [BUG-746](bugs/BUG-746-overwrite-import-rename-access-denied.md) | ✅ | ✅ | 覆盖导入书籍树换名Windows拒绝访问导致整个导入失败 |
| [BUG-745](bugs/BUG-745-merge-import-deleted-book-empty-orphan.md) | ✅ | ✅ | 合并导入让已删书变空书籍(srt行不认书墓碑被复活) |
| [BUG-744](bugs/BUG-744-merge-import-audio-sources-lost.md) | ✅ | ✅ | 合并导入不恢复音频来源(音频源配置/本地音频库被当设备设置丢弃) |
| [BUG-743](bugs/BUG-743-dual-subtitle-bounce-and-large-display-overlap.md) | ✅ | ✅ | 双轨字幕来回弹跳 + 大屏底部双语塌陷重叠 |
| [BUG-742](bugs/BUG-742-subtitle-blur-weak.md) | ✅ | ✅ | 视频听力沉浸字幕模糊度不够(固定8px不随字号缩放) |
| [BUG-741](bugs/BUG-741-transient-lookup-window-owned-pulls-main-foreground.md) | ✅ | ✅ | 悬浮字幕点词瞬态查词窗owned·Z序连带把主窗拉前台 |
| [BUG-740](bugs/BUG-740-overlay-window-dead-handle-no-recreate.md) | ✅ | ✅ | 覆盖窗HWND被外部销毁后悬垂hwnd_不重建·第二个弹窗出不来 |
| [BUG-739](bugs/BUG-739-video-volume-device-switch.md) | ✅ | ✅ | 反复切换音频输出设备后视频音量逐步变小甚至静音 |
| [BUG-738](bugs/BUG-738-mine-icon-charset-mojibake.md) | ✅ | ✅ | 手机制卡后制卡按钮图标乱码 âœ (UTF-8 编码丢失/file:// opaque origin 外链脚本回退 1252) |
| [BUG-737](bugs/BUG-737-selfclosing-anchor-blocks-lookup.md) | ✅ | ✅ | 自闭合a锚点被HTML解析成未闭合a包裹正文导致点字查词被链接守卫拒绝 |
| [BUG-736](bugs/BUG-736-extension-popup-theme-vars.md) | ✅ | ✅ | 浏览器扩展查词弹窗主题与 app 不一致(漏发4个CSS变量) |
| [BUG-735](bugs/BUG-735-shelf-add-button-size.md) | ✅ | ✅ | 书架添加按钮尺寸位置与其它头部按钮不一致 |
| [BUG-734](bugs/BUG-734-stats-mobile-text-clip.md) | ✅ | ✅ | 手机统计页文字被省略号裁切显示不全 |
| [BUG-733](bugs/BUG-733-popup-glossary-ruby-element-base-overlap.md) | ✅ | ✅ | 词典弹窗释义正文元素基字 ruby 注音塌到基字上 |
| [BUG-732](bugs/BUG-732-ext-page-scroll.md) | ✅ | ✅ | 扩展影响普通网页滚动速度 |
| [BUG-731](bugs/BUG-731-backup-font-count-inflated.md) | ✅ | ✅ | 备份导出自定义字体计数虚高(2个显示7个) |
| [BUG-730](bugs/BUG-730-clipboard-mine-sentence.md) | ✅ | ✅ | 剪贴板/全局查词制卡句子字段恒空（未接剪贴板文本） |
| [BUG-729](bugs/BUG-729-simple-dict-inflected-lookup.md) | ✅ | ✅ | MDX/StarDict/DSL 等 simple 词典屈折形查词命中丢失 |
| [BUG-728](bugs/BUG-728-shelf-audiobook-progress.md) | ✅ | ✅ | 书架有声书进度条听书时不更新 |
| [BUG-727](bugs/BUG-727-mdx-encrypted-keyinfo.md) | ✅ | ✅ | MDX Encrypted=2 词典导入失败 empty key block info |
| [BUG-726](bugs/BUG-726-ext-unpacked-copy-never-refreshed.md) | ✅ | ✅ | 浏览器扩展已解压副本永不随app升级刷新导致弹窗停留旧版 |
| [BUG-725](bugs/BUG-725-interconnect-testconn-button-in-server-mode.md) | ✅ | ✅ | 互联服务端模式仍显示测试连接按钮 |
| [BUG-724](bugs/BUG-724-audiobook-image-contained-anchor.md) | ✅ | ✅ | 有声书正文中间插图:当前句cue锚点是含图容器时compareDocumentPosition只判PRECEDING位漏检导致不暂停不去遮罩 |
| [BUG-722](bugs/BUG-722-popup-multibase-ruby-furigana-overlap.md) | ✅ | ✅ | 词典弹窗多基字词逐字振假名完全重叠(勝負/将棋) |
| [BUG-721](bugs/BUG-721-clipboard-panel-close-drops-lookups.md) | ✅ | ✅ | 剪贴板面板关闭后被永久暂停：第二个词出不来 |
| [BUG-720](bugs/BUG-720-sasayaki-lookup-ruby-lane-misalign.md) | ✅ | ✅ | 有声书/查词注音高亮 narrow-lane 错位 |
| [BUG-719](bugs/BUG-719-fontcache-mtime-roundtrip.md) | ✅ | ✅ | 词典字体缓存测试在 Linux CI 挂：setLastModified 亚秒 round-trip 丢精度 |
| [BUG-718](bugs/BUG-718-vn-restore-charoffset-cloak.md) | ✅ | ✅ | VN模式按字符偏移恢复时FOUC遮罩未移除致整页空白 |
| [BUG-717](bugs/BUG-717-lookup-latency-half-second.md) | ✅ | ✅ | 查词全链路延迟半秒级 |
| [BUG-716](bugs/BUG-716-bilingual-bottom-marginv-overlap.md) | ✅ | ✅ | 双语底部对白 MarginV 塌陷重叠 |
| [BUG-715](bugs/BUG-715-nested-popup-searching-placeholder-zorder.md) | ✅ | ✅ | 嵌套查词子弹窗渲染前显示在父弹窗下方图层(视频/首页/悬浮歌词) |
| [BUG-714](bugs/BUG-714-interconnect-live-book-push-500.md) | ✅ | ✅ | 互联 live 书籍推送全部 HTTP 500(host 未接线 importBookFromFile) |
| [BUG-713](bugs/BUG-713-clip-highlight-fps-quantization-lag.md) | ✅ | ✅ | 有声书导出片段逐句高亮系统性滞后=12fps帧量化 |
| [BUG-712](bugs/BUG-712-popup-js-error-silent.md) | ✅ | ✅ | 查词弹窗 JS 渲染报错静默、错误日志为空 |
| [BUG-711](bugs/BUG-711-nav-jump-rtc-verified-not-reproducible.md) | ✅ | ✅ | 导航跳转落章首 TODO-1308 复诉在 develop 无法复现（已被 BUG-696 根治） |
| [BUG-710](bugs/BUG-710-font-relocate-pjoin-platform.md) | ✅ | ✅ | 字体路径自愈测试硬编码Windows分隔符在Linux CI挂(Release APK阻断) |
| [BUG-709](bugs/BUG-709-global-lookup-shadow-black-halo.md) | ✅ | ✅ | 全局查词覆盖窗圆角外黑边(非分层WebView2下box-shadow成黑晕) |
| [BUG-708](bugs/BUG-708-interconnect-repair-blocked-by-lingering-pin-dialog.md) | ✅ | ✅ | 公网PIN配对取消后重新配对被host常驻PIN弹窗挡成拒绝 |
| [BUG-707](bugs/BUG-707-selection-capture-clipboard-echo.md) | ✅ | ✅ | 全局查词抓选区的剪贴板回声泄漏进剪贴板查词管线 |
| [BUG-706](bugs/BUG-706-lookup-popup-blank.md) | ✅ | ✅ | 查词弹窗全空白: __hibikiRoot 函数名与 window.__hibikiRoot marker 冲突 |
| [BUG-705](bugs/BUG-705-font-catalog-stale-path.md) | ✅ | ✅ | 字体库字体丢失：数据根迁移/备份恢复后 font_catalog 路径失联 |
| [BUG-704](bugs/BUG-704-min-window-dialog-overflow.md) | ✅ | ✅ | 最小窗高(TODO-1377 480px)下弹窗底部 RenderFlex 溢出 |
| [BUG-703](bugs/BUG-703-mine-cover-case-insensitive.md) | ✅ | ✅ | 手机(Android)书籍阅读制卡缺封面(制卡与书架对封面路径大小写解析不对称) |
| [BUG-702](bugs/BUG-702-netflix-maturity-overlay.md) | ✅ | ✅ | 网飞制卡时剧集开头的年龄分级 overlay 被录进卡片截图/gif（TODO-1391） |
| [BUG-701](bugs/BUG-701-touchpad-wheel-subpixel.md) | ✅ | ✅ | 查词弹窗触控板滚轮亚像素步进丢帧（时好时坏） |
| [BUG-700](bugs/BUG-700-desktop-clipboard-breakpoint.md) | ✅ | ✅ | 桌面剪贴板自动查词跨窗口尺寸断点后失效 |
| [BUG-699](bugs/BUG-699-ghost-remote-book.md) | ✅ | ✅ | WebDAV-only 用户首屏闪现无内容的幽灵远端书 |
| [BUG-698](bugs/BUG-698-dual-subtitle-slot-snap.md) | ✅ | ✅ | 两条字幕同显时字幕盒随活动集增减跳动（组内堆叠槽位不稳定） |
| [BUG-697](bugs/BUG-697-fullscreen-gamepad-dead.md) | ✅ | ✅ | 视频全屏路由内手柄仅B返回可用（A/D-pad静默no-op） |
| [BUG-696](bugs/BUG-696-nav-jump-lands-chapter-start.md) | ✅ | ✅ | 导航跳转落章节开头而非目标文字 |
| [BUG-695](bugs/BUG-695-vertical-ruby-rtc-inline.md) | ✅ | ✅ | 竖排rtc形态振假名内联占字符格挤开基字 |
| [BUG-694](bugs/BUG-694-logpanel-context-menu-crash.md) | ✅ | ✅ | 日志面板选中文本弹右键菜单崩溃（选区端点空断言） |
| [BUG-693](bugs/BUG-693-overlay-webview-process-failed-selfheal.md) | ✅ | ✅ | 悬浮字幕点词覆盖窗死亡后永久没反应：overlay WebView2 无 ProcessFailed 自愈 |
| [BUG-692](bugs/BUG-692-popup-dictionary-hidden-warm-webview-blocks-touch.md) | ✅ | ✅ | 安卓app外查词弹窗上下滑不动点击无反应（隐藏热槽屏内截触摸） |
| [BUG-691](bugs/BUG-691-mine-icon-tofu-android.md) | ✅ | ✅ | 手机制完卡后制卡图标✓乱码/豆腐（Android WebView 缺符号字体） |
| [BUG-690](bugs/BUG-690-sasayaki-active-lineheight-shift.md) | ✅ | ✅ | 竖排跟随句高亮激活时整段列平移（active 态 line-height:1 改写盒模型） |
| [BUG-689](bugs/BUG-689-global-lookup-root-offwork-clip.md) | ✅ | ✅ | app外查词根卡靠屏右下生成在工作区外被裁 |
| [BUG-688](bugs/BUG-688-ext-popup-theme-mismatch.md) | ✅ | ✅ | 浏览器扩展查词弹窗主题分裂：data-theme跟宿主页/--md-*跟app且漏--text-color/--background-color |
| [BUG-687](bugs/BUG-687-longpress-arrow-sentence.md) | ✅ | ✅ | 长按左右键无法连续切句/连续翻页 |
| [BUG-686](bugs/BUG-686-interconnect-book-progress-shelf-stale.md) | ✅ | ✅ | 互联同步书籍进度后书架不刷新(收端显示旧进度·观感=书籍没同步·有声书resume现读故正常) |
| [BUG-685](bugs/BUG-685-netflix-seek-in-then-out-skip.md) | ✅ | ✅ | 网飞批量制卡 seek 过去马上跳走没录制（seek-in-then-out） |
| [BUG-684](bugs/BUG-684-multi-subtitle-full.md) | ✅ | ✅ | 视频多字幕降级:同锚点MarginV裹挟+副字幕硬拽顶部 |
| [BUG-683](bugs/BUG-683-first-card-taller.md) | ✅ | ✅ | 查词弹窗首个词典卡片比其他卡片高 |
| [BUG-682](bugs/BUG-682-audio-image-mask-not-revealed.md) | ✅ | ✅ | 有声书音频跨过图片不去掉防剧透遮罩(未持久·懒图漏揭) |
| [BUG-681](bugs/BUG-681-netflix-clip-audio-truncation.md) | ✅ | ✅ | Netflix 制卡句子音频尾段被截断（录制在字幕清空即停，无尾部余量） |
| [BUG-680](bugs/BUG-680-bookshelf-progress-old-build.md) | ✅ | ✅ | 书架书籍进度「还是没有」——复诉根因=旧包(debug.6783)，BUG-659 修复已在 develop(TODO-1346) |
| [BUG-679](bugs/BUG-679-column-image-squish.md) | ✅ | ✅ | 分页多列图片挤压/溢出盖住相邻列正文（TODO-1285 图片复诉） |
| [BUG-678](bugs/BUG-678-youtube-stream-replay-ua.md) | ✅ | ✅ | YouTube 分离流回放 UA 残缺致 googlevideo tarpit 超时打不开 |
| [BUG-677](bugs/BUG-677-subtitle-import-system-picker.md) | ✅ | ✅ | 导入选字幕文件的选择器变了 回退系统文件选择器 (board 1360) |
| [BUG-676](bugs/BUG-676-netflix-mine-missing-video-name.md) | ✅ | ✅ | 网飞制卡缺少视频名（documentTitle） |
| [BUG-675](bugs/BUG-675-netflix-batch-mine-silent-skip.md) | ✅ | ✅ | 网飞批量制卡有概率跳过某几张卡 |
| [BUG-674](bugs/BUG-674-netflix-next-episode-hide.md) | ✅ | ✅ | 网飞剧末下一集按钮无法隐藏 |
| [BUG-673](bugs/BUG-673-headword-ltr-rtl-flip.md) | ✅ | ✅ | 查词卡 headword 在 RTL UI 语言下被甩到最右 |
| [BUG-672](bugs/BUG-672-video-subtitle-track-live-secondary.md) | ✅ | ✅ | 视频字幕轨切换不即时+副字幕跳到另一个窗口 |
| [BUG-671](bugs/BUG-671-sparse-cover-prev-landing.md) | ✅ | ✅ | 文字少+图片封面章往前翻仍落章首（BUG-661 续） |
| [BUG-670](bugs/BUG-670-parent-shift-deep-cascade.md) | ✅ | ✅ | app 外查词深层级联父弹窗残留 1 帧位移 |
| [BUG-669](bugs/BUG-669-reorder-mode-group-frame-remove.md) | ✅ | ✅ | 编辑排序模式：合集分组框看不见、减号删除后书籍消失、减号遮挡类型徽章 |
| [BUG-668](bugs/BUG-668-reimport-book-title-not-refreshing.md) | ✅ | ✅ | 重导入书选文件后书名不刷新 |
| [BUG-667](bugs/BUG-667-delete-fail-diag.md) | ✅ | ✅ | 删除书籍失败无原因+磁盘清理异常翻转已提交删除 |
| [BUG-666](bugs/BUG-666-vertical-ruby-position-flip.md) | ✅ | ✅ | 竖排振假名翻到基字左侧+高亮带错位(阅读器未拥有 ruby-position) |
| [BUG-665](bugs/BUG-665-anki-mine-connect-timeout.md) | ✅ | ✅ | 远端制卡查重挂满 10s 超时（AnkiConnect 不可达/无响应，缺连接建立超时） |
| [BUG-664](bugs/BUG-664-pitch-number-float-niratan.md) | ✅ | ✅ | 查词卡音高数字浮动/读音位置不如 Niratan 整齐 |
| [BUG-663](bugs/BUG-663-peer-device-name-localhost.md) | ✅ | ✅ | 互联已配对设备名显示 localhost 而非真实设备名 |
| [BUG-662](bugs/BUG-662-clipboard-focus-steal.md) | ✅ | ✅ | 桌面剪贴板变化把 Hibiki 拉到前台/抢焦点打断用户 |
| [BUG-661](bugs/BUG-661-prev-chapter-landing.md) | ✅ | ✅ | 从目录往前翻落到封面而非封面章节最后部分（图片章章末落点塌缩） |
| [BUG-660](bugs/BUG-660-sentence-context-dup.md) | ✅ | ✅ | 视频制卡例句上下文疑似重复两遍(develop已单句·验旧包/残留队列) |
| [BUG-659](bugs/BUG-659-progress-lost.md) | ✅ | ✅ | 书架/视频进度「好像没了」——非数据丢失，显示短板已修（TODO-1346） |
| [BUG-658](bugs/BUG-658-book-import-notfound.md) | ✅ | ✅ | 特殊字符标题EPUB导入后打不开/删不掉(bookKey含%XX被标识符round-trip解码) |
| [BUG-657](bugs/BUG-657-settings-autoupdate-dict-overlap.md) | ✅ | ✅ | 词典管理页自动更新卡与词典列表粘连 |
| [BUG-656](bugs/BUG-656-merge-consecutive-images.md) | ✅ | ✅ | 图片合并两张连续图只有最后一张合并进章节 |
| [BUG-655](bugs/BUG-655-mine-icon-garble.md) | ✅ | ✅ | 制卡后查词弹窗制卡图标(✓↩)变乱码 |
| [BUG-654](bugs/BUG-654-reorder-frame-drag.md) | ✅ | ✅ | 编辑排序合集分组框看不见 + 手机缩放态拖动误滚(TODO-947) |
| [BUG-653](bugs/BUG-653-cloud-spill-multiple.md) | ✅ | ✅ | 云盘 per-book 文件溢出根目录并累积多份（TODO-1340，BUG-619 复报） |
| [BUG-652](bugs/BUG-652-page-edge-leak-v2.md) | ✅ | ✅ | 分页阅读器翻页看到上下页内容(相邻页泄露)复诉·真机WebView2实测已修 |
| [BUG-651](bugs/BUG-651-dual-subtitle-position.md) | ✅ | ✅ | 双字幕同显但两条挤在同一位置来回变+样式没按各自轨道 |
| [BUG-650](bugs/BUG-650-sync-incomplete-discard.md) | ✅ | ✅ | 同步未完成被中断仍误记冷却时间戳·压制下次启动重试（应丢弃中间态并按时机重试） |
| [BUG-649](bugs/BUG-649-ios-lyrics-mode-load-race.md) | ✅ | ✅ | iOS 歌词模式进入时旧页面 onLoadStop 误初始化 |
| [BUG-648](bugs/BUG-648-ios-lyrics-mode-huge-html.md) | ✅ | ✅ | iOS 歌词模式整本字幕 HTML 导致打不开 |
| [BUG-647](bugs/BUG-647-ios-profile-promotion-disabled.md) | ✅ | ✅ | iOS Profile/Release 未启用高刷新率 |
| [BUG-646](bugs/BUG-646-ios-lyrics-mode-reopen-timeout.md) | ✅ | ✅ | iOS 重开书籍恢复歌词模式导致内容超时白屏 |
| [BUG-645](bugs/BUG-645-ios-ankimobile-media-url-404.md) | ✅ | ✅ | iOS AnkiMobile 制卡本地媒体 URL 404 |
| [BUG-644](bugs/BUG-644-ios-audiobook-card-sentence-audio-aac.md) | ✅ | ✅ | iOS 有声书制卡句音频仍以 .aac localhost URL 入卡 |
| [BUG-643](bugs/BUG-643-reader-ruby-highlight-wide.md) | ✅ | ✅ | 阅读器竖排 ruby 有声书高亮条包含振假名导致变宽 |
| [BUG-642](bugs/BUG-642-ios27-vsync-startup-crash.md) | ✅ | ✅ | iOS 27 真机启动在 Flutter VSyncClient 崩溃 |
| [BUG-641](bugs/BUG-641-ios-audiobook-silent.md) | ✅ | ✅ | iOS 有声书播放没声音 |
| [BUG-640](bugs/BUG-640-ankimobile-svg-cache-hash.md) | ✅ | ✅ | iOS/Anki 制卡外字 SVG 偶发读不到（词典媒体缓存名使用 String.hashCode） |
| [BUG-639](bugs/BUG-639-url-drag-import.md) | ✅ | ✅ | 拖动链接(URL)进桌面窗口直接添加为视频（TODO-1306，feature） |
| [BUG-638](bugs/BUG-638-popup-close-latch.md) | ✅ | ✅ | 查词弹窗首次查词后关不掉(warm复用_isClosing闭锁永不复位) |
| [BUG-637](bugs/BUG-637-interconnect-token-display.md) | ✅ | ✅ | 互联访问令牌两端显示不一致令用户困惑 |
| [BUG-636](bugs/BUG-636-popup-expand-icon.md) | ✅ | ✅ | 查词弹窗词典分组展开/收起图标渲染不出来 |
| [BUG-635](bugs/BUG-635-mining-marker-revert.md) | ✅ | ✅ | 查词弹窗制卡标记还原为 ✓✓↩ 文本标记 |
| [BUG-634](bugs/BUG-634-page-columns-noop.md) | ✅ | ✅ | 阅读器每页列数(pageColumns)不生效 |
| [BUG-633](bugs/BUG-633-floating-lyric-tap-slop.md) | ✅ | ✅ | 悬浮字幕点击文字没反应的更深根因：tap/drag 阈值低于平台 touch slop |
| [BUG-632](bugs/BUG-632-netflix-record-wait-buffer.md) | ✅ | ✅ | 网飞制卡录制时长不准（未等缓冲就绪即开录·录进 stall 冻结帧） |
| [BUG-631](bugs/BUG-631-extension-popup-word-audio-remote-source.md) | ✅ | ✅ | 扩展/远端查词弹窗无单词音频（server 只查本地库漏配置的远程源） |
| [BUG-630](bugs/BUG-630-netflix-mine-issue.md) | ✅ | ✅ | 网飞制卡有问题（未复现·待用户日志） |
| [BUG-629](bugs/BUG-629-youtube-subtitle-vanish.md) | ✅ | ✅ | YouTube 字幕快加载后整个消失（回归） |
| [BUG-628](bugs/BUG-628-ass-outline-width-scale.md) | ✅ | ✅ | 外挂ASS描边宽未随PlayResY缩放（尊重自带样式仍不够忠实） |
| [BUG-627](bugs/BUG-627-m3u8-playlist-dedup-identity.md) | ✅ | ✅ | m3u8 播放列表来源库重复扫描不去重、封面缺失（判重键错用首集易变路径） |
| [BUG-626](bugs/BUG-626-merge-image-toc-lost.md) | ✅ | ✅ | 图片合并后章节列表消失 |
| [BUG-625](bugs/BUG-625-theme-swatch-full-preview.md) | ✅ | ✅ | 未选中主题色卡空白·预览画布塌成0x0 |
| [BUG-624](bugs/BUG-624-longpress-text-selection.md) | ✅ | ✅ | 手机长按丢了文本区间选择(复制)·回归 |
| [BUG-623](bugs/BUG-623-subtitle-timing-entry.md) | ✅ | ✅ | 字幕调轴波形对轴入口在弱设备被隐藏（懒加载化后已改为常驻可见） |
| [BUG-622](bugs/BUG-622-card-image-compat.md) | ✅ | ✅ | 老 {book-cover} 模板视频制卡也产 GIF（向后兼容超集，无需手改） |
| [BUG-621](bugs/BUG-621-extension-popup-parity.md) | ✅ | ✅ | 浏览器扩展查词弹窗与 app 内不一致（丑/按钮位置不同） |
| [BUG-620](bugs/BUG-620-sync-autodownload-decouple.md) | ✅ | ✅ | 同步误把远端独有书自动灌书架(syncAudioBookFiles 触发 TODO-873 自动下书) |
| [BUG-619](bugs/BUG-619-cloud-folder-spill.md) | ✅ | ✅ | 云盘进度文件溢出到父目录 |
| [BUG-618](bugs/BUG-618-interconnect-token-mismatch-confusion.md) | 🚧 | 🚧 | 互联访问令牌与桌面端不一致（per-peer token·非 bug 待确认） |
| [BUG-617](bugs/BUG-617-interconnect-wan-pin-vanishes.md) | ✅ | ✅ | 公网配对 host 点允许即关窗抹掉 PIN·client 还没输就看不到 |
| [BUG-616](bugs/BUG-616-interconnect-test-connection-tls.md) | ✅ | ✅ | 互联测试连接对已配对 https host 恒失败（漏传钉扎指纹） |
| [BUG-615](bugs/BUG-615-nav-double-jump-first-chapter-only.md) | ✅ | ✅ | 导航跨章跳转首次只到章节需跳两次（TODO-1309 ②） |
| [BUG-614](bugs/BUG-614-multicue-overlap-secondary.md) | ✅ | ✅ | 重叠cue跳+副字幕并入overlay多层渲染重构（TODO-1312 方案A） |
| [BUG-613](bugs/BUG-613-data-migration-hang-folder-loss.md) | ✅ | ✅ | 改数据文件夹位置卡死+目标文件夹消失 |
| [BUG-612](bugs/BUG-612-cover-not-showing-6897.md) | ✅ | ✅ | 6897书籍封面检测到却不显示回归（TODO-1319） |
| [BUG-611](bugs/BUG-611-vertical-ruby-nav-misplace.md) | ✅ | ✅ | 竖排滚动导航后假名跑文字中间 |
| [BUG-610](bugs/BUG-610-settings-area-narrowed.md) | ✅ | ✅ | 设置部分区域宽度变窄回归 |
| [BUG-609](bugs/BUG-609-mobile-longpress-select.md) | ✅ | ✅ | 1279 coarse user-select:none禁了手机长按选中·补app选区手势 |
| [BUG-608](bugs/BUG-608-share-callback-error.md) | ✅ | ✅ | 分享图片PlatformException share-sheet未回调重入 |
| [BUG-607](bugs/BUG-607-pitch-reading-mined.md) | ✅ | ✅ | 词典音高片假名reading被拖选烤进制卡卡片 |
| [BUG-606](bugs/BUG-606-yt-slow-first-frame.md) | ✅ | ✅ | 油管首帧被字幕+title串行阻塞~28s |
| [BUG-605](bugs/BUG-605-selectgraphic-loadtoken-uaf.md) | ✅ | ✅ | 1295 minTrackCount await破BUG-344 loadToken守卫 |
| [BUG-604](bugs/BUG-604-ass-font-weight-shadow.md) | ✅ | ✅ | 外挂ASS字号字重阴影不尊重 |
| [BUG-603](bugs/BUG-603-netflix-mine-false-success.md) | ✅ | ✅ | 网飞制卡失败报成功+诊断不回传 |
| [BUG-602](bugs/BUG-602-yt-subtitle-not-in-track.md) | ✅ | ✅ | 油管字幕绕过远端字幕轨模型选不到 |
| [BUG-601](bugs/BUG-601-large-window-gpu-flicker.md) | ✅ | ✅ | 大窗集显呼出UI仍GPU100%闪烁 |
| [BUG-600](bugs/BUG-600-yt-inapp-mining-no-audio.md) | ✅ | ✅ | 油管应用内制卡音频源指向audio-only DASH致stall无音频gif连坐 |
| [BUG-599](bugs/BUG-599-video-stuck-loading.md) | ✅ | ✅ | 视频buffered已满仍卡加载态 |
| [BUG-598](bugs/BUG-598-floating-sub-tap-no-lookup.md) | ✅ | ✅ | 悬浮字幕点击文字不出查词窗(Android) |
| [BUG-597](bugs/BUG-597-android-video-black-texture.md) | ✅ | ✅ | 安卓视频解码正常但纹理合成黑屏 |
| [BUG-596](bugs/BUG-596-yt-stream-dedup-cover.md) | ✅ | ✅ | 油管流去重无videoId规范化+非YouTube流无封面 |
| [BUG-595](bugs/BUG-595-mobile-mining-no-cover.md) | ✅ | ✅ | 手机制卡回退路径漏coverHref致无书籍封面 |
| [BUG-594](bugs/BUG-594-chapter-jump-illustration-skip.md) | ✅ | ✅ | 章节翻页初始正确后异步跳过章首插图（TODO-1229 第 5–6 次复诉） |
| [BUG-593](bugs/BUG-593-netflix-card-subtitle-dup.md) | ✅ | ✅ | 网飞制卡卡片字幕重复两次+截取混入UI+少开头 |
| [BUG-592](bugs/BUG-592-interconnect-connect-fail.md) | ✅ | ✅ | 互联LAN token成功仍连失败+公网无pin |
| [BUG-591](bugs/BUG-591-external-sub-style.md) | ✅ | ✅ | 外挂ASS字幕自带颜色描边不生效 |
| [BUG-590](bugs/BUG-590-secondary-subtitle-race.md) | ✅ | ✅ | 副字幕轨就绪竞态致有时不显示 |
| [BUG-589](bugs/BUG-589-waveform-density.md) | ✅ | ✅ | 字幕对轴波形显示密度不利于辨句 |
| [BUG-588](bugs/BUG-588-stats-mobile-numbers.md) | ✅ | ✅ | 手机阅读统计页数字不可见 |
| [BUG-587](bugs/BUG-587-reader-restore-stale-charoffset.md) | ✅ | ✅ | 退出图1重进回图2·恢复位置错误 |
| [BUG-586](bugs/BUG-586-netflix-mine-queue-dup-sentence.md) | ✅ | ✅ | 网飞扩展制卡队列句子一模一样重复 |
| [BUG-585](bugs/BUG-585-ffmpeg-audio-138.md) | ✅ | ✅ | 制卡句子音频 ffmpeg exit -138（googlevideo connect 阶段网络超时） |
| [BUG-584](bugs/BUG-584-image-spoiler-reveal-persist.md) | ✅ | ✅ | 图片防剧透遮罩点击揭开后又恢复 |
| [BUG-583](bugs/BUG-583-global-lookup-flicker-residual.md) | ✅ | ✅ | app 外查词第一个弹窗出现/嵌套子弹窗打开或消失时父卡残留闪烁 + 子弹窗出现被裁一帧再跳进来 |
| [BUG-582](bugs/BUG-582-interconnect-audiobook-shown-as-plain-no-audio-sync.md) | ✅ | ✅ | 互联有声书显示成普通书且音频不同步 |
| [BUG-581](bugs/BUG-581-nonvideo-mine-no-cue.md) | ✅ | ✅ | 普通网页制卡误报没找到当前字幕 |
| [BUG-580](bugs/BUG-580-interconnect-audiobook-rename.md) | ✅ | ✅ | 互联下载有声书 EPUB 落盘 rename 失败中止导入 |
| [BUG-579](bugs/BUG-579-youtube-external-audio-silent-until-seek.md) | ✅ | ✅ | YouTube 分离流初始无声，跳转后才有声（audio-only 音轨在 play 之后才外挂） |
| [BUG-578](bugs/BUG-578-desktop-floating-lyric-global-lookup-blank.md) | ✅ | ✅ | 桌面悬浮字幕点词全局查词覆盖窗空白/不出现 |
| [BUG-577](bugs/BUG-577-ext-highlight-vanish.md) | ✅ | ✅ | 浏览器扩展查词高亮非常容易消失 |
| [BUG-576](bugs/BUG-576-lan-pair-pin-prompt.md) | ✅ | ✅ | LAN配对总弹PIN框但对方无PIN |
| [BUG-575](bugs/BUG-575-remote-audio-404-cooldown.md) | ✅ | ✅ | 可达远端发音源对缺词返回404被误冷却导致app外查词整段无音频 |
| [BUG-574](bugs/BUG-574-ext-shift-hover-lookup.md) | ✅ | ✅ | 浏览器扩展 Shift 悬停查词失效复诉 |
| [BUG-573](bugs/BUG-573-css-editor-row-width.md) | ✅ | ✅ | 阅读器布局子页「编辑书籍 CSS」入口条比上方配置项组宽·左右不对齐 |
| [BUG-572](bugs/BUG-572-app-init-infinite-loading-dataroot-hang.md) | ✅ | ✅ | App 偶发无限加载：自定义数据根掉线盘早期同步 IO 永不返回 |
| [BUG-571](bugs/BUG-571-respect-ass-style-reload.md) | ✅ | ✅ | 尊重字幕自带样式开关重开视频后失效 |
| [BUG-570](bugs/BUG-570-windows-msvcp140-crash-stale-redist.md) | ✅ | ✅ | Windows app crashes at launch (MSVCP140.dll c0000005) on machines with stale VC++ Redistributable |
| [BUG-569](bugs/BUG-569-tls-cover-not-pinned.md) | ✅ | ✅ | TLS 默认开后对端封面空白（Image.network 无法钉扎自签证书） |
| [BUG-568](bugs/BUG-568-chapter-jump-skips-first-page.md) | ✅ | ✅ | 竖排跳章落点错误(章界输入穿透+图片late-load冻结) |
| [BUG-567](bugs/BUG-567-nested-lookup-parent-flicker.md) | ✅ | ✅ | Windows app 外查词嵌套时父弹窗闪烁 |
| [BUG-566](bugs/BUG-566-mobile-seekbar-use-after-dispose.md) | ✅ | ✅ | 移动版进度条 onPointerMove/onPointerUp 拖动中控件销毁后崩溃 |
| [BUG-565](bugs/BUG-565-remote-book-download-rename-notempty.md) | ✅ | ✅ | 远端书下载改名到已存在书目录 ENOTEMPTY 失败 |
| [BUG-564](bugs/BUG-564-dataroot-migrate-moves-whole-documents.md) | ✅ | ✅ | Windows 数据根迁移整树搬移并删除用户整个 Documents（默认根） |
| [BUG-563](bugs/BUG-563-gameinput-dll-missing-startup-crash.md) | ✅ | ✅ | 无GameInput.dll的Windows机器启动即崩 |
| [BUG-562](bugs/BUG-562-ankimobile-background-media-download.md) | ✅ | ✅ | iOS AnkiMobile 视频句音频导入后仍保留 localhost URL |
| [BUG-561](bugs/BUG-561-ankimobile-media-url-plus-payload.md) | ✅ | ✅ | iOS AnkiMobile 制卡音频不播放且词典/详情字段出现加号和本地路径 |
| [BUG-560](bugs/BUG-560-xcode27-ios-deployment-target.md) | ✅ | ✅ | Xcode 27 真机编译失败：iOS deployment target 低于 15.0 |
| [BUG-559](bugs/BUG-559-ankimobile-local-media-fields.md) | ✅ | ✅ | iOS AnkiMobile 制卡本地音频图片未嵌入 |
| [BUG-558](bugs/BUG-558-ankimobile-query-plus-encoding.md) | ✅ | ✅ | iOS AnkiMobile 制卡字段空格显示成加号 |
| [BUG-557](bugs/BUG-557-interconnect-manual-url-scheme.md) | ✅ | ✅ | Hibiki互联手动地址提示HTTPS导致默认HTTP主机无法连接 |
| [BUG-556](bugs/BUG-556-ios-video-topbar-transient-inset.md) | ✅ | ✅ | iOS 视频顶部功能栏偶发位置不准 |
| [BUG-555](bugs/BUG-555-ios-video-controls-tap-anywhere.md) | ✅ | ✅ | iOS 视频画面中部点击无法唤出控制栏 |
| [BUG-554](bugs/BUG-554-ios-hoshidicts-release-export.md) | ✅ | ✅ | iOS release startup fails: hoshidicts_import symbol not found |
| [BUG-553](bugs/BUG-553-subtitle-tap-swallow-controls.md) | ✅ | ✅ | 字幕盒吞掉唤出视频控制条的点击 |
| [BUG-552](bugs/BUG-552-android-clip-export-anr-oom.md) | ✅ | ✅ | 安卓导出片段视频ANR/OOM崩溃 |
| [BUG-551](bugs/BUG-551-dict-result-webview-lower-half-blank.md) | ✅ | ✅ | in-app 查词结果区 WebView 下半屏空白(Windows WebView2/WGC 渲染完 idle 无 damage) |
| [BUG-550](bugs/BUG-550-ffmpeg-715-crash.md) | ✅ | ✅ | ffmpeg 7.1.5 本地构建二进制崩溃破坏视频制卡 |
| [BUG-549](bugs/BUG-549-glookup-overlay-env-conflict.md) | ✅ | ✅ | Windows app-external lookup shows no popup (overlay WebView2 env fails silently) |
| [BUG-548](bugs/BUG-548-update-staging-dir-leak.md) | ✅ | ✅ | Windows 更新 .staging 暂存根目录泄漏堆积 |
| [BUG-547](bugs/BUG-547-progress-frosted.md) | ✅ | ✅ | 悬浮阅读进度无背景看不清 |
| [BUG-546](bugs/BUG-546-theme-card-width.md) | ✅ | ✅ | 设置主题卡与下方配置项不等宽 |
| [BUG-545](bugs/BUG-545-windows-video-black-flash.md) | ✅ | ✅ | Windows 高显卡占用时视频黑屏闪烁 |
| [BUG-544](bugs/BUG-544-clip-context-menu-order.md) | ✅ | ✅ | 移动端导出片段右键菜单项垫底应前置 |
| [BUG-543](bugs/BUG-543-clip-png-decoder.md) | ✅ | ✅ | 有声书片段导出移动端合成失败 ffmpeg-kit min 变体缺 png decoder |
| [BUG-542](bugs/BUG-542-apple-prune-mapfile-bash32.md) | ✅ | ✅ | apple debug release prune 用 mapfile 在 macOS bash3.2 崩(command not found) |
| [BUG-541](bugs/BUG-541-pageheader-narrow-window-icon-clip.md) | ✅ | ✅ | 页头窄窗动作图标被裁切 |
| [BUG-540](bugs/BUG-540-update-404-rolling-prune-race.md) | ✅ | ✅ | 更新下载 404: rolling tag prune 竞态 |
| [BUG-539](bugs/BUG-539-sync-latin1-body.md) | ✅ | ✅ | live sync 日文书名上报 latin1 编码崩 |
| [BUG-538](bugs/BUG-538-mpv-sigmoid-upscaling-default-off.md) | ✅ | ✅ | mpv sigmoid upscaling default on (perf cost) |
| [BUG-537](bugs/BUG-537-windows-video-picture-flicker.md) | 🚧 | 🚧 | Windows video picture layer flickers (subtitle overlay stable) |
| [BUG-536](bugs/BUG-536-popup-longpress-select-too-slow.md) | ✅ | ✅ | 查词弹窗长按选中文字等待时间过长(500ms) |
| [BUG-535](bugs/BUG-535-android-video-noframe.md) | ✅ | ✅ | Android 视频无画面(vo=null/texture not-created) |
| [BUG-534](bugs/BUG-534-updater-stuck-connecting.md) | ✅ | ✅ | Update download stuck on connecting while traffic runs |
| [BUG-533](bugs/BUG-533-updater-installer-not-cleaned.md) | ✅ | ✅ | Windows update installer not deleted after successful install |
| [BUG-532](bugs/BUG-532-pref-null-roundtrip.md) | ✅ | ✅ | PrefCodec 清空 override round-trip 成字面 null |
| [BUG-531](bugs/BUG-531-ios-image-picker-usage-desc.md) | ✅ | ✅ | iOS 制卡取图缺 Info.plist 权限键硬崩 |
| [BUG-530](bugs/BUG-530-netflix-extension-wrong-server.md) | ✅ | ✅ | 网飞扩展查词/制卡断: 扩展指向 yomitan server(19633) 但端点只在 sync server |
| [BUG-529](bugs/BUG-529-ffmpeg-url-input-exists-guard.md) | ✅ | ✅ | 制卡 ffmpeg 抽取器 existsSync 守卫拦 http(s) 流 URL + 无网络韧性致 GIF 间歇失败 |
| [BUG-528](bugs/BUG-528-youtube-stream-403-caption-resolve.md) | ✅ | ✅ | 油管播放/制卡: 默认 client 流 URL 403 + 字幕接口空 body 炸掉整个 resolve + 防盗链 header 迟发致黑屏 |
| [BUG-527](bugs/BUG-527-macos-data-root-restart-sandbox-crash.md) | ✅ | ✅ | macOS 数据迁移后自动重启崩溃 |
| [BUG-526](bugs/BUG-526-dictionary-download-catalog-stale.md) | ✅ | ✅ | 推荐词典下载链接失效 |
| [BUG-525](bugs/BUG-525-settings-log-count-stale.md) | ✅ | ✅ | 清除日志后系统页计数不刷新 |
| [BUG-524](bugs/BUG-524-audiobook-exit-overlay-layout.md) | ✅ | ✅ | Audiobook退出快捷设置后红屏 |
| [BUG-523](bugs/BUG-523-lookup-window-white-empty.md) | ✅ | ✅ | 查词窗白色无内容 |
| [BUG-522](bugs/BUG-522-backup-export-null-save-success.md) | ✅ | ✅ | 备份导出未选择位置也提示成功 |
| [BUG-521](bugs/BUG-521-macos-file-picker-entitlements.md) | ✅ | ✅ | macOS 文件选择器不弹出 |
| [BUG-520](bugs/BUG-520-popup-div-inline-linebreak-regression.md) | ✅ | ✅ | 查词弹窗分行全坏+图标重合（BUG-478一刀切display:inline回归） |
| [BUG-519](bugs/BUG-519-shelf-srt-edit-title.md) | ✅ | ✅ | 书架编辑 SRT 书名不生效 + 长按无封面 |
| [BUG-518](bugs/BUG-518-global-lookup-hotkey-unregister.md) | ✅ | ✅ | Windows 应用外全局查词唤不出来（热键被全局 unregisterAll 误伤） |
| [BUG-517](bugs/BUG-517-updates-installer-not-recycled.md) | ✅ | ✅ | 更新安装包安装成功后未回收 |
| [BUG-516](bugs/BUG-516-vn-mode-mask-tiny-image.md) | ✅ | ✅ | VN模式常驻遮罩且图片极小 |
| [BUG-515](bugs/BUG-515-media-sources-rescan-scope.md) | ✅ | ✅ | 媒体来源重扫跨async读已销毁ProviderScope崩溃 |
| [BUG-514](bugs/BUG-514-error-log-noise.md) | ✅ | ✅ | 报错日志混入更新镜像失败与WGC取证噪声 |
| [BUG-513](bugs/BUG-513-cover-runtime-disappear.md) | ✅ | ✅ | 封面运行期探测竞态消失重启恢复 |
| [BUG-512](bugs/BUG-512-media-binding-missing-video.md) | ✅ | ✅ | TODO-1063 配置方案「媒体类型绑定」缺少 video 选项（视频毕业后未补齐） |
| [BUG-511](bugs/BUG-511-global-hotkey-config.md) | ✅ | ✅ | TODO-1066 app 外查词（桌面全局查词）的快捷键没办法设置 |
| [BUG-510](bugs/BUG-510-dict-autoupdate-gate.md) | ✅ | ✅ | TODO-1075 词典自动更新 isUpdatable gate 在 catalog 导入路径恒空档 |
| [BUG-509](bugs/BUG-509-floating-lyric-first-cue.md) | ✅ | ✅ | TODO-1065 悬浮字幕首句空窗 / 每句要等上一句播完才出现 |
| [BUG-508](bugs/BUG-508-desktop-overlay-nested-popup.md) | ✅ | ✅ | 桌面app外全局查词覆盖窗嵌套弹窗:缺关闭X/不能滑关/点父不关子/子弹窗闪烁/点第一层关全部 |
| [BUG-507](bugs/BUG-507-mobile-popup-washout.md) | ✅ | ✅ | TODO-1065 悬浮字幕查词弹窗<html>不透明泛白 |
| [BUG-506](bugs/BUG-506-video-controls-autohide-button-misclick.md) | ✅ | ✅ | TODO-1059 菜单播放按钮时自动隐藏误触 |
| [BUG-505](bugs/BUG-505-subtitle-bg-light-theme-washout.md) | ✅ | ✅ | TODO-1059 字幕背景浅色泛白+缺调节控件 |
| [BUG-504](bugs/BUG-504-debug-rolling-prerelease.md) | ✅ | ✅ | TODO-1049 debug版滚动prerelease不占Release位 |
| [BUG-503](bugs/BUG-503-win-global-lookup-popup-flaky.md) | ✅ | ✅ | TODO-1079 win外查词弹窗偶发不出 |
| [BUG-502](bugs/BUG-502-space-scroll-not-audiobook-pause.md) | ✅ | ✅ | TODO-1078 空格滚动而非暂停有声书 |
| [BUG-501](bugs/BUG-501-image-chapter-load-blocking.md) | ✅ | ✅ | TODO-1074 图片章加载慢 |
| [BUG-500](bugs/BUG-500-profile-dict-metadata-not-followed.md) | ✅ | ✅ | TODO-1077 切换Profile词典设置不跟随 |
| [BUG-499](bugs/BUG-499-srt-floating-lyric-menu.md) | ✅ | ✅ | SRT/有声书卡长按缺悬浮字幕菜单项 |
| [BUG-498](bugs/BUG-498-video-tap-bottom-deadzone.md) | ✅ | ✅ | video: bottom/bottom-right tap cannot toggle controls (TODO-1073) |
| [BUG-497](bugs/BUG-497-floating-lyric-hint-vague.md) | ✅ | ✅ | 悬浮字幕设置描述文案含糊 |
| [BUG-496](bugs/BUG-496-floating-lyric-toggle-inverted.md) | ✅ | ✅ | 悬浮字幕总开关不即时且与书内翻转显隐反相 |
| [BUG-495](bugs/BUG-495-floating-lyric-fontsize-live.md) | ✅ | ✅ | 悬浮字幕字号改值不即时生效 |
| [BUG-494](bugs/BUG-494-favorite-phantom-identity-collapse.md) | ✅ | ✅ | 收藏身份键坍缩致幻影收藏未收藏句被点亮 |
| [BUG-493](bugs/BUG-493-favorite-progress-hidden-reanchor.md) | ✅ | ✅ | 重锚时序竞态致进度概率不显示查词100%逼出 |
| [BUG-492](bugs/BUG-492-favorite-wrong-section.md) | ✅ | ✅ | 收藏/制卡写错 sectionIndex 致跳错章看不到收藏句 |
| [BUG-491](bugs/BUG-491-shelf-gamepad-nav.md) | ✅ | ✅ | 首页手柄方向键选不中书籍且右跳越过导入图标 |
| [BUG-490](bugs/BUG-490-clip-text-render-null.md) | ✅ | ✅ | 有声书剪辑导出renderAudiobookClipTextToPng返null |
| [BUG-489](bugs/BUG-489-audio-source-failure-cooldown.md) | ✅ | ✅ | 查词发音死源无冷却导致刷屏与串行拖累 |
| [BUG-488](bugs/BUG-488-toc-chapter-name-wrap.md) | ✅ | ✅ | 手机端TOC章节名被截断不换行 |
| [BUG-487](bugs/BUG-487-imageonly-chapter-skip.md) | ✅ | ✅ | 有声书跨章跳过纯图片章节,图片等待对独立成章的图片页失效 |
| [BUG-486](bugs/BUG-486-cover-race.md) | ✅ | ✅ | 导入有声书封面竞态被吞 (m4b 内嵌封面异步抽取未 await) |
| [BUG-485](bugs/BUG-485-local-audio-reference-path.md) | ✅ | ✅ | 添加本地音频库被复制到C盘，应支持引用原路径 |
| [BUG-484](bugs/BUG-484-handoff-success-idempotent.md) | ✅ | ✅ | Windows 每次启动弹出已更新至 xxx 对话框 |
| [BUG-483](bugs/BUG-483-audio-folder-sort.md) | ✅ | ✅ | 有声书整文件夹导入音频排序乱(全角/汉数字/零填充) |
| [BUG-482](bugs/BUG-482-popup-close-blocks-continuous-lookup.md) | ✅ | ✅ | 查词框关闭逻辑堵塞连续查词 |
| [BUG-481](bugs/BUG-481-dblclick-native-select-hijack.md) | ✅ | ✅ | 阅读器双击原生框选打扰查词 |
| [BUG-480](bugs/BUG-480-update-channel-mixing.md) | ✅ | ✅ | 更新渠道混推：稳定版收到调试/测试版同基版本推送 + 同基跨通道未当成同版本 |
| [BUG-479](bugs/BUG-479-update-check-cache.md) | ✅ | ✅ | 更新检查时快时慢=无结果缓存每次冷查 GitHub（TODO-1024） |
| [BUG-478](bugs/BUG-478-popup-quote-misplace-non-anchor.md) | ✅ | ✅ | 查词弹窗明鏡补足行开引号被inline float/position推到右上角错位(BUG-435同根·非<a>元素未覆盖回归) |
| [BUG-477](bugs/BUG-477-popup-webview-double-context-menu.md) | ✅ | ✅ | 查词弹窗右键同时弹WebView2原生菜单与自定义菜单(双菜单·BUG-468同根·弹窗WebView漏修) |
| [BUG-476](bugs/BUG-476-restart-cold-start-black-window.md) | ✅ | ✅ | 迁移重启新进程冷启动黑屏 |
| [BUG-475](bugs/BUG-475-export-crosschapter-false-positive.md) | ✅ | ✅ | 选区导出误报跨章 |
| [BUG-474](bugs/BUG-474-ankidroid-svg-fileprovider-root.md) | ✅ | ✅ | AnkiDroid外字SVG制卡FileProvider找不到根 |
| [BUG-473](bugs/BUG-473-updates-cache-not-cleaned.md) | ✅ | ✅ | 更新包缓存不清理 |
| [BUG-472](bugs/BUG-472-audiobook-clip-export-silent.md) | ✅ | ✅ | 有声书片段导出失败且无任何错误日志 |
| [BUG-471](bugs/BUG-471-audiobook-progress-lan-sync-missing.md) | ✅ | ✅ | 有声书互联(LAN)进度同步缺失 |
| [BUG-470](bugs/BUG-470-reader-top-progress-first-load-gap.md) | ✅ | ✅ | 首屏顶部进度 inset 缺口（正文首行被进度条压住） |
| [BUG-469](bugs/BUG-469-collection-date-hidden.md) | ✅ | ✅ | 窄屏收藏列表收藏日期被书名/章节挤出可见区看不见 |
| [BUG-468](bugs/BUG-468-double-context-menu.md) | ✅ | ✅ | Windows 阅读器右键同时弹原生与自定义两个菜单 |
| [BUG-467](bugs/BUG-467-vertical-text-bottom-overflow.md) | ✅ | ✅ | 竖排正文文字溢出到底栏区域 |
| [BUG-466](bugs/BUG-466-scroll-arrow-remap.md) | ✅ | ✅ | 滚动模式方向键改绑有声书句子无效仍翻页 |
| [BUG-465](bugs/BUG-465-android-video-flash-blank.md) | ✅ | ✅ | Android video flashes then shows blank (no picture) |
| [BUG-464](bugs/BUG-464-audio-highlight-theme-coupling.md) | ✅ | ✅ | 音频高亮颜色只在自定义主题生效·非自定义主题恒用主色 |
| [BUG-463](bugs/BUG-463-video-topbar-covered.md) | ✅ | ✅ | 视频播放页顶栏按钮被状态栏/刘海遮挡 |
| [BUG-462](bugs/BUG-462-favorite-words-missing-in-collections.md) | ✅ | ✅ | 收藏的单词不在收藏列表显示 |
| [BUG-461](bugs/BUG-461-favorite-sentence-jump-page-boundary.md) | ✅ | ✅ | 收藏句跳转整句显示不全（「五五开」切句尾）——根因在「滚动(连续)模式」，非分页边界 |
| [BUG-460](bugs/BUG-460-ffmpeg-clip-muxer.md) | ✅ | ✅ | 有声书片段导出 ffmpeg exit -22（捆绑 ffmpeg 缺 mov/m4a muxer） |
| [BUG-459](bugs/BUG-459-favorite-jump-char-anchor.md) | ✅ | ✅ | 收藏句/制卡历史跳原文跳错位置(恒跳章首)+跳后阅读进度丢失 |
| [BUG-458](bugs/BUG-458-gap-word-sentence-audio-residue.md) | ✅ | ✅ | 句子音频gap词残留 |
| [BUG-457](bugs/BUG-457-webmessage-uaf.md) | ✅ | ✅ | WebView2 事件 handler 析构后回调 UAF |
| [BUG-456](bugs/BUG-456-srt-book-null-mediasource.md) | ✅ | ✅ | SRT书绕过openMedia致currentMediaSource为null收藏制卡无句子 |
| [BUG-455](bugs/BUG-455-favorite-sentence-rightclick.md) | ✅ | ✅ | 右键查词弹窗顶栏收藏句子误报未选择句子 |
| [BUG-454](bugs/BUG-454-backup-import-clears-dict.md) | ✅ | ✅ | 导入备份清空未导出的词典 |
| [BUG-453](bugs/BUG-453-win-global-lookup-render-mismatch.md) | ✅ | ✅ | Windows 全局查词弹窗渲染与 app 内不一致(竖排级联硬编码) |
| [BUG-452](bugs/BUG-452-android-focus-highlight-stuck.md) | ✅ | ✅ | Android 焦点高亮手柄/滑动消不掉 |
| [BUG-451](bugs/BUG-451-scroll-caret-follow.md) | ✅ | ✅ | 连续模式滚动焦点环不跟随可视区 |
| [BUG-450](bugs/BUG-450-home-lookup-webview-uaf.md) | ✅ | ✅ | 首页查词连点 Windows 崩溃（inappwebview 拦截 deferral UAF） |
| [BUG-449](bugs/BUG-449-continuous-progress-bar-first-frame.md) | ✅ | ✅ | 连续模式进度条初次不显示·滑动一下才出来 |
| [BUG-448](bugs/BUG-448-log-line-tap-crash.md) | ✅ | ✅ | 点击调试日志文字崩溃 |
| [BUG-447](bugs/BUG-447-dict-download-ratio-guard.md) | ✅ | ✅ | 在线下载多本词典只成功第一本 |
| [BUG-446](bugs/BUG-446-audio-db-import-swallowed-error.md) | ✅ | ✅ | 添加音频数据库失败文案无信息（吞异常） |
| [BUG-445](bugs/BUG-445-audio-source-reorder-overflow.md) | ✅ | ✅ | 管理音频来源排序对话框出框无法滚动且弹窗过小 |
| [BUG-444](bugs/BUG-444-favorites-word-export-empty.md) | ✅ | ✅ | 收藏词导出为空+制卡句缺失 |
| [BUG-443](bugs/BUG-443-folder-import-book-dedup.md) | ✅ | ✅ | 文件夹导入书籍缺去重 |
| [BUG-442](bugs/BUG-442-clipboard-long-text-crash.md) | ✅ | ✅ | 剪贴板超长文本闪退 |
| [BUG-441](bugs/BUG-441-audiobook-shelf-badge-subtitle.md) | ✅ | ✅ | EPUB有声书卡角标变字幕图标 |
| [BUG-440](bugs/BUG-440-webview-create-fail.md) | ✅ | ✅ | Windows 反复开关书后 Cannot create InAppWebView 打不开书籍 |
| [BUG-439](bugs/BUG-439-bad-epub-import-orphan-and-fake-delete.md) | ✅ | ✅ | 坏EPUB导入留孤儿壳行+删除假成功 |
| [BUG-438](bugs/BUG-438-gamepad-reconnect-loading.md) | ✅ | ✅ | 手柄重连后阅读器无限 loading |
| [BUG-437](bugs/BUG-437-reader-init-hang-no-timeout.md) | ✅ | ✅ | 打开书籍偶发永久卡加载不恢复 |
| [BUG-436](bugs/BUG-436-interconnect-host-autosync.md) | ✅ | ✅ | 互联host模式不应显示自动同步开关 |
| [BUG-435](bugs/BUG-435-dict-glossary-link-misplaced.md) | ✅ | ✅ | 查词弹窗词典释义内链接错位跑到旁边 |
| [BUG-434](bugs/BUG-434-in-app-nested-popup-parent-tap.md) | ✅ | ✅ | app内查词父弹窗点击不关子弹窗 |
| [BUG-433](bugs/BUG-433-ass-millisecond-timecode.md) | ✅ | ✅ | 外挂ASS毫秒精度时间码加载失败误报不支持 |
| [BUG-432](bugs/BUG-432-disabled-dict-still-in-mining.md) | ✅ | ✅ | 禁用词典制卡时仍附带该词典释义 |
| [BUG-431](bugs/BUG-431-subtitle-track-uaf.md) | ✅ | ✅ | selectSubtitleTrack libmpv UAF (回退/关字幕闪退) |
| [BUG-430](bugs/BUG-430-win-ime-shortcut-fallback.md) | ✅ | ✅ | Windows IME 激活时全表面快捷键失效 |
| [BUG-429](bugs/BUG-429-video-dismiss-guard-stale.md) | ✅ | ✅ | video _onDismissBarrierTap 守卫期望 _topVisiblePopupIndex 但 TODO-834 已改回 _popNestedPopupAt(0) |
| [BUG-428](bugs/BUG-428-shortcut-key-capture-focus.md) | ✅ | ✅ | 快捷键录制单键经常没反应 (TODO-838) |
| [BUG-427](bugs/BUG-427-install-permission-retry.md) | ✅ | ✅ | Android install permission granted then cannot resume/retry install |
| [BUG-426](bugs/BUG-426-empty-entry-shell.md) | ✅ | ✅ | 隐藏词典致空正文壳卡（TODO-833） |
| [BUG-425](bugs/BUG-425-mouse-tracker-concurrent-modification.md) | ✅ | ✅ | 视频页合成 hover 在 MouseTracker 遍历期重入致 Concurrent modification 崩溃 |
| [BUG-423](bugs/BUG-423-log-select-freeze.md) | ✅ | ✅ | 调试日志框选拖拽未响应卡死 |
| [BUG-422](bugs/BUG-422-rail-right-focus.md) | ✅ | ✅ | 平板宽屏 rail 焦点右键应进内容区（TODO-814） |
| [BUG-421](bugs/BUG-421-meikyo-atrule-scope.md) | ✅ | ✅ | 明鏡第三版 styles.css @media at-rule 被作用域前缀污染导致整块失效 |
| [BUG-420](bugs/BUG-420-local-audiobook-sentence-audio.md) | ✅ | ✅ | 本地有声书查词制卡无句子音频 (TODO-811) |
| [BUG-419](bugs/BUG-419-disabled-dict-still-in-lookup.md) | ✅ | ✅ | 禁用词典后查词仍显示该词典释义 |
| [BUG-418](bugs/BUG-418-reader-continuous-snap-chapter-start.md) | ✅ | ✅ | 连续模式书籍历史恒回章首(reflow非自愿归零·795/797未修好) |
| [BUG-417](bugs/BUG-417-interconnect-book-progress-no-sync.md) | ✅ | ✅ | 互联立即同步不同步书籍进度(host不回灌reader_positions·书籍无进度live端点) |
| [BUG-416](bugs/BUG-416-remote-card-longpress-download.md) | ✅ | ✅ | 长按远端书/视频卡直接下载(应出选项面板) |
| [BUG-415](bugs/BUG-415-mining-audio-token-expiry.md) | ✅ | ✅ | 制卡音频静默丢(复用查词缓存的过期token URL) |
| [BUG-414](bugs/BUG-414-audiobook-download-bookkey-404.md) | ✅ | ✅ | 远端有声书下载404(client重算bookKey丢弃host真实key) |
| [BUG-413](bugs/BUG-413-error-log-open-lag.md) | ✅ | ✅ | 打开错误日志卡顿(单TextField全量512KB无虚拟化) |
| [BUG-412](bugs/BUG-412-video-shift-hover-lookup.md) | ✅ | ✅ | 视频Shift鼠标悬停不查词(自绘overlay未接reader的shift-hover) |
| [BUG-411](bugs/BUG-411-episode-number-clip.md) | ✅ | ✅ | 选集列表两位数序号大字号下换行被裁(leading固定宽24不随字号) |
| [BUG-410](bugs/BUG-410-video-nested-popup-dismiss.md) | ✅ | ✅ | 视频嵌套查词点外不关顶层(字幕命中抢先replaceStack) |
| [BUG-409](bugs/BUG-409-dict-manage-truncate.md) | ✅ | ✅ | 手机词典管理词典名显示不全(trailing控件串挤死窄屏title·749+751) |
| [BUG-408](bugs/BUG-408-video-space-key.md) | ✅ | ✅ | 视频空格无反应(c152fcd91全局吞裸空格+视频失焦) |
| [BUG-407](bugs/BUG-407-anki-error-garble.md) | ✅ | ✅ | AnkiConnect错误提示乱码(socket/http原文透传+http latin1误解码) |
| [BUG-406](bugs/BUG-406-sync-audiobook-download.md) | ✅ | ✅ | 互联下载有声书丢音频(下载侧只导EPUB不接音频包) |
| [BUG-405](bugs/BUG-405-pagination-cumulative-offset.md) | ✅ | ✅ | 竖排翻页累积偏移(pageStep名义值≠真实渲染列周期) |
| [BUG-404](bugs/BUG-404-illustration-viewer-no-esc-no-arrow.md) | ✅ | ✅ | 插画全屏画廊ESC退不出且无方向键切换 |
| [BUG-403](bugs/BUG-403-popup-tap-outside-closes-all-layers.md) | ✅ | ✅ | 点查词弹窗外面一次关掉整个嵌套栈（应只关最顶层一层） |
| [BUG-402](bugs/BUG-402-reader-desktop-cannot-copy-selection.md) | ✅ | ✅ | 桌面阅读器选中文字后无法复制（Ctrl+C / 右键复制无效） |
| [BUG-401](bugs/BUG-401-desktop-cannot-shrink-to-phone-layout.md) | ✅ | ✅ | 桌面窗口缩不进手机底栏布局 |
| [BUG-400](bugs/BUG-400-floating-lyric-current-line-blank.md) | ✅ | ✅ | 悬浮字幕开启后当前句空白(Android,开启后像没出现) — 并入 TODO-707 |
| [BUG-399](bugs/BUG-399-reader-window-resize-no-repaginate.md) | ✅ | ✅ | 拖窗口边框后阅读器不重排文字错乱 |
| [BUG-398](bugs/BUG-398-focus-ring-residue-on-switch.md) | ✅ | ✅ | 焦点高亮切界面残留+无导航键也出现 |
| [BUG-397](bugs/BUG-397-settings-exit-sync-warning.md) | ✅ | ✅ | 设置页退出100%弹同步进行中 |
| [BUG-396](bugs/BUG-396-reader-theme-role-colors-system-accent.md) | ✅ | ✅ | 默认(system)主题下阅读器sasayaki/选区/链接色不吃强调色(落硬编码默认) |
| [BUG-395](bugs/BUG-395-srt-sasayaki-highlight-setup-skipped.md) | ✅ | ✅ | SRT书匹配EPUB后逐句高亮不显示(setup早退跳过applySasayakiCues) |
| [BUG-394](bugs/BUG-394-update-segmented-stuck-zero.md) | ✅ | ✅ | 自动更新分片下载卡0%(TODO-596回归) |
| [BUG-393](bugs/BUG-393-video-mining-title-tag.md) | ✅ | ✅ | 「自动添加书名到标签」配置视频制卡未生效 |
| [BUG-392](bugs/BUG-392-video-mining-subtitle-delay.md) | ✅ | ✅ | 视频制卡未应用字幕调轴(delay)到音频/封面裁剪时间 |
| [BUG-391](bugs/BUG-391-subtitle-list-cursor-hidden.md) | 🚧 | 🚧 | 视频字幕列表侧栏鼠标光标消失 |
| [BUG-390](bugs/BUG-390-reader-lookup-eval-missingplugin.md) | ✅ | ✅ | 阅读器查词高亮 evaluateJavascript 在半销毁 WebView 上抛 MissingPluginException 崩溃 |
| [BUG-383](bugs/BUG-383-video-seekbar-siderail-insets.md) | ✅ | ✅ | 手势导航/圆角手机视频进度条偏高+底栏侧边大留白(viewPadding不归零·SafeArea双重内缩) |
| [BUG-382](bugs/BUG-382-jimaku-result-truncated-episode.md) | ✅ | ✅ | Jimaku 自动获取字幕结果项文件名单行截断，集数被省略号吃掉看不见 |
| [BUG-381](bugs/BUG-381-image-copy-menu-uiscale.md) | ✅ | ✅ | 书籍图片右键复制图片菜单位置不跟界面缩放(坐标未经Overlay变换链映射) |
| [BUG-380](bugs/BUG-380-scroll-progress-only-on-settle.md) | ✅ | ✅ | 滚动模式阅读进度只在滑动停下才更新(JS纯尾沿200ms去抖) |
| [BUG-379](bugs/BUG-379-lyrics-progress-bar-in-footer.md) | ✅ | ✅ | 歌词模式进度条跑进底栏(歌词WebView全屏无底栏预留,CSS滚动条钻进底栏) |
| [BUG-378](bugs/BUG-378-subtitle-list-jump-skip.md) | ✅ | ✅ | 字幕列表点句多跳一句(skipToCue seek 在途瞬态越过目标句被采纳) |
| [BUG-377](bugs/BUG-377-mobile-remote-book-download.md) | ✅ | ✅ | 手机无法下载对端配对设备书籍(Android明文HTTP被network_security_config拦截) |
| [BUG-376](bugs/BUG-376-mobile-shelf-top-gap.md) | ✅ | ✅ | 手机首页页头顶距过大(标题离顶部空一行) |
| [BUG-375](bugs/BUG-375-mobile-update-host-lookup.md) | ✅ | ✅ | 手机自动更新 Failed host lookup ghproxy.homeboyc.cn |
| [BUG-374](bugs/BUG-374-button-edge-tap-pause-passthrough.md) | ✅ | ✅ | 点视频控制按钮边缘穿透到底层 tap 误暂停/播放 |
| [BUG-373](bugs/BUG-373-subtitle-delay-no-instant-feedback.md) | ✅ | ✅ | 字幕调整（音画延迟）没有即时反馈 |
| [BUG-371](bugs/BUG-371-subtitle-list-hides-side-controls.md) | ✅ | ✅ | 打开字幕列表侧边栏时左侧控制按钮全部消失 |
| [BUG-370](bugs/BUG-370-remote-video-subtitle-seekbar-position.md) | ✅ | ✅ | 手机看远端视频字幕字体/阴影偏大、进度条位置偏高 |
| [BUG-369](bugs/BUG-369-scroll-mode-early-prev-chapter.md) | ✅ | ✅ | 滚动模式向上滚未到章首就提前切上一章 |
| [BUG-368](bugs/BUG-368-paged-mouse-paging.md) | ✅ | ✅ | 分页模式鼠标正文横向拖动无法翻页(桌面) |
| [BUG-367](bugs/BUG-367-remote-book-card.md) | ✅ | ✅ | 远端书卡缺类型徽章+尺寸变小 |
| [BUG-366](bugs/BUG-366-audiobook-sasayaki-highlight-jsfold.md) | ✅ | ✅ | 有声书正文逐句高亮完全不显示（JS 归一化未折叠 + 缺观测日志） |
| [BUG-365](bugs/BUG-365-ci-android-emulator-flake.md) | ✅ | ✅ | CI android 模拟器集成 job boot flake 致整 workflow 恒红 |
| [BUG-364](bugs/BUG-364-vertical-scroll-smoothness.md) | ✅ | ✅ | 竖排连续(滚动)模式刷新率低/一格一格跳不顺 (TODO-629 ②) |
| [BUG-363](bugs/BUG-363-popup-ruby-zoom-furigana.md) | ✅ | ✅ | 词典字号放大后释义振假名(ruby furigana)显示异常（飘高/与上行挤压） |
| [BUG-362](bugs/BUG-362-video-topbar-title-buttons.md) | ✅ | ✅ | 视频顶栏标题挡按钮+按钮太多 |
| [BUG-361](bugs/BUG-361-webview2-steals-drop.md) | ✅ | ✅ | WebView2抢占主窗口drop致拖放禁止光标 |
| [BUG-360](bugs/BUG-360-download-progress-overflow.md) | ✅ | ✅ | 更新分片下载进度超100%加闪烁 |
| [BUG-359](bugs/BUG-359-fav-cache-stale.md) | ✅ | ✅ | 收藏后字幕列表favorites档延迟 |
| [BUG-358](bugs/BUG-358-dict-selection-oneshot.md) | ✅ | ✅ | 制卡词典选择粘连应一次性 |
| [BUG-357](bugs/BUG-357-mining-race.md) | ✅ | ✅ | 制卡并发race媒体/句子错配 |
| [BUG-356](bugs/BUG-356-picture-subtitle-lookup-blocked-by-list-barrier.md) | ✅ | ✅ | 画面字幕在字幕列表开启时查不了词（barrier 遮挡） |
| [BUG-355](bugs/BUG-355-dict-reorder-cache.md) | ✅ | ✅ | 词典重排后查词顺序不即时生效（重启才正常） |
| [BUG-354](bugs/BUG-354-home-popup-fullwindow.md) | ✅ | ✅ | 首页查词弹窗被结果子区域clamp跳不出搜索框/页边距(嵌套层坐标系不一致偏移) |
| [BUG-353](bugs/BUG-353-taskbar-flash-foreground-residue.md) | ✅ | ✅ | TODO-615 剪贴板查词在主窗前台时误触任务栏高亮 |
| [BUG-352](bugs/BUG-352-nested-lookup-crash-evidence.md) | ✅ | ✅ | 嵌套查词闪退后错误日志一片空白（无可上传证据） |
| [BUG-351](bugs/BUG-351-reader-image-wheel-pagination.md) | ✅ | ✅ | PC阅读遇插画滚轮翻不了下一页 |
| [BUG-350](bugs/BUG-350-hoshidicts-upstream-batch1.md) | ✅ | ✅ | hoshidicts 上游同步批1（score double / freq 排序 / c++23 兼容） |
| [BUG-349](bugs/BUG-349-swipe-sensitivity-misclassified-reading.md) | ✅ | ✅ | TODO-625 滑动关闭灵敏度错置阅读分类应归查词 |
| [BUG-348](bugs/BUG-348-mixed-dict-classify.md) | ✅ | ✅ | 混合词典误判kanji划词查词全失踪(detect_type kanji优先) |
| [BUG-347](bugs/BUG-347-todo-618-exit-hard-error-phase1.md) | ✅ | ✅ | 打开动画状态直接关 Hibiki 弹 Unknown Hard Error（TODO-618 相位1：fix1+fix3） |
| [BUG-346](bugs/BUG-346-video-clip-export-audio-map.md) | ✅ | ✅ | 视频片段导出 ffmpeg 执行失败：音轨映射越界硬失败 + stderr 被吞 |
| [BUG-345](bugs/BUG-345-popup-glossary-ruby-hspacing.md) | ✅ | ✅ | 查词弹窗释义逐字振假名横向字间距被撑开参差 |
| [BUG-344](bugs/BUG-344-subtitle-import-native-crash.md) | ✅ | ✅ | 导入字幕原生崩溃 0xc0000005 flutter_windows.dll AV |
| [BUG-343](bugs/BUG-343-desktop-audio-player-already-exists.md) | ✅ | ✅ | Windows 桌面本地音频/查词自动发音偶发没声 Player already exists |
| [BUG-342](bugs/BUG-342-update-launcher-openprocess-fatal.md) | ✅ | ✅ | 自更新 launcher OpenProcess(parent) 非 INVALID_PARAMETER 失败被当致命错误放弃安装 |
| [BUG-341](bugs/BUG-341-video-speed-menu-guard-red.md) | ✅ | ✅ | develop 倍速菜单守卫陈旧致预存红 (TODO-601) |
| [BUG-340](bugs/BUG-340-settings-row-stack-breakpoint.md) | ✅ | ✅ | 设置行 <360 竖排堆叠断点过宽（全 App 设置行观感退化） |
| [BUG-339](bugs/BUG-339-video-v2-hidden-key-migration.md) | ✅ | ✅ | 视频控制v2迁移隐藏键静默移除 |
| [BUG-338](bugs/BUG-338-reader-drag-direction.md) | ✅ | ✅ | 阅读器左键拖动翻页方向反·应与手机触屏跟手一致 |
| [BUG-337](bugs/BUG-337-todo-563-fullscreen-volume-hud.md) | ✅ | ✅ | TODO-563 滑动手势音量/亮度 HUD 桌面与全屏也应显示（不止手机窗口） |
| [BUG-336](bugs/BUG-336-todo-564-screenshot-filename.md) | ✅ | ✅ | TODO-564 视频截图文件名太长，改成视频名+播放时刻更语义化 |
| [BUG-335](bugs/BUG-335-remote-video-grid.md) | ✅ | ✅ | 手机远端视频显示成横条应改网格 |
| [BUG-334](bugs/BUG-334-todo-572-embedded-subtitle-first-load.md) | ✅ | ✅ | TODO-572: 视频内封字幕首次打开常加载不出来，需重开一次 |
| [BUG-333](bugs/BUG-333-floating-lyric-bg-opacity.md) | ✅ | ✅ | 悬浮歌词/字幕条背景不透明度太高挡视野，应可调并降低默认值 (TODO-576) |
| [BUG-332](bugs/BUG-332-video-cue-skip-overshoot.md) | ✅ | ✅ | 视频上一句/下一句跳转跳过头（TODO-571） |
| [BUG-331](bugs/BUG-331-video-settings-categories-topbar.md) | — | — | video settings big categories shown in the left pane, not a top bar |
| [BUG-330](bugs/BUG-330-mpv-extra-options-title-clip.md) | ✅ | ✅ | 视频mpv高级『额外mpv选项』标题文本显示不全 |
| [BUG-329](bugs/BUG-329-mobile-subtitle-reserve-pushup.md) | ✅ | ✅ | 手机端字幕条被顶飞 / 位置不对·reserve 误用进度条触摸热区全高（TODO-568） |
| [BUG-328](bugs/BUG-328-video-subtitle-list-favorite-star-slow.md) | ✅ | ✅ | 视频字幕列表已收藏句星标加载慢（要等一会才出现） |
| [BUG-327](bugs/BUG-327-video-subtitle-list-timestamp-overflow.md) | ✅ | ✅ | 视频字幕列表左侧时间戳被下一条字幕遮挡 / 溢出 |
| [BUG-326](bugs/BUG-326-video-folder-drag-import.md) | ✅ | ✅ | 视频拖放扩展名不全 + 书架拖入视频不自动切视频导入 |
| [BUG-325](bugs/BUG-325-video-speed-popover-slot-position.md) | ✅ | ✅ | 视频倍速浮层在顶栏/侧栏时仍往上弹（位置与按钮脱节） |
| [BUG-324](bugs/BUG-324-remote-video-jimaku-fetch-missing.md) | ✅ | ✅ | 远端视频字幕轨菜单里「自动获取字幕(Jimaku)」入口消失 |
| [BUG-323](bugs/BUG-323-video-subtitle-stroke-residual.md) | ✅ | ✅ | TODO-569 视频字幕描边/残留黑字「一点没修好」（8 层模糊 Shadow glyph 拷贝伪描边） |
| [BUG-322](bugs/BUG-322-subtitle-list-click-highlight-offbyone.md) | ✅ | ✅ | 视频字幕列表点击高亮 off-by-one（点第N行高亮N-1） |
| [BUG-321](bugs/BUG-321-remote-video-resume.md) | ✅ | ✅ | 远端视频断点恢复失效每次从0开始 |
| [BUG-320](bugs/BUG-320-shelf-card-cover-badge.md) | ✅ | ✅ | TODO-552 书架卡片封面变形+有声书徽章过小 |
| [BUG-319](bugs/BUG-319-longpress-dialog-cover.md) | ✅ | ✅ | TODO-557 长按书卡对话框封面消失 |
| [BUG-318](bugs/BUG-318-todo-562-video-f12-fullscreen.md) | ✅ | ✅ | TODO-562: 视频按 F12 切全屏无反应（老用户快捷键快照覆盖新增默认键） |
| [BUG-317](bugs/BUG-317-paged-touch-swipe.md) | ✅ | ✅ | TODO-553: 分页模式触摸滑动无法翻页（890378f19 回归） |
| [BUG-316](bugs/BUG-316-todo-549-win-update-mutex-deadlock.md) | — | — | Windows 自更新 AppMutex 死结：新安装器被旧 app mutex 阻止替换文件 |
| [BUG-315](bugs/BUG-315-todo-522-526-video-control-settings-layout.md) | ✅ | ✅ | TODO-522/523/525/526: video controls removal persisted removed buttons and video settings text was clipped |
| [BUG-314](bugs/BUG-314-todo-524-windows-drag-drop-import.md) | ✅ | ✅ | TODO-524: Windows desktop drag-drop import can miss targets or fail silently |
| [BUG-313](bugs/BUG-313-todo-521-video-chapters-first-load.md) | ✅ | ✅ | TODO-521: 视频章节首次加载缺失 |
| [BUG-312](bugs/BUG-312-todo-520-lookup-window-no-text.md) | ✅ | ✅ | TODO-520: 0.9.24-debug.5191 查词窗口没文字 |
| [BUG-311](bugs/BUG-311-video-episode-start-intent-near-end.md) | ✅ | ✅ | TODO-518: video episode switch resumes near end then immediately auto-advances |
| [BUG-310](bugs/BUG-310-todo-495-498-reader-drag-scroll.md) | ✅ | ✅ | TODO-495/TODO-498: 连续模式正文文字处鼠标拖拽被原生选区接管 |
| [BUG-309](bugs/BUG-309-todo-488-cover-regression.md) | ✅ | ✅ | TODO-488: linked SRT shelf card loses EPUB cover fallback |
| [BUG-308](bugs/BUG-308-todo-478-0-9-15-install-residual.md) | ✅ | ✅ | TODO-478: 0.9.15 installer can leave old running build installed |
| [BUG-307](bugs/BUG-307-ffmpeg-mining-invalid-image.md) | ✅ | ✅ | Windows ffmpeg invalid-image breaks mining audio and GIF extraction (TODO-458) |
| [BUG-306](bugs/BUG-306-ankiconnect-addnote-unknown-commit.md) | ✅ | ✅ | AnkiConnect addNote 响应断开后 popup 先失败再后验成功 |
| [BUG-305](bugs/BUG-305-video-playlist-autoplay-subtitle-loading.md) | ✅ | ✅ | 播放列表不会自动连播且下一集字幕列表初始空 |
| [BUG-304](bugs/BUG-304-android-versioncode-overflow.md) | ✅ | ✅ | Android versionCode 经 ×1,000,000 公式溢出 int32/超 21 亿上限，beta/release 包建不出 |
| [BUG-303](bugs/BUG-303-playlist-subtitle-menu-empty.md) | ✅ | ✅ | m3u8 播放列表首集字幕菜单「一个字幕没有」 |
| [BUG-302](bugs/BUG-302-video-next-cue-current.md) | ✅ | ✅ | 视频「下一句」跳到当前句（应排除当前句） |
| [BUG-301](bugs/BUG-301-pgs-subtitle-delay.md) | ✅ | ✅ | 字幕同步滑条对 PGS/图形内封字幕无效（从不调 mpv sub-delay）(TODO-402 档①) |
| [BUG-300](bugs/BUG-300-reader-sasayaki-highlight-missing.md) | ✅ | ✅ | 有声书文字跟随高亮在阅读器里完全不显示 |
| [BUG-299](bugs/BUG-299-popup-textselect-triggers-swipe-close.md) | ✅ | ✅ | 查词弹窗在WebView正文框选文本误触滑动关闭 |
| [BUG-298](bugs/BUG-298-mirror-update-check-redirect.md) | ✅ | ✅ | 更新检查走 github.com release 302 跳转使镜像无代理可用（TODO-404 方案A） |
| [BUG-297](bugs/BUG-297-mining-sentence-draft-cross-contamination.md) | ✅ | ✅ | 查词制卡句子草稿跨词串味：换词查询不清草稿 + 热槽 WebView 角标残留 |
| [BUG-296](bugs/BUG-296-sentence-audio-mining-investigation.md) | ✅ | ✅ | ひびき/Lapis 卡组制卡缺句子音频根因调查（TODO-390） |
| [BUG-295](bugs/BUG-295-video-immersion-button-hover-vanish.md) | ✅ | ✅ | 视频沉浸(锁)按钮鼠标悬停时消失 |
| [BUG-294](bugs/BUG-294-update-proxy-system.md) | ✅ | ✅ | 更新检查/下载 HttpClient 不走系统/环境代理（开了代理也连不上 GitHub） |
| [BUG-293](bugs/BUG-293-remine-crash-bridge.md) | ✅ | ✅ | 删卡后再制同词闪退（mineEntry/updateEntry 桥接处理器异常逃逸到原生 JS-handler 边界） |
| [BUG-292](bugs/BUG-292-update-check-proxy-api-rejected.md) | ✅ | ✅ | 更新检查代理镜像全失败：gh-proxy 公共镜像不代理 api.github.com（结构性 + 部分用户网络侧） |
| [BUG-291](bugs/BUG-291-mine-sentence-undo-clarity.md) | ✅ | ✅ | 查词弹窗「+句」语义不明且不可撤销；字幕列表「选入词卡」用途不明 |
| [BUG-290](bugs/BUG-290-log-upload-ci-not-injected.md) | ✅ | ✅ | 错误日志上传按钮在 CI 构建版（含 Windows）全平台不显示 |
| [BUG-289](bugs/BUG-289-dcomp-compositor-atexit-failfast.md) | ✅ | ✅ | Windows 退出时 dcomp Compositor::CleanupSession FailFast（BUG-255 受控释放修复未生效） |
| [BUG-288](bugs/BUG-288-dict-folder-import-conf-noise.md) | ✅ | ✅ | 「导入文件夹词典」选到只含无关文件（QQ 下载的随机名 .conf）的目录报含糊错（TODO-379） |
| [BUG-287](bugs/BUG-287-video-replay-previous-subtitle.md) | ✅ | ✅ | 恢复「重播上一句」并区分「上一句字幕」(TODO-378) |
| [BUG-286](bugs/BUG-286-floating-lyric-lookup-into-clipboard-route.md) | ✅ | ✅ | 悬浮字幕点词复用剪贴板查词出口而非主app内浮层 |
| [BUG-285](bugs/BUG-285-reader-charoffset-clobber.md) | ✅ | ✅ | 音频跟随退化到章节粒度：位置保存把 -1 覆盖精确字符锚（TODO-375） |
| [BUG-284](bugs/BUG-284-video-control-rail-flicker-cursor-vanish.md) | ✅ | ✅ | 视频右侧控制按钮闪烁 + 鼠标放字幕上光标消失 (TODO-373) |
| [BUG-283](bugs/BUG-283-bundled-ffmpeg-empty-output-fallback.md) | ✅ | ✅ | Bundled ffmpeg 跑起来却空输出时不回退 PATH 致内封字幕枚举静默失败 |
| [BUG-282](bugs/BUG-282-audiobook-highlight-offset-regression.md) | ✅ | ✅ | 有声书播放高亮按句漂移：不可命中cue回落污染单调游标，后续可命中cue被推偏(TODO-366 BUG-060跟进) |
| [BUG-281](bugs/BUG-281-subtitle-avoid-direction-race.md) | ✅ | ✅ | 字幕避让方向反/竞态：避让与控制条可见性未用同一真相源 |
| [BUG-280](bugs/BUG-280-lyrics-continuous-lookup.md) | ✅ | ✅ | 歌词模式查完一个词无法继续查下一个 |
| [BUG-279](bugs/BUG-279-jimaku-dialog-list-no-scroll.md) | ✅ | ✅ | 移动端 Jimaku 自动获取字幕对话框候选列表太矮且吞滚动 |
| [BUG-278](bugs/BUG-278-audiobook-exit-not-stopped.md) | ✅ | ✅ | 退出阅读后有声书仍在播放（dispose 未先 stop 播放器） |
| [BUG-277](bugs/BUG-277-updatechecker-mirror-fallback.md) | ✅ | ✅ | 更新检查端点单点不可达就整体失败(缺多镜像回退/不可测) |
| [BUG-276](bugs/BUG-276-delete-disk-not-reclaimed.md) | ✅ | ✅ | 删除书/视频只删DB行不回收磁盘(TODO-365·13GB泄漏) |
| [BUG-275](bugs/BUG-275-bundled-ffmpeg-launch-fallback.md) | ✅ | ✅ | Bundled ffmpeg.exe invalid 时字幕枚举静默失败(TODO-336) |
| [BUG-274](bugs/BUG-274-video-favorite-cross-episode.md) | ✅ | ✅ | 视频收藏句子面板跨集/跨视频污染（缺 bookKey 过滤） |
| [BUG-273](bugs/BUG-273-multicue-mining-reader.md) | ✅ | ✅ | 查词窗口多句合一制卡(书籍/有声书·乙方案草稿累积) |
| [BUG-272](bugs/BUG-272-backup-win-tempdir-delete-race.md) | ✅ | ✅ | 备份导出Win临时目录删除竞争errno145 |
| [BUG-271](bugs/BUG-271-shader-download-mirror-anime-only.md) | ✅ | ✅ | 画质增强切到「中」下载失败一个 + 说明只说动画（误导真人/电视剧） |
| [BUG-270](bugs/BUG-270-reader-open-and-cross-chapter-speed.md) | ✅ | ✅ | 开书/跨章提速（懒解析章节 + 跨章 LRU 缓存预取） |
| [BUG-268](bugs/BUG-268-subtitle-list-actions-persistent.md) | ✅ | ✅ | 字幕列表行操作按钮应常驻 |
| [BUG-267](bugs/BUG-267-subtitle-list-favorite-highlight.md) | ✅ | ✅ | 收藏字幕在列表和底栏应有标记 |
| [BUG-266](bugs/BUG-266-subtitle-list-lookup-nowrap.md) | ✅ | ✅ | 字幕列表无法查词且长文本换行 |
| [BUG-264](bugs/BUG-264-dead-configurable-shortcut-actions.md) | ✅ | ✅ | 快捷键设置每个选项是否都生效（死项审计 + 完整性守卫） |
| [BUG-263](bugs/BUG-263-focus-vs-shortcut-arrow-dispatch.md) | ✅ | ✅ | 焦点遍历与方向键快捷键互抢（按下/重复分属两套焦点引擎） |
| [BUG-262](bugs/BUG-262-remove-rightclick-shader-compare.md) | ✅ | ✅ | 删除视频右键菜单的对比原画项 |
| [BUG-261](bugs/BUG-261-rightclick-popup-coord-uiscale.md) | ✅ | ✅ | 调界面大小后视频右键菜单位置不在鼠标处 |
| [BUG-260](bugs/BUG-260-popup-wheel-scroll-granularity.md) | ✅ | ✅ | 查词弹窗滚轮滚动粒度太粗 |
| [BUG-259](bugs/BUG-259-cue-seek-preroll-precision.md) | ✅ | ✅ | 视频上/下一句字幕容易漏掉开头 0.x 秒（句首被关键帧吸附吃掉） |
| [BUG-258](bugs/BUG-258-immersive-cursor-hide-over-chrome.md) | ✅ | ✅ | 沉浸/锁屏鼠标放字幕/面板上不隐藏 |
| [BUG-257](bugs/BUG-257-video-play-center-seek-labels.md) | ✅ | ✅ | play 按钮不居中 + seek 按钮看不懂 |
| [BUG-256](bugs/BUG-256-subtitle-list-push-aside.md) | ✅ | ✅ | 字幕列表应挤画面到左（非浮层遮挡） |
| [BUG-255](bugs/BUG-255-dcomp-compositor-cleanup-exit-crash.md) | ✅ | ✅ | 进程退出时 dcomp Compositor::CleanupSession FailFast 崩溃（TODO-313 Family B） |
| [BUG-254](bugs/BUG-254-video-panel-remove-x-tap-outside-close.md) | ✅ | ✅ | 视频侧栏面板删右上角 X、改点左侧 / 空白关闭 |
| [BUG-253](bugs/BUG-253-video-panel-controls-still-show.md) | ✅ | ✅ | 视频侧栏面板打开后背景控制条 / 右侧 rail 仍冒出来 |
| [BUG-252](bugs/BUG-252-collection-audio-play-silent-fail.md) | ✅ | ✅ | 收藏夹播放按钮抽音失败时静默无反馈（「点了没用」）+ 视频收藏句缺播放按钮 |
| [BUG-251](bugs/BUG-251-import-row-tap-dead.md) | ✅ | ✅ | 导入对话框点文字标题没反应，只有右边图标可点 |
| [BUG-250](bugs/BUG-250-tag-selection-back-exits-app.md) | ✅ | ✅ | 书架/视频标签多选模式按返回键直接退出 App（TODO-306） |
| [BUG-249](bugs/BUG-249-reader-font-size-cap-64.md) | ✅ | ✅ | 阅读器正文字号最大只能调到 64（TODO-299「为什么字体大小只有64最大」） |
| [BUG-248](bugs/BUG-248-video-volume-squeeze-and-duplicate-settings.md) | ✅ | ✅ | 桌面音量按钮挤走全屏键 + 顶栏设置入口与右栏重复 (TODO-283) |
| [BUG-247](bugs/BUG-247-video-bottom-bar-tooltips.md) | ✅ | ✅ | 视频底栏 5 个按钮缺 tooltip (TODO-282) |
| [BUG-246](bugs/BUG-246-video-settings-triggers-fullscreen.md) | ✅ | ✅ | 调视频设置侧栏时误触发全屏 (TODO-275) |
| [BUG-245](bugs/BUG-245-video-subtitle-list-double-title.md) | ✅ | ✅ | 视频字幕列表侧栏出现两个标题 (TODO-280) |
| [BUG-244](bugs/BUG-244-reader-audio-buttons-md3-frame.md) | ✅ | ✅ | 阅读器有声书音频控制键被改成扁平样式，需还原「图标 + 圆框 md3」旧观感（TODO-297） |
| [BUG-242](bugs/BUG-242-video-category-tag-naming.md) | ✅ | ✅ | 制卡「添加来源分类标签」开关提示把视频写成 anime/动漫 |
| [BUG-241](bugs/BUG-241-ankidroid-collection-unavailable.md) | ✅ | ✅ | 从 AnkiDroid 获取时显示 "collection is not available" |
| [BUG-240](bugs/BUG-240-paged-mode-cross-chapter.md) | ✅ | ✅ | 分页模式未到章节末页就意外跨章 |
| [BUG-239](bugs/BUG-239-continuous-mode-no-pageturn.md) | ✅ | ✅ | 连续/滚动模式滑动无法翻页（手势轴向与原生滚动冲突） |
| [BUG-238](bugs/BUG-238-subtitle-overlap-progressbar.md) | ✅ | ✅ | 进度条出现时字幕只往上动一点点、仍被进度条遮挡（移动端） |
| [BUG-237](bugs/BUG-237-shelf-badge-top-right.md) | ✅ | ✅ | 书架卡片类型徽章应放在右上角（TODO-284） |
| [BUG-236](bugs/BUG-236-android-settings-back-exits-app.md) | ✅ | ✅ | 安卓大屏在设置 tab 按返回键直接退出 app（应切回来源 tab） |
| [BUG-235](bugs/BUG-235-seekbar-onpointerup-uaf.md) | ✅ | ✅ | 拖动视频进度条松手崩溃（seek bar onPointerUp 解引用已 dispose 的 context） |
| [BUG-234](bugs/BUG-234-popup-i18n-mojibake.md) | ✅ | ✅ | 查词弹窗「底部停靠」等 zh-CN 文案乱码（GBK→Latin1）（TODO-289） |
| [BUG-233](bugs/BUG-233-todo-267-card-crash-winlog.md) | ✅ | ✅ | Reader card mining fails when bundled ffmpeg is invalid |
| [BUG-232](bugs/BUG-232-video-favorite-cue-loop.md) | ✅ | ✅ | 视频收藏句缺少字幕锚点和收藏页跳回闭环（TODO-176/TODO-177） |
| [BUG-231](bugs/BUG-231-video-doubletap-seek.md) | ✅ | ✅ | 视频缺双击左右快进 + 步长设置（TODO-173） |
| [BUG-230](bugs/BUG-230-video-vertical-gesture-sensitivity.md) | ✅ | ✅ | 视频亮度/音量竖滑手势太敏感（TODO-172） |
| [BUG-229](bugs/BUG-229-video-subtitle-list-polish-and-aspect-ratio.md) | ✅ | ✅ | 字幕列表仿asbplayer精致度 + 引入画面比例设置 (TODO-152) |
| [BUG-228](bugs/BUG-228-video-subtitle-dodge-too-high.md) | ✅ | ✅ | 进度条出来字幕往上顶太高（抄B站只让进度条上缘） |
| [BUG-227](bugs/BUG-227-floating-lyric-toggle-in-booklongpress-and-notification.md) | ✅ | ✅ | 悬浮字幕开关加到长按书籍菜单+通知栏 |
| [BUG-226](bugs/BUG-226-video-subtitle-hover-dodge-clipped.md) | ✅ | ✅ | 桌面 hover 视频时字幕被避让顶飞「消失」（底部+右侧列表都不见） |
| [BUG-225](bugs/BUG-225-reader-inchapter-progress-diag-logs.md) | ✅ | ✅ | 章内滚动进度链路三点诊断日志(TODO-151/164) |
| [BUG-224](bugs/BUG-224-reader-system-theme-book-background-white.md) | ✅ | ✅ | 默认主题书籍正文背景不吃背景色(恒白) |
| [BUG-223](bugs/BUG-223-shelf-book-settings-buttons-uneven-wrap.md) | ✅ | ✅ | 书籍设置弹窗三按钮换行参差 |
| [BUG-222](bugs/BUG-222-video-subtitle-shadow-offset-detached.md) | ✅ | ✅ | 视频字幕阴影单向下投影像残留/不跟随 |
| [BUG-221](bugs/BUG-221-video-remove-portrait-fullscreen-orientation.md) | ✅ | ✅ | 删除视频竖屏模式+双击暂停+返回手势直接退出 |
| [BUG-220](bugs/BUG-220-shelf-author-not-shown-editable.md) | ✅ | ✅ | 书架作者导入后不回显不可编辑+tag竖排参差 |
| [BUG-219](bugs/BUG-219-video-statusbar-not-persistent-immersive.md) | ✅ | ✅ | 视频沉浸状态栏不持续隐藏（后台返回残留） |
| [BUG-218](bugs/BUG-218-video-mobile-seekbar-touch-target.md) | ✅ | ✅ | 移动端进度条触摸热区太小难命中 |
| [BUG-217](bugs/BUG-217-video-mobile-seekbar-above-buttons.md) | ✅ | ✅ | 移动端进度条没在播放按钮上方 |
| [BUG-216](bugs/BUG-216-video-side-lock-icon-semantics.md) | ✅ | ✅ | 视频侧边锁按钮图标语义反了 |
| [BUG-215](bugs/BUG-215-video-controls-poke-dedup.md) | ✅ | ✅ | 连按快进时控件自动隐藏计时器不刷新 |
| [BUG-214](bugs/BUG-214-android-popup-lookup-charindex-regression.md) | ✅ | ✅ | Android 悬浮字幕条查词退化：点哪都查句首+弹键盘 |
| [BUG-213](bugs/BUG-213-reader-inchapter-progress-stale.md) | ✅ | ✅ | 阅读器章内滚动进度不更新 |
| [BUG-212](bugs/BUG-212-theme-custom-palette-icon-dark-invisible.md) | ✅ | ✅ | 自定义主题调色盘图标深色主题消失 |
| [BUG-211](bugs/BUG-211-book-stats-charcount-inflated.md) | ✅ | ✅ | 书籍统计字数明显过高 |
| [BUG-210](bugs/BUG-210-reader-paging-jumps-chapter-start.md) | ✅ | ✅ | 阅读器翻页跳回章节开头 |
| [BUG-209](bugs/BUG-209-wgc-graphics-capture-crash.md) | ✅ | ✅ | 手机闪退实为Windows WGC FramePool teardown崩溃 |
| [BUG-208](bugs/BUG-208-reader-bg-ignores-system-light-theme.md) | ✅ | ✅ | 阅读器背景在 system-theme/light-theme 下不吃主题(恒白) |
| [BUG-207](bugs/BUG-207-shortcut-load-before-source-init.md) | ✅ | ✅ | 自定义快捷键重启后丢失/不生效(loadShortcutRegistry早于source.initialise) |
| [BUG-206](bugs/BUG-206-lookup-highlight-multi-select.md) | ✅ | ✅ | 手机查词高亮多选/少选字（错位） |
| [BUG-205](bugs/BUG-205-desktop-floating-strip-drag-dead.md) | ✅ | ✅ | Windows悬浮字幕条拖不动/无锁按钮/无法缩放 |
| [BUG-204](bugs/BUG-204-todo-137-chrome-focus-space-no-pause.md) | ✅ | ✅ | 底栏焦点点空格不暂停音频 |
| [BUG-203](bugs/BUG-203-todo-133-android-exit-resume-drift.md) | ✅ | ✅ | 安卓退出重进恢复点漂移在前面好几页 |
| [BUG-202](bugs/BUG-202-delete-remote-book-stale-folder-cache.md) | ✅ | ✅ | 删远端书后无法复传（陈旧 folder 缓存指向已删/trashed 文件夹） |
| [BUG-201](bugs/BUG-201-sync-exit-kill-false-conflict.md) | ✅ | ✅ | 退出书后杀后台重开总弹假冲突(baseline 与远端进度传输非原子) |
| [BUG-200](bugs/BUG-200-no-subtitle-prev-button-stuck.md) | ✅ | ✅ | 转场/无字幕段「上一句字幕」按钮没反应回退不了 |
| [BUG-199](bugs/BUG-199-lookup-reblurs-subtitle.md) | ✅ | ✅ | 查词时模糊字幕又变模糊 |
| [BUG-198](bugs/BUG-198-subtitle-eats-mouse.md) | ✅ | ✅ | 字幕吞鼠标 hover/控制条不唤起 |
| [BUG-197](bugs/BUG-197-video-playback-crash-audit.md) | ✅ | ✅ | 视频播放高频闪退全平台根因排查 (TODO-116) |
| [BUG-196](bugs/BUG-196-focus-nav-volume-gate.md) | ✅ | ✅ | 焦点导航/音量键开关未真正 gate 输入（Tab 仍遍历 + 音量键出焦点框） |
| [BUG-195](bugs/BUG-195-android-system-focus-highlight.md) | ✅ | ✅ | 三星 OneUI 6.5 系统默认焦点框与 app 自绘焦点环双重重叠 |
| [BUG-194](bugs/BUG-194-languages-late-init.md) | ✅ | ✅ | LateInitializationError: languages map accessed before populateLanguages during init |
| [BUG-193](bugs/BUG-193-popup-engine-inappwebview-blank.md) | ✅ | ✅ | 外部查词弹窗结果空白（popup 引擎漏注册 inappwebview） |
| [BUG-192](bugs/BUG-192-fast-exit.md) | ✅ | ✅ | 桌面 app 退出慢（几秒~十几秒） |
| [BUG-191](bugs/BUG-191-video-autoread-setting.md) | ✅ | ✅ | 关闭查词时自动阅读后视频字幕查词仍自动阅读 |
| [BUG-190](bugs/BUG-190-video-subtitle-layer.md) | ✅ | ✅ | 禁用 media_kit 内置 SubtitleView：字幕透明/查词坏/横竖屏残留黑字 |
| [BUG-189](bugs/BUG-189-no-subtitle-next-jump.md) | ✅ | ✅ | 视频OP无字幕时按下一句字幕按钮不前进（用户感知「跳回开头」） |
| [BUG-188](bugs/BUG-188-video-card-sentence-audio-gap.md) | ✅ | ✅ | 视频制卡字幕gap时缺真实句子音频 |
| [BUG-187](bugs/BUG-187-anki-handlebar-picker-too-small.md) | ✅ | ✅ | Anki 字段映射「选值」弹窗太小（选项区被死压在屏高 24% / 封顶 320px） |
| [BUG-186](bugs/BUG-186-anki-real-card-status.md) | ✅ | ✅ | 制卡按钮态在查词时检测 Anki 真实卡存在性（删卡后可重制） |
| [BUG-185](bugs/BUG-185-video-seek-arrow-vs-ctrl.md) | ✅ | ✅ | 视频普通箭头改时间seek/Ctrl箭头改句子seek+上句太远回退3s |
| [BUG-184](bugs/BUG-184-android-video-seekbar-bottom.md) | ✅ | ✅ | 安卓视频进度条贴屏幕最底(移动控制条丢失底部留白margin) |
| [BUG-183](bugs/BUG-183-font-backup-path-stale.md) | ✅ | ✅ | 备份恢复后自定义字体不生效（字体文件未打包+配置绝对路径未重定位） |
| [BUG-182](bugs/BUG-182-video-subtitle-font-fallback.md) | ✅ | ✅ | 视频字幕里「の」等字字形与周围字不一致(逐字Text缺CJK fontFamilyFallback) |
| [BUG-181](bugs/BUG-181-android-portrait-statusbar-overlap.md) | ✅ | ✅ | 手机竖屏常驻状态栏挤压首页右上角图标（TODO-097） |
| [BUG-180](bugs/BUG-180-video-subtitle-default-covers-bar.md) | ✅ | ✅ | 视频字幕默认位置遮挡底部进度条 |
| [BUG-179](bugs/BUG-179-android-video-resume.md) | ✅ | ✅ | 安卓视频退出重进不从上次位置继续（恢复 seek 失败时守护永久挡住整程位置写入） |
| [BUG-178](bugs/BUG-178-disabled-freq-dict-shows.md) | ✅ | ✅ | 已禁用的词频辞典查词时仍出现 + 声调与词频间距太小遮挡 |
| [BUG-177](bugs/BUG-177-illustration-viewer-copy-share.md) | ✅ | ✅ | 插画查看器无法右键复制(win)/长按分享(android) |
| [BUG-176](bugs/BUG-176-video-sentence-seek-origin.md) | ✅ | ✅ | 视频句子快进打回原点 / 进度条圆点闪开头 / 控制条不保持 |
| [BUG-175](bugs/BUG-175-clipboard-lookup-tiny-centered.md) | ✅ | ✅ | 剪贴板查词显示文字太小且居中 (应像 yomitan 正常字号左对齐) |
| [BUG-174](bugs/BUG-174-win-update-installer-crash.md) | ✅ | ✅ | Windows 自动更新启动安装器崩溃/静默消失 |
| [BUG-173](bugs/BUG-173-subtitle-drop-video-card.md) | ✅ | ✅ | 字幕拖到主页视频卡未挂到该视频（重复导入建副本） |
| [BUG-172](bugs/BUG-172-reader-card-sentence-audio-tts-fallback.md) | ✅ | ✅ | 有声书制卡词落 cue 空隙时句子音频静默为空（Lapis SentenceAudio 空） |
| [BUG-171](bugs/BUG-171-dict-delete-engine-stale.md) | ✅ | ✅ | 删除词典后查词仍命中已删词典(引擎实例未reload/dispose,需重启) |
| [BUG-170](bugs/BUG-170-nested-popup-white-flash.md) | ✅ | ✅ | 第二个嵌套查词弹窗出现白屏一瞬 |
| [BUG-169](bugs/BUG-169-reader-scroll-skips-two-pages.md) | ✅ | ✅ | 阅读器滚轮/翻页有时一次翻两页（misaligned scroll 经 round 跳页） |
| [BUG-168](bugs/BUG-168-video-folder-import-no-recursion.md) | ✅ | ✅ | 导入视频文件夹显示无视频(非递归扫描+缺m2ts) |
| [BUG-167](bugs/BUG-167-nhk-pitch-glossary-not-pitch.md) | 🚧 | 🚧 | NHK发音辞典被读成释义词典（实为glossary格式·无pitch数据·非bug） |
| [BUG-166](bugs/BUG-166-mining-slow-serial-media.md) | ✅ | ✅ | 制卡慢（约 6 秒）+ 每张卡自动打 hibiki tag |
| [BUG-165](bugs/BUG-165-episode-subtitle-no-follow.md) | ✅ | ✅ | 播放列表换集字幕不自动跟随对应集 |
| [BUG-164](bugs/BUG-164-video-shortcuts-dead-after-overlays.md) | ✅ | ✅ | 视频快捷键失灵：设置/导入/点外部/全屏后空格等失效 |
| [BUG-163](bugs/BUG-163-desktop-card-crash-late-frame.md) | ✅ | ✅ | 桌面制卡闪退：WebView2 捕获帧迟到事件打进已拆除 delegate |
| [BUG-162](bugs/BUG-162-reader-restore-charoffset.md) | ✅ | ✅ | 书籍退出再进位置漂移（持久化恢复走粗粒度进度分数而非精确字符偏移） |
| [BUG-161](bugs/BUG-161-reader-focus-nav-switch-ignored.md) | ✅ | ✅ | 阅读器键盘/手柄焦点导航不跟随「键盘/手柄焦点导航」开关 |
| [BUG-160](bugs/BUG-160-server-enabled-persist.md) | ✅ | ✅ | 同步服务器开关每次启动重置为关闭 |
| [BUG-159](bugs/BUG-159-dictionary-clipboard-panel-overlap.md) | ✅ | ✅ | 外部查词文本面板不应覆盖查词结果 |
| [BUG-158](bugs/BUG-158-interconnect-remote-book-manual-download.md) | ✅ | ✅ | Hibiki互联无法下载对端独有书籍 |
| [BUG-157](bugs/BUG-157-interconnect-remote-video-url.md) | ✅ | ✅ | Hibiki互联远端视频URL被当成本地文件加载 |
| [BUG-156](bugs/BUG-156-sync-upload-content-no-auto-pull.md) | ✅ | ✅ | 自动同步书籍和有声书文件开关误拉远端独有内容 |
| [BUG-155](bugs/BUG-155-reader-exit-position.md) | ✅ | ✅ | 书籍退出重进仍回到上一页 |
| [BUG-154](bugs/BUG-154-yomitan-api-token-auth.md) | ✅ | ✅ | Yomitan API token authentication rejects compatible clients |
| [BUG-153](bugs/BUG-153-dictionary-pull-clears-query.md) | ✅ | ✅ | 查词结果下拉释放应清空搜索且保持输入态 |
| [BUG-152](bugs/BUG-152-reader-toc-chapter-jump.md) | ✅ | ✅ | 阅读器目录页偶发消失且继续读可能跳章节 |
| [BUG-151](bugs/BUG-151-floating-lyric-initial-theme.md) | ✅ | ✅ | 悬浮字幕首次开启先显示默认底色 |
| [BUG-150](bugs/BUG-150-floating-lyric-lock-control.md) | ✅ | ✅ | 悬浮字幕锁定位置误锁播放控制 |
| [BUG-149](bugs/BUG-149-book-card-sentence-audio-tail.md) | ✅ | ✅ | 书籍制卡整句音频句尾被截断 |
| [BUG-148](bugs/BUG-148-video-controls-width.md) | ✅ | ✅ | 视频底栏压缩不应只限定移动端 |
| [BUG-147](bugs/BUG-147-video-mobile-bottom-width.md) | ✅ | ✅ | 手机视频宽屏底栏不应丢失10秒跳转 |
| [BUG-146](bugs/BUG-146-android-popup-registrant-dev-plugin.md) | ✅ | ✅ | Android release 构建把 integration_test 注册进 popup 引擎 |
| [BUG-145](bugs/BUG-145-video-mobile-controls-no-more.md) | ✅ | ✅ | 手机视频控制条取消三点并压缩底栏按钮 |
| [BUG-144](bugs/BUG-144-audiobook-mining-audio.md) | ✅ | ✅ | 有声书查词制卡词条音频复用旧词且句子音频/句子上下文错位 |
| [BUG-143](bugs/BUG-143-floating-lyric-lock-icon.md) | ✅ | ✅ | 浮动歌词锁定态显示开锁图标 |
| [BUG-142](bugs/BUG-142-desktop-clipboard-foreground.md) | ✅ | ✅ | 桌面剪贴板自动查词在未开始真实搜索前抢前台 |
| [BUG-141](bugs/BUG-141-dictionary-popup-scroll-reset.md) | ✅ | ✅ | 查词弹窗下次查词滚动位置未重置 |
| [BUG-140](bugs/BUG-140-interconnect-live-export-invalid-items.md) | ✅ | ✅ | Hibiki互联导出书籍包结构错误且有声书列表暴露孤儿行 |
| [BUG-139](bugs/BUG-139-focus-popup-navigation.md) | ✅ | ✅ | 查词弹窗焦点系统跳过 header 按钮且 reader caret 绕过总开关 |
| [BUG-138](bugs/BUG-138-sync-server-note-padding.md) | ✅ | ✅ | 同步服务端提示卡底部留白过多 |
| [BUG-137](bugs/BUG-137-interconnect-sync-not-visible.md) | ✅ | ✅ | Hibiki互联同步后手机端内容不刷新且失败缺少明细 |
| [BUG-136](bugs/BUG-136-reader-esc-after-gesture-pageturn.md) | ✅ | ✅ | 翻页(手势/滚轮)后 ESC 不退出书籍 |
| [BUG-135](bugs/BUG-135-video-warm-popup-eats-touches.md) | ✅ | ✅ | 手机热WebView吞掉视频控制条触摸（顶栏/底栏点了没反应） |
| [BUG-134](bugs/BUG-134-video-mobile-topbar-overflow.md) | ✅ | ✅ | 手机视频顶栏竖屏溢出（自适应布局） |
| [BUG-133](bugs/BUG-133-video-subtitle-drag-noop.md) | ✅ | ✅ | 视频画面拖入字幕无反应 |
| [BUG-132](bugs/BUG-132-video-playlist-subtitle-lost.md) | ✅ | ✅ | 退出后导入的字幕未绑定视频丢失 |
| [BUG-131](bugs/BUG-131-video-import-keyboard-focus.md) | ✅ | ✅ | 导入字幕后键盘快捷键失灵 |
| [BUG-130](bugs/BUG-130-video-tap-pause.md) | ✅ | ✅ | 视频点击屏幕不暂停 |
| [BUG-129](bugs/BUG-129-popup-nested-covers-word.md) | ✅ | ✅ | 嵌套查词弹窗遮挡被查的词 |
| [BUG-125](bugs/BUG-125-ruby-highlight-mask-erase.md) | ✅ | ✅ | 高亮遮挡振假名/基字 + 查词音频重叠双重高亮 |
| [BUG-124](bugs/BUG-124-android-ffmpegkit-launch-crash.md) | ✅ | ✅ | Android 16 启动闪退：ffmpeg_kit 原生库不兼容 API 36 |
| [BUG-123](bugs/BUG-123-vertical-ruby-lookup-highlight-overflow.md) | ✅ | ✅ | 竖排查词高亮溢出到振假名列(双重高亮) |
| [BUG-122](bugs/BUG-122-pgs-graphic-sub.md) | ✅ | ✅ | PGS图形内封字幕标错内嵌+点了转圈/打不开 |
| [BUG-121](bugs/BUG-121-exit-video-redscreen.md) | ✅ | ✅ | 退出视频闪红屏（deactivate 期根 Overlay 浮层重建做失效祖先查找） |
| [BUG-120](bugs/BUG-120-fullscreen-episode-switch.md) | ✅ | ✅ | 全屏下切集黑屏 00:00 + 左上标题不刷新（media_kit 全屏独立路由快照） |
| [BUG-119](bugs/BUG-119-log-panel-select-scroll.md) | ✅ | ✅ | 日志页（错误日志/调试日志）按住鼠标选区想上滑复制时视口被拽回 |
| [BUG-118](bugs/BUG-118-anki-gaiji-card-image-missing.md) | ✅ | ✅ | 视频/书内查词制卡：词义外字(gaiji)图在 AnkiConnect 卡片上不显示 |
| [BUG-117](bugs/BUG-117.md) | ✅ | ✅ | 书内跳转超链接点击「只加遮罩、不跳转」（Windows fork 不触发 shouldOverrideUrlLoading） |
| [BUG-116](bugs/BUG-116.md) | ✅ | ✅ | gamepads_windows 手柄插件 teardown 崩溃 + 后台线程调 channel |
| [BUG-115](bugs/BUG-115.md) | ✅ | ✅ | texthooker WebSocket 连接失败异常逃逸 zone（错误日志刷屏） |
| [BUG-114](bugs/BUG-114.md) | ✅ | ✅ | 桌面剪贴板被占用时未捕获 PlatformException 逃逸 zone |
| [BUG-113](bugs/BUG-113.md) | ✅ | ✅ | 查词点制卡按钮闪退（Windows，看视频/有声书时高频） |
| [BUG-112](bugs/BUG-112.md) | ✅ | ✅ | 有声书暂停后点「前进/后退」(按句模式) 会跳两次（下一句跳回当前句、上一句乱跳） |
| [BUG-111](bugs/BUG-111.md) | ✅ | ✅ | 桌面端放大「界面大小」后进阅读器，正文初始只铺半边（需手动 resize 才铺满） |
| [BUG-110](bugs/BUG-110.md) | ✅ | ✅ | 竖排书有声书跟随/查词高亮在振假名(ruby)字上出现深色带遮字 |
| [BUG-109](bugs/BUG-109.md) | ✅ | ✅ | 阅读器切换主题/字体时正文「翻页」（当前阅读位置跳到相邻页） |
| [BUG-108](bugs/BUG-108.md) | ✅ | ✅ | 查词弹窗义项里的振假名(ruby)与漢字重叠 |
| [BUG-107](bugs/BUG-107.md) | ✅ | ✅ | 查词弹窗点图片放大后关不掉 |
| [BUG-106](bugs/BUG-106.md) | ✅ | ✅ | 桌面端视频播放鼠标光标不自动隐藏 |
| [BUG-105](bugs/BUG-105.md) | ✅ | ✅ | 视频字幕把 ASS 标签当文本显示（`{\an8}` 等控制码漏出），应解析渲染其语义 |
| [BUG-104](bugs/BUG-104.md) | ✅ | ✅ | 大容器（27GB BluRay REMUX）切换内嵌字幕「点了没切换过去」 |
| [BUG-103](bugs/BUG-103.md) | ✅ | ✅ | 视频统计纵坐标恒显示「0m 0m 0m 0m 0m」（观看时长不足 1 分钟时被整除成 0） |
| [BUG-102](bugs/BUG-102.md) | ✅ | ✅ | 视频播放页有两条顶栏（Scaffold AppBar + media_kit 视频内顶栏），重复无意义 |
| [BUG-101](bugs/BUG-101.md) | ✅ | ✅ | 点「立即同步」时若已有后台同步在跑，只弹「同步进行中」吐司、不显示进度条 |
| [BUG-100](bugs/BUG-100.md) | ✅ | ✅ | 阿拉伯语（及一切空格分词语言）查词把单词从中间砍出无关词头：搜 "أمنيات العيد" 出来 "أم"(母亲) |
| [BUG-099](bugs/BUG-099.md) | ✅ | ✅ | 阅读器翻页方向键不跟随阅读方向（竖排 RTL 书「下一页」错绑成右箭头） |
| [BUG-098](bugs/BUG-098.md) | ✅ | ✅ | 查词弹窗遮挡被查的词（空间不足时弹窗顶边被拉到选区之上） |
| [BUG-097](bugs/BUG-097.md) | ✅ | ✅ | 书内跳转超链接点击后白屏、不跳转（内部链接被当外部链接交给系统浏览器） |
| [BUG-096](bugs/BUG-096.md) | ✅ | ✅ | 书内设置（宽窗 master-detail）整张一块滚动、左父菜单不固定 |
| [BUG-095](bugs/BUG-095.md) | ✅ | ✅ | 视频里查词仍每次白屏（白屏≈发音音频时长）：视频走另一套弹窗系统，BUG-093 没覆盖到 |
| [BUG-094](bugs/BUG-094.md) | ✅ | ✅ | 视频 tab 页头标题字号 / 动作按钮位置与书架、词典不统一 |
| [BUG-093](bugs/BUG-093.md) | ✅ | ✅ | 阅读器/视频查词弹窗每次都先「白屏一下」再出内容（每次查词都冷启动 WebView） |
| [BUG-092](bugs/BUG-092.md) | ✅ | ✅ | 宽屏设置：详情面板设置项少时整体垂直居中（应靠上） |
| [BUG-091](bugs/BUG-091.md) | ✅ | ✅ | 制卡偶发「Write failed errno 10053」失败（Anki 正常）：陈旧 keep-alive 连接上 addNote 不重试 |
| [BUG-090](bugs/BUG-090.md) | ✅ | ✅ | Windows 启动时「系统主题」不吃系统主题色（恒落到硬编码 teal，从不跟随 OS 强调色） |
| [BUG-089](bugs/BUG-089.md) | ✅ | ✅ | 制卡（Anki 导出）失败时原因全丢：toast 只显示通用「导出卡片失败」、错误日志页也查不到 |
| [BUG-088](bugs/BUG-088.md) | ✅ | ✅ | 书籍 epub 内容从不上传到云端（磁盘无 .epub，`epubPath` 是纯文件名恒不存在） |
| [BUG-087](bugs/BUG-087.md) | ✅ | ✅ | Google Drive 同步大文件「进度一点没动 / 超时 / 永远传不完」（单次 multipart 而非分块续传） |
| [BUG-086](bugs/BUG-086.md) | ✅ | ✅ | 同步进度里出现「不存在的词典」+ 内网同步特别慢（词典暂存区孤儿被反复重拉） |
| [BUG-085](bugs/BUG-085.md) | ✅ | ✅ | Hibiki 互联服务端：切出「同步与备份」界面就把服务端关掉了 |
| [BUG-084](bugs/BUG-084.md) | ✅ | ✅ | 本机作为 Hibiki 服务端时点「立即同步」误报「请先设置同步后端」 |
| [BUG-083](bugs/BUG-083.md) | ✅ | ✅ | 同步进行中弹出/打开「本地 vs 远端」对比会打断同步、并卡加载甚至连接超时 |
| [BUG-082](bugs/BUG-082.md) | ✅ | ✅ | 批量导入词典时每个失败项阻塞约 3 秒、无统一汇总 |
| [BUG-081](bugs/BUG-081.md) | ✅ | ✅ | 视频运行时手动加载字幕后，重进视频字幕丢失、要再手动加载 |
| [BUG-080](bugs/BUG-080.md) | ✅ | ✅ | 查词弹窗渲染慢（WebView 冷加载串行排在 FFI 查询之后） |
| [BUG-079](bugs/BUG-079.md) | ✅ | ✅ | 某些日文 EPUB（Kadokawa/BookWalker 导出）正文整页空白 |
| [BUG-078](bugs/BUG-078.md) | ✅ | ✅ | 非第一个词典/音频来源无法拖到第一位（等高行的拖拽中点判定漏掉索引 0） |
| [BUG-077](bugs/BUG-077.md) | ✅ | ✅ | 制卡「+」点击后永久卡在加号、无任何提示（查词浮窗） |
| [BUG-076](bugs/BUG-076.md) | ✅ | ✅ | .m3u8/.m3u 播放列表无法拖动导入（桌面拖放被静默忽略） |
| [BUG-075](bugs/BUG-075.md) | ✅ | ✅ | 降级（旧版装到新版之上）路径在 foreign_keys=ON 下 DROP 表崩溃 + 非原子半删毁库 |
| [BUG-074](bugs/BUG-074.md) | ✅ | ✅ | 视频字幕播放完不消失，一句播完到下一句开始前一直挂着 |
| [BUG-073](bugs/BUG-073.md) | ✅ | ✅ | TrueHD 音轨的电影（及有声书）播放无声音（全平台 media_kit libmpv 缺 TrueHD 解码器） |
| [BUG-072](bugs/BUG-072.md) | ✅ | ✅ | 视频查词暂停后，关闭查词窗不自动续播 |
| [BUG-071](bugs/BUG-071.md) | ✅ | ✅ | 视频切换「内封字幕」无字幕显示，外挂字幕正常 |
| [BUG-070](bugs/BUG-070.md) | ✅ | ✅ | 桌面端（Windows/media_kit）拖动有声书播放速度滑条闪退（进程级崩溃） |
| [BUG-069](bugs/BUG-069.md) | ✅ | ✅ | 查词弹窗「从本句播放」跨多章，书籍文字第一次只跟一章、第二次才到位 |
| [BUG-068](bugs/BUG-068.md) | ✅ | ✅ | Windows（及所有 Material 平台）中文等非日语 UI 字体发怪：整个 app 界面被钉死用日语字体 + ja locale 渲染，汉字显示成日文字形 |
| [BUG-067](bugs/BUG-067.md) | ✅ | ✅ | 桌面端（Windows）拖动重排必须长按左键等 ~500ms 才生效（词典 / 音频源 / 字体 / 同步 URL 列表），鼠标按住即拖不响应 |
| [BUG-066](bugs/BUG-066.md) | 🚧 | ✅ | 一次性导入大量词典（~50 本）整个 app 崩溃 |
| [BUG-065](bugs/BUG-065.md) | ✅ | ✅ | 桌面端 Anki「获取牌组/模型」秒报错 `Cannot connect to AnkiConnect: ClientException with SocketException: Write failed (errno=10053)`（常驻 http.Client 复用 keep-alive 死连接） |
| [BUG-064](bugs/BUG-064.md) | ✅ | ✅ | 导出本地备份时 UI 卡死「未响应」+ 备份里根本没有 epub 书籍/有声书文件（同步 ZipEncoder 在 UI isolate 全内存压缩；备份只打 db） |
| [BUG-063](bugs/BUG-063.md) | ✅ | ✅ | Google Drive 同步在 access token 过期约 1 小时后报 `同步错误：Access was denied (... error="invalid_token")`，自动刷新永不触发，需手动重登 |
| [BUG-062](bugs/BUG-062.md) | ✅ | ✅ | 阅读器有声书场景下按空格翻页（应为播放/暂停） |
| [BUG-061](bugs/BUG-061.md) | ✅ | ✅ | 「从本句播放」音频先跳到音频开头→章节开头→才到正确位置（三段跳） |
| [BUG-060](bugs/BUG-060.md) | ✅ | ✅ | 有声书音频高亮随阅读累积偏移（~1 万字处偏 2 字） |
| [BUG-059](bugs/BUG-059.md) | ✅ | ✅ | 导入文件夹词典时被「强制 ZIP64」打包的词典报 `Exception: unsupported format or failed to open file`（native 手写 ZIP 解析器不支持 per-entry ZIP64 扩展字段） |
| [BUG-058](bugs/BUG-058.md) | ✅ | ✅ | 词典管理某类型 tab 无该类型词典时的空状态样式与「完全无词典」不一致（左对齐灰卡 vs 居中带图标提示） |
| [BUG-057](bugs/BUG-057.md) | ✅ | ✅ | wty-ja-en 等 Wiktionary 非词目（non-lemma / alt-of）释义显示成乱码 `时Hyōgai时alt-of时alternative时kanji`（未识别的 `[词, [标签]]` 数组 glossary 被平坦化成无间隔裸文本） |
| [BUG-056](bugs/BUG-056.md) | ✅ | ✅ | 视频制卡（及 Windows 阅读器/词典制卡）不带单词发音音频（Anki 媒体落库路径漏判 Windows 盘符本地路径，与 BUG-046 同源） |
| [BUG-055](bugs/BUG-055.md) | ✅ | ✅ | 调整界面大小后，视频内查词弹窗的字发糊（查词浮层在缩放小画布栅格化再被拉大） |
| [BUG-054](bugs/BUG-054.md) | ✅ | ✅ | 调整「界面大小」后词典查词结果文字发糊（词典 WebView 漏接界面缩放中和器，与阅读器 BUG-039 同因） |
| [BUG-053](bugs/BUG-053.md) | ✅ | ✅ | 导入本地音频后「没了」/不生效（「管理音频来源」对话框导入只入内存，仅底部「关闭」按钮才落盘，点遮罩/返回退出即丢失） |
| [BUG-052](bugs/BUG-052.md) | ✅ | ✅ | 词典弹窗里词典名（折叠条 `▼` 标签）显示成一堆乱码 `▼������`（native `add_dict` 对 glaze 零拷贝 `string_view` 的 use-after-free） |
| [BUG-051](bugs/BUG-051.md) | ✅ | ✅ | app 外查词弹窗的「下钻子弹窗好小」+「横滑关闭子弹窗会把整张卡片一起平移」（嵌套层复用阅读器小浮卡 + 外层 Listener 横滑冒泡） |
| [BUG-050](bugs/BUG-050.md) | ✅ | ✅ | Windows 批量导入词典中途报 `PathAccessException: Rename failed … (OS Error: 拒绝访问。, errno = 5)`（AV/索引器瞬时锁住刚写盘的词典目录，发布 rename 失败） |
| [BUG-049](bugs/BUG-049.md) | ✅ | ✅ | 「本地 vs 远端」对比框总有一条「可下载」却永远下不下来（远端文件夹只剩同步元数据、无 .epub 内容） |
| [BUG-048](bugs/BUG-048.md) | ✅ | ✅ | 设置页文本框（Anki 设置 Host 等）聚焦后按「↓」焦点向上跳而非到下一行（设置文本框没注册成方向导航锚点） |
| [BUG-047](bugs/BUG-047.md) | ✅ | ✅ | 安卓端谷歌云盘「检查账户」显示「未登录」/「已登录」却没有账户名（移动端从不 signInSilently 恢复会话） |
| [BUG-046](bugs/BUG-046.md) | ✅ | ✅ | Windows 上查词点「♪」播放本地音频没声音、按钮变「✕」（播放分发漏判 Windows 盘符路径） |
| [BUG-045](bugs/BUG-045.md) | ✅ | ✅ | Windows 上导入日文命名词典 / 含日文名的推荐词典报「unsupported format or failed to open file」（native 把 UTF-8 路径当 ANSI 解码） |
| [BUG-044](bugs/BUG-044.md) | ✅ | ✅ | 词典管理页长按拖拽重排时拖拽浮层向右下漂移、飞离原位（界面缩放下 SDK ReorderableListView 坐标错配） |
| [BUG-043](bugs/BUG-043.md) | ✅ | ✅ | 阅读器内按 Esc / 手柄 B 不退出书籍，反而切换底栏（Esc 被「切底栏」抢占） |
| [BUG-042](bugs/BUG-042.md) | ✅ | ✅ | 手机阅读器设置弹窗「布局与显示」子页没法上下滑动（嵌入式 shrinkWrap ListView 吃掉触摸拖动） |
| [BUG-041](bugs/BUG-041.md) | ✅ | ✅ | 「Local vs Remote」对比对话框点 Apply 不下载远端独有书 |
| [BUG-040](bugs/BUG-040.md) | ✅ | ✅ | 点「编辑书籍 CSS」画面卡好久才出来（initState 在 UI 线程同步递归遍历整个解压书目录） |
| [BUG-039](bugs/BUG-039.md) | ✅ | ✅ | 放大「界面大小」后阅读器正文/划词弹窗/选区高亮发糊 |
| [BUG-038](bugs/BUG-038.md) | ✅ | ✅ | 桌面端书架卡片只能长按弹上下文菜单，鼠标右键无效（PC 用户惯例是右键） |
| [BUG-037](bugs/BUG-037.md) | ✅ | ✅ | 设置「同步与备份」页手机触摸上下滑动会跳跃 |
| [BUG-036](bugs/BUG-036.md) | ✅ | ✅ | 手机端谷歌云盘「立刻同步」开有声书文件/词典同步时 OOM 闪退 + UI 卡死 |
| [BUG-035](bugs/BUG-035.md) | ✅ | ✅ | Hibiki 互联：主机可达却报「No reachable Hibiki server address」（新开启服务器从未创建 WebDAV 根目录） |
| [BUG-034](bugs/BUG-034.md) | ✅ | ✅ | 谷歌云盘（Google Drive 同步）桌面端重启后掉登录 |
| [BUG-033](bugs/BUG-033.md) | ✅ | ✅ | 书架右上图标按钮按方向键「下」焦点跳到左侧导航栏（而非下方内容） |
| [BUG-032](bugs/BUG-032.md) | ✅ | ✅ | 歌词模式播放中进程被杀，音频进度归零 |
| [BUG-031](bugs/BUG-031.md) | ✅ | ✅ | 有声书音量调完退出重开书后不保存（恒回 1.0） |
| [BUG-030](bugs/BUG-030.md) | ✅ | ✅ | 「管理音频来源」对话框里光标停在 URL 输入框时按方向键上下移不动焦点 |
| [BUG-029](bugs/BUG-029.md) | ✅ | ✅ | 「管理音频来源」本地库行「调整」按钮与开关列错位 + 缩放后长按拖拽排序飞出屏幕 |
| [BUG-028](bugs/BUG-028.md) | ✅ | ✅ | 阅读器快捷设置弹窗底部动作行右侧溢出 3.3px（RenderFlex overflow） |
| [BUG-027](bugs/BUG-027.md) | ✅ | ✅ | 有声书进度区「音频总长度」恒显示 0 |
| [BUG-026](bugs/BUG-026.md) | ✅ | ✅ | 快速连点底栏「调整」会弹出两个面板（重入无守卫） |
| [BUG-025](bugs/BUG-025.md) | ✅ | ✅ | 固定布局 EPUB 封面（SVG）在阅读器里右贴边不居中、且无法点击放大 |
| [BUG-024](bugs/BUG-024.md) | ✅ | ✅ | 阅读器底栏「调整」面板打开慢半拍（开面板前空跑设置同步风暴） |
| [BUG-023](bugs/BUG-023.md) | ✅ | ✅ | 阅读器内调整字体大小后页面错位、最上一行被裁切 |
| [BUG-022](bugs/BUG-022.md) | ✅ | ✅ | 调大/调小界面大小后点不到底栏（及右侧）按钮——缩小时整片命中死区 |
| [BUG-021](bugs/BUG-021.md) | ✅ | ✅ | 反转阅读器底栏把 ⏮⏯⏭ 前进后退也镜像了，方向操作颠倒 |
| [BUG-020](bugs/BUG-020.md) | ✅ | ✅ | 阅读器切换底栏时 `_chromeFocusScope.nextFocus()` 空指针崩（scheduler 异常） |
| [BUG-019](bugs/BUG-019.md) | ✅ | ✅ | Windows 上打开「带有声书的 EPUB」阅读器永久白屏（内容空白、窗口可动） |
| [BUG-018](bugs/BUG-018.md) | ✅ | ✅ | 词典弹窗字级光标焦点环落在空盒子/细条上（与图标错位） |
| [BUG-017](bugs/BUG-017.md) | ✅ | ✅ | 歌词模式当前行被放大后溢出左右边框、文字贴边裁切 |
| [BUG-016](bugs/BUG-016.md) | ✅ | ✅ | 同步设置「立即同步/导出/导入」手柄键盘到不了，Compare Data 按下跳到左侧导航 |
| [BUG-015](bugs/BUG-015.md) | ✅ | ✅ | 外观设置「反转底栏方向」开关按左键焦点跳到「主题」色块 |
| [BUG-014](bugs/BUG-014.md) | ✅ | ✅ | 同步对比对话框把「良性跳过」误报成「同步错误：<书名>」 |
| [BUG-013](bugs/BUG-013.md) | ✅ | ✅ | 非 Android 平台「更新」设置是可见但失效的死开关 |
| [BUG-012](bugs/BUG-012.md) | ✅ | 🚧 | md3 静态守卫扫已删除的 `_buildRailLeading()`（stale 测试，非产品 bug） |
| [BUG-011](bugs/BUG-011.md) | ✅ | ✅ | 手柄屏幕键盘「右」键落到右下对角键而非同行邻居 |
| [BUG-010](bugs/BUG-010.md) | ✅ | ✅ | 错误日志通知器在无绑定时抛异常，反噬「损坏 JSON 优雅降级」 |
| [BUG-009](bugs/BUG-009.md) | ✅ | ✅ | 桌面端「外观→iOS(Cupertino)」设置页崩坏：三栏拥挤 + 右下角 RenderFlex 溢出 + 无返回出口 |
| [BUG-008](bugs/BUG-008.md) | ✅ | ✅ | 外观设置「设计系统/深色模式」分段选项位置错乱、右侧选项被切掉 |
| [BUG-007](bugs/BUG-007.md) | ✅ | ✅ | 有声书「遇到图片暂停播放几秒」开了无效（假功能） |
| [BUG-006](bugs/BUG-006.md) | ✅ | ✅ | 改 String 型 segmented 设置（书写方向/视图模式/振假名/跨页）渲染器崩溃 |
| [BUG-005](bugs/BUG-005.md) | ✅ | ✅ | 阅读器 live 设置 hook 异步异常逃逸 zone |
| [BUG-004](bugs/BUG-004.md) | ✅ | ✅ | 设置页向下滑动会自动跳回上面，得再滑一下 |
| [BUG-003](bugs/BUG-003.md) | ✅ | ✅ | 阅读器竖排模式下部分文本显示在刘海/notch 区域 |
| [BUG-002](bugs/BUG-002.md) | ✅ | ✅ | 阅读器切章时底栏（bottom chrome）闪烁 |
| [BUG-001](bugs/BUG-001.md) | ✅ | ✅ | 给书本打标签后封面展示异常 |

<!-- BUGS-INDEX:END -->