## BUG-6989 · 词典更新后别的设备收不到新版，旧版越堆越多
- **报告**：2026-12-31（反馈 ZHr8nhs8vF，拍板选 a：同名的按版本换新；改名更新的记下「谁替代了谁」，装好新版再删旧版）
- **真实性**：✅ 真 bug。`fushi/lib/src/sync/sync_orchestrator/dictionaries.part.dart` 的云盘与互联两条词典同步都只比名字（`computeKeyUnionDiff` / `remoteNames.contains`）：名字带日期的词典更新后是另一个名字，新旧两份都留在云端、另一台装上新版也不删旧的；名字不变的新版被当成「已有」，永远传不上去。根因是同步里没有「版次」这个概念：本机更新时也没记下换掉了哪一份。另外 `SyncAssetPackageService.importDictionaryPackage` 同名导入是往旧目录上摊新文件，真换新会留下旧索引。
- **[x] ① 已修复** — 版次收在 `packages/fushi_engine/lib/dictionary/dictionary_edition.dart` 一处：版本号、`index.json` 摘要、来源内容摘要、替代记录，随 `metadataJson` 走（不改表结构、包格式不变）。先后只认替代记录和写法相同的版本号，分不出就两边不动并在结果里列名。本机更新、同步拉取、互联推送、服务端导入都走 `DictionaryInstall.run`：新本完整落地并提交后才删旧本，失败回到旧本。删旧版要替代记录点名且 `index.json` 摘要相同。云盘用旁注 `<名>~<标识>-<字节数>.fushidictedition` 承载版次，老版本列举时看不见它；互联用能力位 `dictionaryEditions`，老 host 不推同名新版。
- **[x] ② 已加自动化测试** — `packages/fushi_engine/test/dictionary/dictionary_edition_test.dart`（先后、删除判据、搬运计划、摘要）；`fushi/test/sync/dictionary_edition_sync_test.dart`（云盘与真实互联 host 两条通道：改名更新、同名更新、跳过几版的离线设备、撞名的用户词典不删、同版本不同内容不动、老版本传的包、空包不能换掉好的）。
- **备注**：词典同步仍是用户手动点「词典 · 传输」才跑（BUG-2762 的决定，未改）。这一版之前已经堆在云端 / 设备上的旧版没有替代记录，不会自动清。
