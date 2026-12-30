# PR 2 本地检查点（未完成，尚不能编译）

## 已完成
- 独立工作树 /workspace/fushi-wt/background-mining，分支 feat/immediate-popup-close-background-mining。创建时已 fetch 并验证 hajisensai/Fushi develop 为 8cb267190a384c129241712f51a5fbacb807b150，工作树干净，PR 1 的 ed550195cd 不在祖先链中。已用 setup_worktree.ps1 -SkipBootstrap 初始化。保留 /workspace/Fushi 的 work 和 ../advanced 的 fix/advanced-mining-manual-dismiss。
- 已读 AGENTS.md、CLAUDE.md、fushi/CLAUDE.md、指定实现、BUG-2627/2634/4371 和 PR #1608/#3140。视频普通新建已有 queuedLanding、后台跟踪和重试。阅读器原先排到队首才读草稿，弹窗过早关闭会丢失上下文。
- 中断时仅有三份 Dart 草稿。reader_fushi/mining.part.dart 与 reader_fushi_page.dart 正在把输入捕获移到 SerialTaskQueue 之前并冻结历史来源。mining_destination_choice_anki_repository.dart 正在拆分去向预检。尚未整合或审查，务必先查 git diff HEAD^ HEAD。

## 恢复顺序
1. 在上述 PR 2 工作树执行 git status -sb 和 git log -2，确认分支后继续。不要重建分支、重置或引入 PR 1。提交身份使用 git -c user.name=MaulRiN -c user.email=340924415+MaulRiN@users.noreply.github.com commit。当前用户要求仅本地保存，不推送、不开 PR。
2. 首先补齐缺失的 fushi/lib/src/mining/popup_mine_task.dart 和阅读器草稿未定义的类型/方法。计划用请求独立的 runZoned 作用域跟踪最终 Future，提供静态 accept()、captureOrigin() 返回 bool Function()、mediaReady() 返回 Future<void>。accept 幂等，仅在所有决定完成且任务持有独立输入后触发，非弹窗调用无副作用。保留原 Future<MinePopupResult> 传递真实结果。补齐 anki/popup_mining_settings.dart，冻结有效配置、映射、去向和权限，取消选择保留原 hold 语义且禁止触发关窗。
3. 在 dictionary_popup_webview、dictionary_page_mixin、base_source_page、dictionary_popup_layer 和独立/全局查词宿主接线。先捕获原文档、条目和 lookupSession/代次，预检后复核。先关联原查词事件再经 closePopupAfterAcceptedMine 和 applyAfterMiningPopupAction 执行偏好。仅操作原弹窗和原暂停标记，完成阶段不关窗、不续播。词典媒体缓存由任务持有，写卡前 await。检查 popup.js 在异步查重和组包期间换词的竞态，改 JS 时同步两份镜像。
4. 用户已确认覆写在确认并安全接收后立即执行偏好，仍返回真实结果。高级制卡保持各模块当前自动关闭时序，勿改手动关闭。保留 ConfirmMineRoundTrip 的超时解除与 payload 消费分离，WebView 消失后仍由 Dart 任务收尾。区分新增重复、覆写、仅查看、取消、来源回看字段确认、OCR 框选。拒绝或取消不关窗。
5. 完成漫画原页、分镜、裁图、打码、音频快照和清理；PDF、音乐、游戏、普通查词、外部浮窗、视频覆写也需接入。保留视频已有后台及延后模式。冻结句子、选区、草稿、音轨、帧、配置和来源，避免旧任务清新草稿。保留 MineFailureNotice、重试、撤销、统计与历史，不能把内存排队当作已保存。通过 i18n_sync.dart 更新现有 lookup_after_mining_hint 和播放提示，保持默认值与选项。
6. 补 Completer 控制的测试，覆盖三种偏好、手动暂停、成功失败、连续请求和新弹窗、上下文/媒体、重复覆写取消、高级制卡及资源释放。同步更新阅读器时序守卫。格式化并运行定向测试，设备可用时复测。交付前移除此临时进度文件并准备英文 PR 描述。原拟标题为 feat(mining): apply popup closing preferences immediately and complete card creation in the background。

## 验证与限制
- 仅在未修改的上游基线上运行 cd fushi && node test/utils/misc/popup_asset_behavior_test.js，退出码 0。未测试当前草稿，未添加新测试，未格式化。
- /tmp/flutter 为 3.50.3 源码，缺 Dart SDK。官方 storage.googleapis.com 下载返回 403，Cloud 环境策略不允许添加此域名。未解析 workspace 依赖。PowerShell 在 /tmp/ps/opt/microsoft/powershell/7/pwsh，使用 HOME=/tmp/fushi-home。SDK 可用后按仓库规则 bootstrap，并从 fushi/ 运行 dart tool/heavy.dart -- flutter test <定向测试文件> --no-pub。未发现 adb、模拟器或 KVM。Flutter 与设备验证均未完成。
