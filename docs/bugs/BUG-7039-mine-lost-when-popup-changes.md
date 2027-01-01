## BUG-7039 · 点制卡后马上关弹窗或查下一个词，这张卡没做成也没有提示
- **报告**：2027-01-01（来自外部 PR #6208 的诉求，复核时确认）
- **真实性**：✅ 真 bug。点「+」之后还有查重、量图、取音几个等待（`tools/popup/src/00-core.js` 制卡按钮 onclick → `buildMinePayload`），其间：
  - 页面按词条下标回读 `window.lookupEntries` / 选区 / 词典选择，换了词就读到后来那个词；
  - 关弹窗时承载查重与组包的页面被拆（`dictionary_popup_controller.dart` 停驻上限、低内存即拆），桥调用随之消失，宿主从没收到请求，也就没人报失败；
  - 宿主的制卡输入（句子、卡图、音频区间）到内容送达才取，关窗 / 续播后已经变了。
- **[x] ① 已修复** — 点下那一刻页面冻结词条输入（`freezeMineInputs`），同时经 `mineSubmission` 桥用随机标识在宿主登记，宿主用既有的 `createMiningHandoff` / `AdvancedMineFields.inputsOf` 冻结自己的输入；弹窗栈把还没送出内容的页面停驻到送完；送不出来的明确报失败。「制卡后关弹窗 / 续播」改在确定直接制卡时就收（高级制卡等自己的窗口关掉后一起收）；阅读器补上「制卡中」提示。
- **[x] ② 已加自动化测试** — `test/utils/misc/popup_asset_behavior_test.js`（查重期间换词）、`test/pages/mine_entry_by_index_overrides_test.dart`、`test/pages/mine_submission_parks_realm_test.dart`、`test/lookup/overlay_mine_tickets_test.dart`、`test/widgets/mine_notice_stack_test.dart`、`test/reader/reader_mining_race_guard_test.dart`
- **备注**：安卓应用外查词窗（`:popup` 进程）不提前关窗：窗口一关进程里就没有 Activity / 服务，系统可能冻结或杀掉它，卡会丢；那里仍等卡写完再关。真机未复测。
