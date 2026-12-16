## BUG-1318 · 转化后 Bangumi 映射不复核：epub→manga 后进度静默永久停报
- **报告**：2026-08-01（用户：PR#502 阶段二前置审查项④ 的**剩余**部分）
- **真实性**：✅ 真 bug（阶段二接线后必现；今天需要手工改 `format` 才能触发）。

  先澄清：审查项④ 原本的症状「按漫画的话数报了书的章数」**已经修完**，
  由 PR#556（`44116c29d`）+ PR#577 收敛到唯一裁决点
  `resolveBookTrackingLocalProgress`
  （`hibiki/lib/src/media/tracking/media_tracking_repository.dart:107-122`），
  四个上报调用点全部经它按**当前** `BookFormat.isPagedImageBook` 门控，
  两个生产者（即时阅读事件 / 持久化补发）+ 两个消费者（手动关联补发 / 水位对账）
  结构上不会再漂开。本条记的是它**没覆盖**的另一半。

  根因：映射一旦建立就**永不按当前 format 复核**。
  `hibiki/lib/src/media/tracking/media_tracking_service.dart:812-819`
  ```dart
  final MediaTrackingMappingRow? existing = await _repository.findMapping(
      mediaType: TrackingMediaType.book, mediaKey: bookKey);
  if (existing != null) return existing;   // ← 命中即原样返回
  ```
  而 `kind`（novel/manga）、`progressMode`（chapter/volume）、`progressOffset`、
  以及 `subjectId`（**按 kind 搜出来的 Bangumi 条目**）全都是建映射当时按 format
  算死的（`media_tracking_service.dart:827-857`）。映射表的唯一键是
  `{provider, mediaType, mediaKey}`（`packages/hibiki_core/lib/src/database/tables.dart:315-317`），
  `kind` 不在身份里，所以转化**不会**分裂出第二条映射 —— 它只会让那唯一一条
  永久保持旧口径。

  后果分两种，都用户可见：
  - **epub → manga**：旧映射是 `progressMode='chapter'`。转化后
    `resolveBookTrackingLocalProgress` 走 `case chapter: return
    format.isPagedImageBook ? null : chapterProgress` → **恒 null → 整条不发**。
    Bangumi 从此再不更新，界面上却仍显示「已连接」，与「从没跑过」同形
    （与 BUG-1220 同一类可见性缺陷）。
  - **manga → epub**：旧映射是 `kind='manga'`、`progressMode='volume'`、
    `progressOffset=<卷号>`、`subjectId=<漫画条目>`。转化后本地已是有章节的文字书，
    却继续按漫画卷号往漫画条目上报；且 `media_tracking_service.dart:662-666` 的
    章节伴随映射要求 `mapping.kind == novel`，故转成书之后也永远不会建章节映射。

- **[x] ① 已修复**（拍板 `P0qlk0Cd_G`，2026-12-14：用户确认后才重新关联）——
  根因不在某个调用点，而在「关联的 kind / 进度单位 / 卷号 / 站点条目都由建关联时的
  format 决定，身份里却没有 kind」。按这一类收口：
  - **唯一判据**：`bookFormatTracksAs`
    （`packages/fushi_engine/lib/media/tracking/media_tracking_repository.dart`）。
    它进了唯一裁决点 `resolveBookTrackingLocalProgress`（新必填参数 `linkKind`），
    对不上就整条不发；原先「非 Bangumi 才检查、Bangumi 保持旧行为」的两处例外删掉，
    所有站点同一口径。manga → epub 不再把卷数写到漫画条目，也不再建章节伴随映射。
  - **看得见**：`MediaTrackingRepository.formatStaleBookMappings` →
    `MediaTrackingHomeSnapshot.formatStaleMappingIds` → 追踪页「需要处理」新增
    `TrackingAttentionReason.formatChanged` 行；Track 面板的站点徽标从「已关联」变成
    「格式已变」（`BookTrackingSite.linkFormatStale`）。
  - **换关联要用户确认**：`MediaTrackingService.relinkBookAfterFormatChange` 删掉
    过期关联（含章节伴随行，不记成「用户移除」），再按新 kind 走与首次阅读相同的自动
    关联并补发当前进度；远端旧条目上已发的进度不动。入口只有一个
    `confirmTrackingRelinkAfterFormatChange`
    （`fushi/lib/src/media/tracking/tracking_format_relink.dart`），三处共用：
    书 ↔ 漫画转化成功后、追踪页那一行、Track 面板。
  - **写不进去**：`saveManualMappingAndSync` 拒绝 kind 与书的 format 对不上的手动
    关联（此前只有非 Bangumi 的 `linkBookToSubject` 拒绝，CLI / 互联的
    `tracking link` 可以给 EPUB 建漫画关联）。
  - **同类一并收口**：转化前留下的旧 kind 候选（`media_tracking_suggestions`）不再
    挡住新 kind 的自动关联（`hasSuggestions(kinds:)`）；「用户移除过」的标记照旧有效。

- **[x] ② 自动化测试** —
  `fushi/test/media/tracking/tracking_format_change_relink_test.dart`
  （Bangumi 两个方向都不再发、PDF 两种 kind 都不算过期、快照 / 追踪页 / Track 面板
  标出过期、重新关联换成新 kind 并补发、无确定匹配时只移除、手动关联拒绝错 kind、
  旧 kind 候选不挡新关联）。

- **备注**：现有 tracking 守卫
  （`hibiki/test/media/tracking/media_tracking_repository_test.dart`、
  `hibiki/test/media/tracking/media_tracking_service_test.dart`）覆盖的是
  「上报值按当前 format 门控」，全部继续绿；它们**测不到**本条，因为本条的问题
  在映射元数据，不在上报值。
