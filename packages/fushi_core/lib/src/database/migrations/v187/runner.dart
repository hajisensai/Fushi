/// v187：v183–v186 已随 develop 发到 debug 包（v186 是 BUG-5601 的
/// `collection_member_tombstones.auto_pruned`），不再改它们；尚未发版的后续持久化变化往这里
/// 加段，不另开台阶。各段按依赖顺序跑、都可重跑（列按存在性守卫），中途崩溃后下次开库从头再
/// 跑一遍即补齐：
///
/// 1. DDL（拍板台 `design-di6Ket2Np7-web-queue`）：`web_mine_queue.primary_subtitle` /
///    `secondary_subtitle`——网页档入队 / 本地「看完再制卡」暂存时冻结的主 / 副字幕原文，
///    落卡渲染 `{primary-subtitle}` / `{secondary-subtitle}`。存量全部 NULL（v187 之前入队的
///    行没录过字幕原文，两个占位符照旧渲染成空串）。
/// 2. DDL（拍板台 `design-arch-b1-cover-anime4k`）：`galgames.cover_origin`——游戏封面的来源
///    （[GalgameCoverOrigin]）。手选与自动获取的封面同名混放在 `game_covers/<id>.<ext>`，
///    存储页要按来源放开删除生成的那些，来源只能记在行上。存量全部 NULL = 来源没有记录，
///    按用户资产只读——v187 之前的封面分不清是谁定的，不猜。
///
/// 3. 数据 + 索引（拍板台 `design-bug5878-video-path-index`，BUG-5878）：库里每一处根外路径
///    （`fushi-ext:`）收成规范形（`canonicalExternalPath`，[canonicalizeExternalStoredPaths]）——
///    此前按写入方给的原样存，同一个文件有反斜杠 / 正斜杠 / 带 `.` 段几种写法，按路径找行
///    只能列举写法或整表读出来逐行归一。收成一种后 `video_books(video_path)` 的新索引
///    （`idx_video_books_video_path`，`@TableIndex` 声明）一条等值查就够。撞键规则见
///    [canonicalizeExternalStoredPaths]：唯一键列按清单的留行顺序并掉重复缓存，其余列（含
///    `video_books`）两行都留、不删任何条目。改写幂等（规范形再收一次不变）。
///
/// 4. DDL + 数据（外部 PR #4958，书的读完标记跨设备同步）：`epub_books.completed_stamp_at`
///    ——`completed_at` 这一标记的 LWW 戳（epoch 毫秒，NOT NULL DEFAULT 0），与视频的
///    `video_progress.completed_stamp_at` 同形：同步按「严格较新的戳胜」逐书合并，带戳的 NULL
///    标记 = 显式取消过。加列后把存量已读完的行回填成 `completed_at` 的毫秒值（drift 的
///    `DateTime` 列存 epoch 秒）——旧版里标的读完首次同步就能压过从没标过的设备（戳 0），而
///    不是被当成「从没写过」；没读完的行保持 0。回填只改 `completed_stamp_at = 0` 的行，重跑幂等。
///
/// 5. 数据修复（BUG-5955 同类，外部 PR #4880 集成时收进本台阶）：旧版「删除有声书」只删
///    `audiobooks` 半边，EPUB 有声书的配对 `srt_books` 行留下来顶替书卡，书架上只剩一张
///    「音频文件丢失」的有声书卡。没有 `audiobooks` 行、名下全是配对行、登记的音频都落在这个
///    身份的派生持久目录里且都已不存在的身份，按 I1 身份删掉
///    （[removeOrphanedPairedSrtRows]，判据见那里）。放在段 3 之后：路径已是规范形。
///
/// 6. DDL（拍板台 `design-favorite-mining-subtitle-tracks`）：`favorite_sentences` /
///    `favorite_words` 的 `primary_subtitle` / `secondary_subtitle`——收藏那一刻这句时间窗内
///    主 / 副字幕流的原文，收藏批量制卡据此与即时制卡、网页档队列一样渲染
///    `{primary-subtitle}` / `{secondary-subtitle}`。存量全部 NULL（v187 之前的收藏没录过，
///    不回填：事后按收藏锚点重取字幕，取到的是那时的字幕轨，不一定是收藏时那一条）。
///
/// 7. DDL（拍板台 `pr4882b`，接手外部 PR #4882 的方案 a）：`srt_books.cues_not_split_files_json`
///    ——独立字幕书的单时间轴字幕没能分到各音频文件时探不出时长的文件名（JSON 数组），书架
///    角标据此一直提示，不再只进诊断日志 / 这一轮扫描结果。存量 NULL（v187 之前没记过，不
///    回填：要重探每本书全部音频的时长，探得出时长的现在本来也已分好；旧书重新导入字幕或
///    换音频时自然写上）。
///
/// 8. DDL（拍板台 `pr4608-chain`，外部 PR #4608 / #4609）：`item_images.user_chosen` 与
///    `media_images.user_chosen`——附加图的来源锁。用户在「横幅…」里亲手选的图（书 / 漫画 /
///    游戏走 `item_images`，视频作品 / 合集走 `media_images`）记 true，之后的刮削写入整格让路、
///    不覆盖不清除；用户移除 = 解锁，交还给下一次刮削。存量全部 0 = 刮削来源（v187 之前没有
///    手选横幅的入口，库里的附加图都是刮削 / 批量贴上的）。
///
/// 9. DDL（拍板台 `pr4665-chain`，外部 PR #4665）：`progress_only_books` /
///    `progress_only_positions`——互联 host 替配对 client 记住它库里**没有**的书 / 有声书 /
///    视频的进度（设计稿 `docs/specs/2026-11-28-progress-only-books-design.md`）。纯建表，存量
///    为空（v187 之前 host 对这类上报一律回 missing、什么都不存）。按表存在性守卫：同一趟阶梯
///    里不会有更早的台阶建它们，守卫只为崩溃后重跑幂等。
///
/// 10. DDL（拍板台 `pr4665-chain`，外部 PR #4666）：`progress_only_manga_series` /
///    `progress_only_manga_chapters`——互联 host 替配对 client 记住它库里**没有**的在线源
///    章节式漫画（Mihon / 网页漫画）的每章状态（设计稿同段 9，§7）。纯建表，存量为空，守卫同段 9。
///
/// 11. DDL（拍板台 `N1s4veFrjT`）：`video_subtitle_text_overrides.edited_end_ms`——用户在
///    字幕列表 / 字幕工作台把一句的终点设到播放头后的终点时刻（字幕时间轴毫秒）。存量全部
///    NULL = 终点没改过（v187 之前这张表只存改后文本）。
///
/// 12. DDL（拍板台 `pr5240a`）：`mined_sentences.anki_collection`——与同表 `note_id` 成对的
///    收藏身份（`AnkiNoteHandle`：
///    AnkiDroid 包名 / AnkiConnect 地址 + profile / Fushi 复习）。note id 只在出自的那份收藏
///    里有意义，切换 Anki 应用后旧 id 会改到另一份收藏的同号笔记。存量全部 NULL = 不知道是
///    哪一份：只读，不能按 note id 覆写 / 删除 / 打开（不回填：事后无从得知当时落在哪份）。
///
/// 13. DDL + 视图（用户 2026-12-17「删掉视频文件，留下来记录和封面纪念」）：
///    `video_books.archived_at`——「已归档」时刻（用户删了本机原件、条目留作纪念），与
///    「文件缺失」区分开。存量全部 NULL（v187 之前没有归档这回事，缺文件的行仍按缺失算）。
///    读模型 `video_book_entries` 要投影这一列，视图删掉按当前定义重建（v183 建的是冻结的
///    旧形状，见 `kV183VideoBookEntriesViewSql`）。重建无条件做：视图不存数据，重跑幂等。
///
/// 14. DDL（用户 2026-12-23「改成打轴的操作方法」）：
///    `video_subtitle_text_overrides.edited_start_ms`——字幕工作台里改过的起点（字幕时间轴
///    毫秒）。存量全部 NULL = 起点没改过；命中键 `start_ms` 仍是字幕源里的起点。
///
/// 段 1 / 2 / 4 / 6 / 7 / 8 / 11 / 12 / 13 / 14 的新列、段 9 / 10 的新表没有新索引；段 3 的索引与其余声明一起由台阶收尾的
/// `_createDeclaredIndexes` 建齐。
library;

