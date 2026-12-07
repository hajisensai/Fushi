## BUG-5928 · ankidroid-parallel-build-deck-ignored
- **报告**：2026-12-01（用户：社区反馈——kuma3 Anki 制卡成功，但卡总进「Default」，Fushi 里选的「Mining」等卡组都不生效；笔记类型正确）
- **真实性**：✅ 真 bug，在 Fushi，不在 kuma3；影响所有走 `DirectAnkiProvider` 的安装（kuma3 与全部 AnkiDroid 并行版 `com.ichi2.anki.a`…），主包 `com.ichi2.anki` 不受影响。
  根因 `fushi/android/app/src/main/java/app/fushi/reader/DirectAnkiProvider.java` `addNote`（修复前）：把卡组当 `?deckId=`
  query 参数挂在单条 `insert(notes)` 上。provider 只在 `bulkInsert` 里读 `DECK_ID_QUERY_PARAM`
  （AnkiDroid 与 Pedrubik2000/kuma3-anki-app 的 `provider/CardContentProvider.kt` 相同），单条 `insert` 一律
  `col.addNote(newNote, newNote.notetype.did)`，卡落进笔记类型自己的卡组（通常 Default）。主包走的上游 AAR
  `AddContentApi.addNote`（Anki-Android-2.17alpha14，反编译核对）是两步：插笔记后对 `notes/<nid>/cards/<ord>`
  逐张 update `deck_id`——手写副本漏了第二步。
  同类盘点（把 `DirectAnkiProvider` 每个方法与 AAR 逐一对照）另发现：
  - `getModelName` / `getDeckName` 走 `models/<id>` / `decks/<id>` 单查；AAR 是查全表再取，不存在返回 `null`。
    provider 对不存在的笔记类型 id 直接抛（`notetypes.get(id)!!`；卡组单查回空 cursor，结果碰巧对），而 `AnkiDroidHelper.findModelIdByName` /
    `findDeckIdByName` 的契约正是「`null` = 旧 id 失效、退回按名字找」。眼下 `storeModelReference` /
    `storeDeckReference` 无调用方、旧 id 恒为 -1，所以是潜伏的，没有用户可见症状。
  - `AnkiChannelHandler.dispatch` 后台执行器的兜底 catch 恒回 `ANKI_PROVIDER_ERROR`；`addNote` 分支只接
    `IllegalStateException`，制卡时「collection is not available」走兜底，Dart 侧
    `AnkiRepository.classifyPlatformError` 认不出，用户看到英文原文而不是已有的本地化提示。
  其余方法（查重 csum / 首字段比对、建笔记类型 + 模板、改字段 / 标签、删笔记、字段列表）与 AAR 等价；AAR 的
  `Utils.joinTags` 里替换空格的结果被丢弃（无效），两边都按空格拼接，不算差异。
- **[x] ① 已修复** — `DirectAnkiProvider.addNote` 改为与 AAR 同一套两步（插入后 `moveNoteCardsToDeck` 逐张改卡组，
  卡查不出来返回 `null`，与 AAR 一致）；`getModelName` / `getDeckName` 改从全表取（不存在返回 `null`）；
  `dispatch` 兜底改用同一个 `providerErrorCode` 分类（参数放宽为 `Throwable`）。
- **[x] ② 已加自动化测试** — `fushi/test/android/direct_anki_provider_contract_test.dart`：在 JVM 上编译生产
  `DirectAnkiProvider`，对着按真实 `CardContentProvider` 语义写的假 provider 跑（单条 insert 忽略 `deckId`、
  卡 update 才移卡组、未知笔记类型 id 抛），断言两张卡都进所选卡组、过期 id 读成 `null`；修复前前两个场景红（卡在卡组 1、过期笔记类型 id 抛 NPE），
  卡组场景只钉契约（真实 provider 对未知卡组 id 回空 cursor，修复前后都对）。
  `fushi/android/app/src/test/kotlin/app/fushi/reader/AnkiChannelHandlerErrorCodeTest.kt` 咬住兜底分类。
- **备注**：实机验证（2026-12-02，x86_64 模拟器）：探针 APK 内嵌本分支生产 `DirectAnkiProvider` 原文，对真实
  AnkiDroid 2.26.0alpha16 parallel.A（`com.ichi2.anki.a`，与 kuma3 同一代 `CardContentProvider`）跑：修复前写法
  卡进 Default（deck 1），修复后进所选 Mining；过期笔记类型 id 读成 `null`；AnkiDroid 卡组列表 Default 1 / Mining 1。
  kuma3 v39 只发 arm64 包，在 x86_64 模拟器的 ARM 转译下 Rust 后端返回 null、provider 不可用，未能直接测 kuma3。
  顺带发现（AnkiDroid 侧，非本仓）：2.25.3 正式版的并行包 provider 只认主包 authority 与主包权限，第三方 app
  无法使用；2.26 alpha 起改成按包名，kuma3 基于后者。
