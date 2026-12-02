/// 库里承载**文件引用**的列的清单——v183 `d2/*` 改写与运行期列类型的唯一来源（第 3 批
/// D2-core，设计 `docs/specs/2026-12-01-batch3-single-migration.md` §3.1「清单」）。
///
/// 取代 app 层 `path_rebase_coverage.dart` 的字符串表名声明（那份只服务数据根迁移的
/// rebaser，随 D2-app 删除）：这里按生成的 `GeneratedColumn` 键控（列改名 / 删列编译不过），
/// 服务端也用得到。
///
/// 每项给出值的形态 [StoredPathShape]：
///
/// - [StoredPathShape.bare] / [StoredPathShape.bareOrEmpty]：整个值是一条路径。列的
///   Dart 类型是 `StoredPath`（`StoredPathConverter` / `OptionalStoredPathConverter`），
///   绝对路径字符串在类型上写不进去。
/// - 其余形态：值是带路径的编码 / JSON，路径元素是 `StoredPath` 文本形态，由各自的编解码器
///   读写（列类型仍是文本）。
///
/// 不在清单里的文本列不承载文件引用：根定义（`media_sources.root_path`）、按路径算的
/// 比较键（`music_tracks.path_key`、游戏 `exe_key`）、历史快照、相对 href / 成员引用等。
library;

import 'package:drift/drift.dart';

import 'database.dart';

/// 路径值的形态。
enum StoredPathShape {
  /// 整个值是一条路径；NULL = 没有（只在可空列上）。
  bare,

  /// 整个值是一条路径；**空串**表示「没有」（NOT NULL 列上沿用至今的空串哨兵，例如
  /// `audiobooks.alignment_path` 在对齐写入前、`galgames.workdir` 用 exe 所在目录）。
  bareOrEmpty,

  /// 字幕来源四态编码：`off:`、`embedded:<n>` 两个哨兵原样，其余是一条路径。
  subtitleSource,

  /// JSON 字符串数组，每个元素是一条路径。
  jsonStringList,

  /// 视频播放列表 JSON：对象数组，每项的 `path` 是一条路径。
  playlistJson,
}

/// 一列路径列。
final class StoredPathColumn {
  /// 见字段。
  const StoredPathColumn(this.of, this.shape, {this.uniqueKey = false});

  /// 从库实例取这一列（按生成的列键控）。
  final GeneratedColumn<Object> Function(FushiDatabase db) of;

  /// 值的形态。
  final StoredPathShape shape;

  /// 这一列在唯一约束 / 主键里（按路径键控的缓存表）。改写后两种旧写法可能归一成同一个
  /// 逻辑路径（`/private/var` 与 `/var`、Android 两种包路径），v183 改写用
  /// `UPDATE OR REPLACE`：缓存行撞了让一条留下，不让整段因为缓存键冲突回滚。
  final bool uniqueKey;
}

/// 全部路径列（按表定义文件出现顺序）。
final List<StoredPathColumn> kStoredPathColumns =
    List<StoredPathColumn>.unmodifiable(<StoredPathColumn>[
      // ── 有声书 / 字幕书 ──
      StoredPathColumn(
        (FushiDatabase db) => db.audiobooks.audioRoot,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.audiobooks.audioPathsJson,
        StoredPathShape.jsonStringList,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.audiobooks.alignmentPath,
        StoredPathShape.bareOrEmpty,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.srtBooks.audioRoot,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.srtBooks.audioPathsJson,
        StoredPathShape.jsonStringList,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.srtBooks.srtPath,
        StoredPathShape.bareOrEmpty,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.srtBooks.coverPath,
        StoredPathShape.bare,
      ),
      // ── EPUB ──
      StoredPathColumn(
        (FushiDatabase db) => db.epubBooks.extractDir,
        StoredPathShape.bare,
      ),
      // ── 视频 ──
      StoredPathColumn(
        (FushiDatabase db) => db.videoBooks.videoPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoBooks.subtitleSource,
        StoredPathShape.subtitleSource,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoBooks.secondarySubtitleSource,
        StoredPathShape.subtitleSource,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoBooks.coverPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoBooks.playlistJson,
        StoredPathShape.playlistJson,
      ),
      // ── 合集 / 刮削图 ──
      StoredPathColumn(
        (FushiDatabase db) => db.mediaCollections.sourceFolderPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.mediaCollections.coverPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.collectionScrapeMeta.backdropPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.collectionRelations.coverPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.mediaImages.path,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.itemImages.path,
        StoredPathShape.bare,
      ),
      // ── 视频元数据 ──
      StoredPathColumn(
        (FushiDatabase db) => db.videoMetadataPeople.profilePath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoMetadataCharacters.imagePath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoMetadataImages.localPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoMetadataExtras.thumbnailPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoSidecarArtifacts.path,
        StoredPathShape.bare,
        uniqueKey: true,
      ),
      // ── 下载 ──
      StoredPathColumn(
        (FushiDatabase db) => db.videoDownloadJobs.observedSavePath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoDownloadJobFiles.finalAbsolutePath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoDownloadJobSubtitles.stagedPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.videoDownloadJobSubtitles.finalPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.webBrowserDownloads.savedPath,
        StoredPathShape.bare,
      ),
      // ── 游戏 ──
      StoredPathColumn(
        (FushiDatabase db) => db.galgames.exePath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.galgames.workdir,
        StoredPathShape.bareOrEmpty,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.galgames.coverPath,
        StoredPathShape.bare,
      ),
      // ── 按路径键控的视频缓存 ──
      StoredPathColumn(
        (FushiDatabase db) => db.videoFileSpecs.filePath,
        StoredPathShape.bare,
        uniqueKey: true,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.anidbFileIdentities.filePath,
        StoredPathShape.bare,
      ),
      // ── 音乐 ──
      StoredPathColumn(
        (FushiDatabase db) => db.musicTracks.path,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.musicAlbums.coverPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.musicDiscSources.path,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.musicServerDownloads.filePath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.musicServerDownloads.coverPath,
        StoredPathShape.bare,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.musicVideoPrints.path,
        StoredPathShape.bare,
        uniqueKey: true,
      ),
      StoredPathColumn(
        (FushiDatabase db) => db.musicVideoMatchChecks.videoPath,
        StoredPathShape.bare,
        uniqueKey: true,
      ),
    ]);