import 'package:drift/drift.dart';

import '../../database.dart';
import '../../database_host_context.dart';
import '../../galgame_cover_origin.dart';
import '../../stored_path_rewrite.dart';
import 'orphan_paired_srt_rows.dart';

/// 跑 v187（见库文档）。[host] 给段 5 解析根与受管区域（判音频在不在本机）。
/// [tableExists] 是库的表存在性探测（段 9 / 10 重跑幂等）。
/// [columnExists] 是库的列存在性探测：同一趟阶梯里更早的台阶按当前表定义建过 / 重建过这张表时已带着新列（如从 v93 以前升上来的库在 v93 用当前表定义建
/// `web_mine_queue`）。
Future<void> runV187Upgrade({
  required FushiDatabase db,
  required Migrator migrator,
  required DatabaseHostContext host,
  required Future<bool> Function(String table, String column) columnExists,
  required Future<bool> Function(String table) tableExists,
}) async {
  // 段 1：网页档制卡队列的字幕原文列。
  if (!await columnExists('web_mine_queue', 'primary_subtitle')) {
    await migrator.addColumn(db.webMineQueue, db.webMineQueue.primarySubtitle);
  }
  if (!await columnExists('web_mine_queue', 'secondary_subtitle')) {
    await migrator.addColumn(
      db.webMineQueue,
      db.webMineQueue.secondarySubtitle,
    );
  }
  // 段 2：游戏封面来源列。
  if (!await columnExists('galgames', 'cover_origin')) {
    await migrator.addColumn(db.galgames, db.galgames.coverOrigin);
  }
  // 段 6：收藏句 / 收藏词的主 / 副字幕原文列（段 3 之前跑：段 3 是数据改写、不碰这两张表，
  // 先加列让台阶里的 DDL 集中在前）。
  for (final (TableInfo<Table, dynamic> table, GeneratedColumn<Object> column)
      in <(TableInfo<Table, dynamic>, GeneratedColumn<Object>)>[
        (db.favoriteSentences, db.favoriteSentences.primarySubtitle),
        (db.favoriteSentences, db.favoriteSentences.secondarySubtitle),
        (db.favoriteWords, db.favoriteWords.primarySubtitle),
        (db.favoriteWords, db.favoriteWords.secondarySubtitle),
      ]) {
    if (!await columnExists(table.actualTableName, column.name)) {
      await migrator.addColumn(table, column);
    }
  }
  // 段 7：字幕书「cue 没能分到各音频文件」列。
  if (!await columnExists('srt_books', 'cues_not_split_files_json')) {
    await migrator.addColumn(db.srtBooks, db.srtBooks.cuesNotSplitFilesJson);
  }
  // 段 8：附加图来源锁（同样是纯加列，与其它 DDL 段一起放在数据改写之前）。
  if (!await columnExists('item_images', 'user_chosen')) {
    await migrator.addColumn(db.itemImages, db.itemImages.userChosen);
  }
  if (!await columnExists('media_images', 'user_chosen')) {
    await migrator.addColumn(db.mediaImages, db.mediaImages.userChosen);
  }
  // 段 11：手改字幕覆盖层的终点列（纯加列）。
  if (!await columnExists('video_subtitle_text_overrides', 'edited_end_ms')) {
    await migrator.addColumn(
      db.videoSubtitleTextOverrides,
      db.videoSubtitleTextOverrides.editedEndMs,
    );
  }
  // 段 14：手改字幕覆盖层的起点列（纯加列）。
  if (!await columnExists('video_subtitle_text_overrides', 'edited_start_ms')) {
    await migrator.addColumn(
      db.videoSubtitleTextOverrides,
      db.videoSubtitleTextOverrides.editedStartMs,
    );
  }
  // 段 12：制卡历史里 note id 的收藏身份列（纯加列）。
  if (!await columnExists('mined_sentences', 'anki_collection')) {
    await migrator.addColumn(
      db.minedSentences,
      db.minedSentences.ankiCollection,
    );
  }
  // 段 13：视频「已归档」列 + 读模型视图按当前定义重建（段 3 之前：之后的段若经类型化
  // 查询读视图，要看到的是当前形状）。
  if (!await columnExists('video_books', 'archived_at')) {
    await migrator.addColumn(db.videoBooks, db.videoBooks.archivedAt);
  }
  await db.customStatement('DROP VIEW IF EXISTS video_book_entries');
  await migrator.createView(db.videoBookEntries);
  // 段 3：根外路径收成规范形（全库路径列 + 路径类偏好）；一个事务，崩溃后下次开库重跑。
  await db.transaction(() => canonicalizeExternalStoredPaths(db));
  // 段 4：书读完标记的 LWW 戳列 + 存量回填。
  if (!await columnExists('epub_books', 'completed_stamp_at')) {
    await migrator.addColumn(db.epubBooks, db.epubBooks.completedStampAt);
  }
  await db.customStatement(kV187BookFinishStampBackfillSql);
  // 段 5：删有声书漏下的配对行（每个身份一个事务；探盘在事务外）。
  await removeOrphanedPairedSrtRows(db, await host.resolveRoots());
  // 段 9 / 10：互联 host 的 progress-only 记录（书 / 播放位置两表，在线漫画章状态两表）。
  for (final TableInfo<Table, dynamic> table in <TableInfo<Table, dynamic>>[
    db.progressOnlyBooks,
    db.progressOnlyPositions,
    db.progressOnlyMangaSeries,
    db.progressOnlyMangaChapters,
  ]) {
    if (!await tableExists(table.actualTableName)) {
      await migrator.createTable(table);
    }
  }
}

/// 段 4 的存量回填（见库文档）：已读完、戳还是 0 的行，戳 = 标记时刻的毫秒值。
const String kV187BookFinishStampBackfillSql = '''
UPDATE epub_books SET completed_stamp_at = completed_at * 1000
WHERE completed_at IS NOT NULL AND completed_at > 0 AND completed_stamp_at = 0
''';