/// 名字像路径、但**不**承载文件引用的文本列（结构守卫要求每个路径形列要么在
/// [kStoredPathColumns]，要么在这里写明理由）。
final class NotStoredPathColumn {
  /// 见字段。
  const NotStoredPathColumn(this.of, this.reason);

  /// 从库实例取这一列。
  final GeneratedColumn<Object> Function(FushiDatabase db) of;

  /// 为什么不是文件引用（必填：豁免一列必须给得出理由）。
  final String reason;
}

/// 路径形但不是文件引用的列（见 [NotStoredPathColumn]）。
final List<NotStoredPathColumn> kNotStoredPathColumns =
    List<NotStoredPathColumn>.unmodifiable(<NotStoredPathColumn>[
      NotStoredPathColumn(
        (FushiDatabase db) => db.srtBooks.audioMissingDismissedPathsJson,
        '元素已是 StoredPath 文本形态（I1 段写入时换算），读写由 I1 的编解码器负责。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.srtBooks.detachedAudioPathsJson,
        '同上（I1）。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.epubBooks.coverPath,
        '相对 extract_dir 的 href / PDF 的 cover.png / 漫画的相对路径。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.epubBooks.epubPath,
        '多语义：裸 basename / document.pdf / manga.json / 来源库扫描时的外部原件路径；'
        '来源库成员关系归 E3 的 source_entries。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.mediaSources.rootPath,
        '来源根的定义本身（fushi-src://<id>/ 的根），不是引用。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.musicAutoSourceDismissals.rootPath,
        '被用户拒绝的自动来源根（与 media_sources.root_path 同语义的根定义）。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.bookCustomCss.relativePath,
        '相对 extract_dir 的相对路径。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.videoDownloadJobs.targetRelativeRoot,
        '相对下载根的目标子目录。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.videoDownloadJobFiles.originalRelativePath,
        '种子 / 任务内的相对路径。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.videoDownloadJobFiles.currentRelativePath,
        '种子 / 任务内的相对路径。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.videoDownloadJobFiles.targetRelativePath,
        '相对下载根的目标相对路径。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.mangaExtensions.apkPath,
        '相对 Mihon 扩展根的相对路径。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.managedFiles.relPath,
        '根下相对路径，根由同行 root_id 给出（D3）。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.managedFileRefs.relPath,
        '根下相对路径，根由同行 root_id 给出（D3）。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.sourceEntries.relPath,
        '来源根下相对路径，来源由同行 source_id 给出（E3）。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.musicPlayEvents.path,
        '播放事件快照（历史记录）：当时播放的本地路径 / 插件 URI / 流地址，不供重开。',
      ),
      NotStoredPathColumn(
        (FushiDatabase db) => db.musicPlayEvents.coverPath,
        '同上（历史快照）。',
      ),
    ]);

/// 结构守卫用的「路径形」列名判据（SQL 名）：`path` / `dir` / `root` 结尾，或
/// `*_path(s)_json`。宁可多要求几条声明，也不放过一个真路径列。
final RegExp kPathShapedColumnName = RegExp(
  r'(^|_)(path|dir|root)$|_paths?_json$',
);

/// [rows] 里本地来源的 `id → root_path`：`fushi-src://<id>/<rel>` 的根。v183 `d2/*` 段与
/// 运行期根注册表共用这一份口径；网络来源（`transport != 'local'`）的根不是本机路径。
Map<int, String> localMediaSourceRoots(Iterable<MediaSourceRow> rows) =>
    <int, String>{
      for (final MediaSourceRow row in rows)
        if (row.transport == 'local' && row.rootPath.isNotEmpty)
          row.id: row.rootPath,
    };
