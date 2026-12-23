/// 书 / 漫画「已获取的每卷封面 + 横幅」的本机存储与内存索引。
///
/// **刮削层与用户 override 分开存**：用户手选 / 弹窗选中的封面仍是 override 缩略图
/// （`<thumbnails>/<hash>`），本层是另一份文件，取图链顺序是
/// override → 刮削层 → 内嵌封面（[ReaderMediaSource] 接到 [MediaSource] 的钩子上）。
///
/// 布局（全部在 `<thumbnails>/` 下，是可重建的本机缓存，不进同步 / 备份）：
/// - `scraped/<sha1(bookKey)>`：这本书的卷封面（无扩展名，与 override 同口径）；
/// - `scraped/<sha1(bookKey)>.json`：来源元数据（[BookArtRecord]：匹配源、系列、
///   卷号、各图 URL 与尺寸、是否用户钉死、被否决的 URL；署名、重刮沿用钉死的系列、
///   不降清晰度都靠它）；
/// - `undo_backups/book_art/`：写入 / 清除前的旧刮削层（撤销用，保留 30 天）：卷封面
///   `<时间戳>_<sha1(bookKey)>` 按文件名里的时间戳判过期；本层贴上的横幅按内容寻址
///   `banner_<sha256>`，同系列各卷的快照共用一份，每次被快照用到就把修改时间刷成
///   现在，按修改时间判过期（[snapshot]）。
///
/// **横幅不在本层存**（BUG-6012）：系列横幅就是书的横版背景图，与书籍刮削写的背景图
/// 同一份真相——`item_images` 的 backdrop，只经 [ItemScrapeStore] 写（文件按横幅 URL
/// 在同系列各卷间共用一份）。书详情页、首页卡片（单本与系列合并卡）、书架系列块、
/// 合集页都只读那一份。记录里的 [BookArtRecord.bannerKey] / [BookArtRecord.bannerUrl]
/// 只记「获取」把哪张横幅贴到了这本书上。书当前背景图是 [ItemScrapeStore] 的共用
/// 图（[isItemSharedImageRow]：文件名是按 URL 算的共用文件名，只有批量贴图会写出
/// 它）且 `source_url` 等于 bannerUrl，才算本层写的（[bannerStateOf]）——不单看
/// URL：书籍刮削 / 手选恰好用了同一个 URL 时那张图仍是它们的。清除 / 否决 / 撤销只
/// 撤本层写的，别的来源一律不碰，获取也不覆盖它们（[applyBanner]）。所有「看一眼
/// 当前背景图再决定写 / 撤」都经 [ItemScrapeStore] 的条件写在那一格的写事务里原子完成。
/// 本层对背景图的写 / 撤（获取、清除、否决、撤销、旧数据搬家）一律是刮削口径
/// （`writeScrapedSharedImageFromFile` / `clearScrapedImage`）：用户在「横幅…」里
/// 选的图上了来源锁（v187 段 8），在那一格的写事务里先于这里的条件让路，不被覆盖、不被撤；它的
/// 文件名带 `_user`、不是共用文件名，也永远不会被认成本层贴的。
/// 旧版的 `scraped_banners/` 目录由 [migrateLegacyBanners] 逐条搬进去后删除。
///
/// 卷封面没有新表：元数据跟着文件走，文件在则元数据在，不会出现「行在、图没了」的
/// 两份真相；删书时 [ReaderMediaSource.clearOverrideValues] 一并删除。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_core/entity_write_gate.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_platform_hooks.dart'
    show evictImageCacheForFile;
import 'package:fushi_engine/media/cover_file_writer.dart'
    show CoverImageInvalidException, writeCoverBytesAtomically;
import 'package:fushi_engine/media/item_scrape/item_scrape_store.dart';
import 'package:fushi_engine/media/metadata/book_art/book_art_plan.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/metadata/undo_backup_retention.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 一本书的刮削来源元数据。可 JSON 往返。
@immutable
class BookArtRecord {
  const BookArtRecord({
    required this.bookKey,
    required this.source,
    required this.seriesId,
    required this.seriesTitle,
    required this.scrapedAt,
    this.seriesUrl,
    this.volume,
    this.coverSource,
    this.coverUrl,
    this.coverWidth,
    this.coverHeight,
    this.bannerKey,
    this.bannerUrl,
    this.bannerWidth,
    this.bannerHeight,
    this.matchScore,
    this.pinned = false,
    this.rejectedCoverUrls = const <String>[],
    this.originalEditionCovers = false,
    this.coverFromOriginalEdition = false,
    this.bannerOnBackdrop = true,
  });

  /// 用户单本移除了贴错的封面：只留否决记录（没有系列、没有卷封面），重刮时不再
  /// 选这些 URL。
  factory BookArtRecord.rejection({
    required String bookKey,
    required List<String> rejectedCoverUrls,
    required int scrapedAt,
  }) => BookArtRecord(
    bookKey: bookKey,
    source: '',
    seriesId: '',
    seriesTitle: '',
    scrapedAt: scrapedAt,
    rejectedCoverUrls: rejectedCoverUrls,
  );

  factory BookArtRecord.fromJson(Map<String, Object?> json) => BookArtRecord(
    bookKey: json['bookKey'] as String? ?? '',
    source: json['source'] as String? ?? '',
    seriesId: json['seriesId'] as String? ?? '',
    seriesTitle: json['seriesTitle'] as String? ?? '',
    seriesUrl: json['seriesUrl'] as String?,
    volume: json['volume'] as num?,
    coverSource: json['coverSource'] as String?,
    coverUrl: json['coverUrl'] as String?,
    coverWidth: (json['coverWidth'] as num?)?.toInt(),
    coverHeight: (json['coverHeight'] as num?)?.toInt(),
    bannerKey: json['bannerKey'] as String?,
    bannerUrl: json['bannerUrl'] as String?,
    bannerWidth: (json['bannerWidth'] as num?)?.toInt(),
    bannerHeight: (json['bannerHeight'] as num?)?.toInt(),
    matchScore: (json['matchScore'] as num?)?.toDouble(),
    scrapedAt: (json['scrapedAt'] as num?)?.toInt() ?? 0,
    pinned: json['pinned'] == true,
    originalEditionCovers: json['originalEditionCovers'] == true,
    coverFromOriginalEdition: json['coverFromOriginalEdition'] == true,
    bannerOnBackdrop: json['bannerOnBackdrop'] == true,
    rejectedCoverUrls: <String>[
      if (json['rejectedCoverUrls'] is List)
        for (final Object? u in json['rejectedCoverUrls'] as List)
          if (u is String) u,
    ],
  );

  final String bookKey;

  /// 系列匹配源（`mangabaka` / `bangumi`，[BookArtSource.wire]）。
  final String source;
  final String seriesId;
  final String seriesTitle;

  /// 系列页（署名 / 查看条目）。
  final String? seriesUrl;

  /// 对齐的本地卷号。
  final num? volume;

  /// 卷封面实际来自哪个源；null = 没写卷封面（本地更清晰 / 两边都没有）。
  final String? coverSource;
  final String? coverUrl;
  final int? coverWidth;
  final int? coverHeight;

  /// 系列横幅键（`<source>_<seriesId>`）；null = 获取没有往这本书的背景图上贴横幅
  /// （系列没有横幅，或书已有别处来的背景图、按覆盖策略不动它）。
  final String? bannerKey;

  /// 贴上去的那张横幅的 URL = 书背景图行（`item_images`）的 `source_url`：两者相等
  /// 才算这张背景图是获取写的（[BookArtStore.bannerStateOf]）。
  final String? bannerUrl;
  final int? bannerWidth;
  final int? bannerHeight;
  final double? matchScore;

  /// 毫秒时间戳。
  final int scrapedAt;

  /// 系列是用户在待确认面板 / ops 里钉死的：之后重刮沿用，不再自动匹配覆盖。
  final bool pinned;

  /// 用户移除过的卷封面 URL（贴错了）：重刮不再选它们。
  final List<String> rejectedCoverUrls;

  /// 非日文版的系列，用户在结果面板选了「用 MangaBaka 封面」：本版本语言没有的卷
  /// 用原版（日文版）卷封面。默认 false = 保留书里的封面（BUG-5287）。按系列记，
  /// 同组每本的记录都带着，重刮沿用。
  final bool originalEditionCovers;

  /// 这本的卷封面是按 [originalEditionCovers] 取的原版（日文版）封面：改回「保留
  /// 书里的封面」时据此删掉它，有了本语言的封面时据此替换（不按清晰度保留它）。
  final bool coverFromOriginalEdition;

  /// 横幅四项说的是书的背景图（BUG-6012 之后的布局；本类新建的记录恒为 true）。
  /// false = 旧版记录，横幅还在 `scraped_banners/` 里、没搬进背景图：
  /// [BookArtStore.migrateLegacyBanners] 只搬这种，搬一条就把它改成 true 落盘，
  /// 中途失败重跑也不会把已搬过、之后被用户清掉的横幅再贴回去。
  final bool bannerOnBackdrop;

  /// 有匹配到的系列（否决记录没有）。
  bool get hasSeries => source.isNotEmpty && seriesId.isNotEmpty;

  /// 封面或横幅有任何一项来自 MangaBaka（要可见署名）。
  bool get usesMangaBaka =>
      coverSource == BookArtSource.mangabaka.wire ||
      (bannerKey?.startsWith('${BookArtSource.mangabaka.wire}_') ?? false);

  /// 本层贴在书背景图上的横幅 URL（[bannerKey] 为 null 时不算，旧记录可能只剩 URL；
  /// 还没搬家的旧版记录 [bannerOnBackdrop] 为 false，也不算）。
  String? get appliedBannerUrl =>
      bannerKey == null || !bannerOnBackdrop ? null : bannerUrl;

  /// 横幅四项换成 [from] 的（null = 清掉），其余不变；结果是新布局的记录
  /// （[bannerOnBackdrop] 为 true）。
  BookArtRecord withBannerOf(BookArtRecord? from) => BookArtRecord(
    bookKey: bookKey,
    source: source,
    seriesId: seriesId,
    seriesTitle: seriesTitle,
    scrapedAt: scrapedAt,
    seriesUrl: seriesUrl,
    volume: volume,
    coverSource: coverSource,
    coverUrl: coverUrl,
    coverWidth: coverWidth,
    coverHeight: coverHeight,
    bannerKey: from?.bannerKey,
    bannerUrl: from?.bannerUrl,
    bannerWidth: from?.bannerWidth,
    bannerHeight: from?.bannerHeight,
    matchScore: matchScore,
    pinned: pinned,
    rejectedCoverUrls: rejectedCoverUrls,
    originalEditionCovers: originalEditionCovers,
    coverFromOriginalEdition: coverFromOriginalEdition,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'bookKey': bookKey,
    'source': source,
    'seriesId': seriesId,
    'seriesTitle': seriesTitle,
    'seriesUrl': ?seriesUrl,
    'volume': ?volume,
    'coverSource': ?coverSource,
    'coverUrl': ?coverUrl,
    'coverWidth': ?coverWidth,
    'coverHeight': ?coverHeight,
    'bannerKey': ?bannerKey,
    'bannerUrl': ?bannerUrl,
    'bannerWidth': ?bannerWidth,
    'bannerHeight': ?bannerHeight,
    'matchScore': ?matchScore,
    'scrapedAt': scrapedAt,
    if (pinned) 'pinned': true,
    if (rejectedCoverUrls.isNotEmpty) 'rejectedCoverUrls': rejectedCoverUrls,
    if (originalEditionCovers) 'originalEditionCovers': true,
    if (coverFromOriginalEdition) 'coverFromOriginalEdition': true,
    if (bannerOnBackdrop) 'bannerOnBackdrop': true,
  };
}

/// 写入 / 清除前的旧刮削层快照（撤销用）。可 JSON 往返。
class BookArtSnapshot {
  const BookArtSnapshot({
    required this.bookKey,
    this.record,
    this.coverBackupPath,
    this.bannerBackupPath,
    this.written,
  });

  factory BookArtSnapshot.fromJson(Map<String, Object?> json) =>
      BookArtSnapshot(
        bookKey: json['bookKey'] as String? ?? '',
        record: json['record'] is Map
            ? BookArtRecord.fromJson(
                Map<String, Object?>.from(json['record'] as Map),
              )
            : null,
        coverBackupPath: json['coverBackupPath'] as String?,
        bannerBackupPath: json['bannerBackupPath'] as String?,
      );

  final String bookKey;

  /// 正向写入尚未释放该书写锁时取得的凭据，单独存入历史载荷的 after。
  final Map<String, Object?>? written;

  BookArtSnapshot withWritten(Map<String, Object?> digest) => BookArtSnapshot(
    bookKey: bookKey,
    record: record,
    coverBackupPath: coverBackupPath,
    bannerBackupPath: bannerBackupPath,
    written: digest,
  );

  /// 之前的元数据；null = 之前没有刮削层。
  final BookArtRecord? record;

  /// 之前那张卷封面的备份；null = 之前没有卷封面文件。
  final String? coverBackupPath;

  /// 之前本层贴在书背景图上的那张横幅的备份（清除时它随最后一行被回收，撤销要能
  /// 拿回来）；null = 之前没有本层贴的横幅。按内容寻址、同系列各卷的快照共用一份，
  /// 只由过期清理删除（[BookArtStore.discardSnapshot] 不删它）。
  final String? bannerBackupPath;

  Map<String, Object?> toJson() => <String, Object?>{
    'bookKey': bookKey,
    'record': record?.toJson(),
    'coverBackupPath': coverBackupPath,
    'bannerBackupPath': ?bannerBackupPath,
  };
}

/// 一本书的刮削层在盘上的那份（存储页「封面」类目逐书列、按书删）。
@immutable
class BookArtLayer {
  const BookArtLayer({
    required this.bookKey,
    required this.coverPath,
    required this.recordPath,
    required this.pinned,
    required this.seriesTitle,
    this.volume,
  });

  /// 这本书的键（删除原语 [BookArtStore.remove] 认它）。
  final String bookKey;

  /// 卷封面文件路径（不论存在与否）。
  final String coverPath;

  /// 来源记录 `<卷封面>.json`。
  final String recordPath;

  /// 系列是用户钉死的（[BookArtRecord.pinned]）：这份刮削层是用户亲手定的，不是自动匹配的。
  final bool pinned;

  final String seriesTitle;
  final num? volume;
}

/// 一本书的横版背景图（`item_images` backdrop）相对「获取各卷封面与横幅」的归属。
enum BookArtBannerState {
  /// 没有背景图（或书已不在库）：获取可以贴横幅。
  none,

  /// 背景图是获取贴上去的（`source_url` == 记录里的 bannerUrl）：重新获取可以换，
  /// 清除 / 否决 / 撤销可以撤。
  fetched,

  /// 背景图来自别处（书籍刮削、手选）：获取不覆盖，清除不删。
  other,
}

/// 刮削层的存储 + 内存索引。按缩略图目录取单例（[of]），渲染期只查内存。
class BookArtStore extends ChangeNotifier {
  BookArtStore._(
    this.thumbnailsDirectory,
    this._database,
    this._itemScrape,
    this._now,
  );

  /// 缩略图目录 → 存储（生产只有一个；测试各用临时目录）。
  static final Map<String, BookArtStore> _instances = <String, BookArtStore>{};

  /// [thumbnailsDirectory] 对应的存储。横幅就是书的背景图，读写走 [database] 的
  /// `item_images`（[itemScrape] 缺省按 [database] 新建；测试注入临时附加图目录），
  /// 所以拿存储就得给库——「没绑库的存储」这种状态不存在，横幅入口不会半路发现缺库。
  /// 同一目录换了库（数据根迁移后重开）时改绑到新库。只持有缩略图目录的删书收尾不经
  /// 这里，走静态的 [discardForDeletedBook]。
  static BookArtStore of(
    Directory thumbnailsDirectory, {
    required FushiDatabase database,
    ItemScrapeStore? itemScrape,
    DateTime Function() now = DateTime.now,
  }) {
    final BookArtStore? live = _instances[_instanceKey(thumbnailsDirectory)];
    if (live != null) {
      live._bind(database, itemScrape);
      return live;
    }
    return _instances[_instanceKey(thumbnailsDirectory)] = BookArtStore._(
      thumbnailsDirectory,
      database,
      itemScrape ?? ItemScrapeStore(database),
      now,
    );
  }

  final EntityWriteGate<String> _writes = EntityWriteGate<String>();

  /// 先做可能涉及其他书的旧数据迁移，再一次性取得本次涉及的书的写权限。
  Future<T> updateBooks<T>(
    Iterable<String> keys,
    Future<T> Function() update,
  ) async {
    await migrateLegacyBanners();
    return _writes.runAllReentrant(keys, update);
  }

  static const Set<String> artFields = <String>{
    'coverSha',
    'recordSha',
    'scrapedAt',
    'bannerKey',
    'backdrop',
    'backdropFile',
  };

  /// 确认所有快照与备份后才开始恢复。书籍刮削层通过同一目录实例串行，
  /// 横幅覆盖条件还会在 item_images 写事务中再次核验。
  Future<bool> restoreIfCurrent(
    List<BookArtSnapshot> snapshots,
    Map<Object?, Object?> expected,
    Set<String> ownedFields,
  ) => updateBooks(snapshots.map((BookArtSnapshot s) => s.bookKey), () async {
    if (!ownedFields.containsAll(artFields)) return false;
    for (final BookArtSnapshot snapshot in snapshots) {
      final Object? after = expected[snapshot.bookKey];
      if (after is! Map) return false;
      final Map<String, Object?> current = await fingerprint(snapshot.bookKey);
      for (final String field in ownedFields) {
        if (!after.containsKey(field) || current[field] != after[field]) {
          return false;
        }
      }
      if (!await canRestore(snapshot)) {
        throw StateError('封面备份已不在（超过 ${backupRetention.inDays} 天会被清理）');
      }
    }
    for (final BookArtSnapshot snapshot in snapshots.reversed) {
      await restore(snapshot);
    }
    return true;
  });

  static String _instanceKey(Directory thumbnailsDirectory) =>
      p.normalize(thumbnailsDirectory.absolute.path);

  /// 测试接缝：丢掉全部单例（换临时目录后重读）。
  @visibleForTesting
  static void resetForTesting() => _instances.clear();

  final Directory thumbnailsDirectory;
  final DateTime Function() _now;
  FushiDatabase _database;
  ItemScrapeStore _itemScrape;

  void _bind(FushiDatabase database, ItemScrapeStore? itemScrape) {
    if (itemScrape != null) {
      _database = database;
      _itemScrape = itemScrape;
    } else if (!identical(database, _database)) {
      _database = database;
      _itemScrape = ItemScrapeStore(database);
      _legacyMigration = null;
    }
  }

  /// 刮削层是数据目录里的受管文件：每个改动入口先过存储只读门（与库同一个判据）。
  static void _ensureWritable(String what) =>
      ManagedFileWrites.ensureWritable('book art $what');

  /// 撤销备份保留多久（与书元数据写回同口径）。
  static const Duration backupRetention = Duration(days: 30);

  Directory get _coverDir => _coverDirIn(thumbnailsDirectory);

  /// 卷封面与来源记录所在目录（`<thumbnails>/scraped`）。
  static Directory _coverDirIn(Directory thumbnailsDirectory) =>
      Directory(p.join(thumbnailsDirectory.path, 'scraped'));

  /// 旧版横幅目录（BUG-6012 前横幅单独存在这里）；只有 [migrateLegacyBanners] 读。
  Directory get _legacyBannerDir =>
      Directory(p.join(thumbnailsDirectory.path, 'scraped_banners'));
  Directory get _backupDir =>
      Directory(p.join(thumbnailsDirectory.path, 'undo_backups', 'book_art'));

  /// 有卷封面文件的 bookKey 哈希；null = 还没扫目录。
  Set<String>? _coverHashes;

  /// 已读过的元数据（键是 bookKey 哈希；值 null = 没有元数据文件）。
  final Map<String, BookArtRecord?> _records = <String, BookArtRecord?>{};

  /// bookKey → 文件名（sha1 十六进制，避开超长 / 特殊字符）。
  static String fileKeyFor(String bookKey) =>
      sha1.convert(utf8.encode(bookKey)).toString();

  /// 卷封面文件路径（不论存在与否）。
  String coverPathFor(String bookKey) =>
      _coverPathIn(thumbnailsDirectory, bookKey);

  static String _coverPathIn(Directory thumbnailsDirectory, String bookKey) =>
      p.join(_coverDirIn(thumbnailsDirectory).path, fileKeyFor(bookKey));

  String _recordPathFor(String bookKey) => '${coverPathFor(bookKey)}.json';

  static String _safeName(String key) =>
      key.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');

  Set<String> _scanCovers() {
    final Set<String>? cached = _coverHashes;
    if (cached != null) return cached;
    final Set<String> found = <String>{};
    final Directory dir = _coverDir;
    if (dir.existsSync()) {
      for (final FileSystemEntity e in dir.listSync(followLinks: false)) {
        if (e is! File) continue;
        final String name = p.basename(e.path);
        if (name.contains('.')) continue; // 元数据 / 临时文件
        found.add(name);
      }
    }
    return _coverHashes = found;
  }

  /// 这本书有没有刮削卷封面（只查内存；首次调用扫一次目录）。
  bool hasCover(String bookKey) => _scanCovers().contains(fileKeyFor(bookKey));

  /// 这本书的刮削卷封面文件；没有为 null。不逐次 stat。
  File? coverFileFor(String bookKey) =>
      hasCover(bookKey) ? File(coverPathFor(bookKey)) : null;

  /// 这本书的来源元数据（读一次后缓存）。
  BookArtRecord? recordFor(String bookKey) {
    final String hash = fileKeyFor(bookKey);
    if (_records.containsKey(hash)) return _records[hash];
    BookArtRecord? record;
    final File file = File(_recordPathFor(bookKey));
    if (file.existsSync()) record = _readRecordFile(file);
    return _records[hash] = record;
  }

  static BookArtRecord? _readRecordFile(File file) {
    try {
      final Object? json = jsonDecode(file.readAsStringSync());
      if (json is Map) {
        return BookArtRecord.fromJson(Map<String, Object?>.from(json));
      }
    } on FormatException catch (e) {
      ErrorLogService.instance.logDiagnostic('BookArtStore.recordFor', '$e');
    } on FileSystemException catch (e) {
      ErrorLogService.instance.logDiagnostic('BookArtStore.recordFor', '$e');
    }
    return null;
  }

  /// 编辑弹窗要展示「封面取自 X / 署名 / 移除」的那份记录：有卷封面、或只有横幅
  /// （本地更清晰时只写了横幅）都算；只剩否决记录 / 没有刮削层为 null。
  BookArtRecord? displayableRecordFor(String bookKey) {
    final BookArtRecord? record = recordFor(bookKey);
    if (hasCover(bookKey) || record?.bannerKey != null) return record;
    return null;
  }

  /// [bookKeys] 里有没有任何一本的刮削层来自 MangaBaka（署名用）。
  bool anyFromMangaBaka(Iterable<String> bookKeys) =>
      bookKeys.any((String k) => recordFor(k)?.usesMangaBaka ?? false);

  // ── 横幅 = 书的背景图（item_images backdrop，经 ItemScrapeStore）──

  /// 书在 `item_images` 里的身份（epub = `EpubBooks.uid`）；书不在库为 null。
  Future<ItemScrapeKey?> _itemKeyOf(String bookKey) async {
    final String? uid = await _database.resolveEpubBookUid(bookKey);
    return uid == null ? null : ItemScrapeKey(MediaKind.epub, uid);
  }

  Future<ItemImageRow?> _backdropOf(ItemScrapeKey key) =>
      _itemScrape.firstImage(key, MediaImageKind.backdrop);

  /// [row] 是不是本层从 [url] 贴上去的那张：共用图（[isItemSharedImageRow]，只有
  /// 批量贴图写得出这种文件名）且 `source_url` 是 [url]。单看 URL 不够：书籍刮削 /
  /// 手选恰好用了同一张图的 URL 时，那张背景图仍归它们。
  static bool _isFetched(ItemImageRow? row, String? url) =>
      row != null &&
      url != null &&
      row.sourceUrl == url &&
      isItemSharedImageRow(row);

  static BookArtBannerState _stateOf(ItemImageRow? row, String? appliedUrl) {
    if (row == null) return BookArtBannerState.none;
    return _isFetched(row, appliedUrl)
        ? BookArtBannerState.fetched
        : BookArtBannerState.other;
  }

  /// 这本书现在的背景图相对本层（按当前记录）的归属。书不在库为 none。
  Future<BookArtBannerState> bannerStateOf(String bookKey) async {
    final ItemScrapeKey? key = await _itemKeyOf(bookKey);
    if (key == null) return BookArtBannerState.none;
    return _stateOf(
      await _backdropOf(key),
      recordFor(bookKey)?.appliedBannerUrl,
    );
  }

  /// 把横幅 [banner]（来自 [url]）贴成这本书的背景图（同 URL 的文件各卷共用）。
  ///
  /// **覆盖策略**（BUG-6012）：只在书没有背景图、或现在那张就是本层贴的（从
  /// [ownedUrl]——调用方传更新记录前的 [BookArtRecord.appliedBannerUrl]——或 [url]
  /// 贴上的共用图，[_isFetched]）时写；书籍刮削 / 手选来的背景图不覆盖，返回 false。
  /// 「获取各卷封面与横幅」是整套系列的批量动作，单本已有的背景图更具体，也是用户
  /// 自己刮 / 选来的。书不在库也返回 false。判断与写入经 [ItemScrapeStore] 的条件
  /// 写在那一格的写事务里原子完成，中间插不进书籍刮削 / 手选；用户选的图（v187 段 8 来源锁）在
  /// 那一格的写事务里先于这里的条件让路，同样返回 false。
  Future<bool> applyBanner(
    String bookKey,
    File banner, {
    required String url,
    String? ownedUrl,
  }) => _writes.runReentrant(bookKey, () async {
    final ItemScrapeKey? key = await _itemKeyOf(bookKey);
    if (key == null) return false;
    bool alreadyThere = false;
    final String? written = await _itemScrape.writeScrapedSharedImageFromFile(
      key,
      MediaImageKind.backdrop,
      banner,
      sourceUrl: url,
      when: (ItemImageRow? row) {
        if (_isFetched(row, url) &&
            File(rootRegistry.localPathOrEmpty(row!.path)).existsSync()) {
          alreadyThere = true;
          return false;
        }
        return row == null || _isFetched(row, url) || _isFetched(row, ownedUrl);
      },
    );
    if (written == null) return alreadyThere;
    notifyListeners();
    return true;
  });

  /// 撤掉这本书背景图——只在它就是本层从 [url] 贴上的那张（[_isFetched]）时；别的
  /// 来源不动。判断与撤除在那一格的写事务里原子完成。返回是否撤了。
  Future<bool> clearBannerFrom(String bookKey, {required String url}) =>
      _writes.runReentrant(bookKey, () async {
        final ItemScrapeKey? key = await _itemKeyOf(bookKey);
        if (key == null) return false;
        final bool cleared = await _itemScrape.clearScrapedImage(
          key,
          MediaImageKind.backdrop,
          when: (ItemImageRow? row) => _isFetched(row, url),
        );
        if (cleared) notifyListeners();
        return cleared;
      });

  /// 撤掉当前记录说本层贴上去的那张横幅（还是那张时）。
  Future<void> _clearAppliedBanner(String bookKey) async {
    final String? url = recordFor(bookKey)?.appliedBannerUrl;
    if (url != null) await clearBannerFrom(bookKey, url: url);
  }

  /// 本层贴在这本书背景图上、文件还在的那张横幅；没有为 null。
  Future<File?> _appliedBannerFile(String bookKey) async {
    final ItemScrapeKey? key = await _itemKeyOf(bookKey);
    if (key == null) return null;
    final ItemImageRow? row = await _backdropOf(key);
    if (_stateOf(row, recordFor(bookKey)?.appliedBannerUrl) !=
        BookArtBannerState.fetched) {
      return null;
    }
    final File file = File(rootRegistry.localPathOrEmpty(row!.path));
    return file.existsSync() ? file : null;
  }

  Future<void>? _legacyMigration;

  /// 把旧版 `scraped_banners/` 里的横幅搬进书的背景图（BUG-6012），搬完删掉旧目录。
  /// 旧目录在就是「还有活」的快速标记：没有它直接返回。
  ///
  /// **逐条推进**：只搬还是旧版布局的记录（[BookArtRecord.bannerOnBackdrop] 为
  /// false），每条先把记录改成新布局落盘再贴图——之后无论贴图、删旧目录哪一步失败，
  /// 重跑都跳过它，不会把已搬过、之后被用户清掉的横幅再贴回去。每条按与获取相同的
  /// 覆盖策略处理：书没有背景图 → 贴上（文件同 URL 共用）；背景图已经是那张 →
  /// 保留；书已有别处来的背景图、旧横幅文件不在 / 坏了、书已不在库 → 记录去掉横幅
  /// （本层没有贴上任何东西）。「没有背景图才贴」在附加图那一格的写事务里原子判断，
  /// 期间的书籍刮削 / 手选不会被覆盖。
  ///
  /// 启动时由 `AppModel` 初始化收尾触发一次（与其它按数据幂等的启动搬家同处）；
  /// 本层所有会动横幅的写入口（获取、清除、否决、撤销）也先等它跑完。
  Future<void> migrateLegacyBanners() =>
      _legacyMigration ??= _migrateLegacyBanners();

  Future<void> _migrateLegacyBanners() async {
    final Directory legacy = _legacyBannerDir;
    if (!legacy.existsSync()) return;
    try {
      final Directory covers = _coverDir;
      if (covers.existsSync()) {
        for (final FileSystemEntity e in covers.listSync(followLinks: false)) {
          if (e is! File || !e.path.endsWith('.json')) continue;
          final BookArtRecord? record = _readRecordFile(e);
          final String? bannerKey = record?.bannerKey;
          if (record == null || bannerKey == null || record.bannerOnBackdrop) {
            continue;
          }
          // 先认领再贴：从这一刻起这条记录是新布局，重跑不再碰它。
          final BookArtRecord claimed = record.withBannerOf(record);
          await write(record: claimed);
          final bool kept = await _migrateLegacyBanner(
            claimed,
            File(p.join(legacy.path, _safeName(bannerKey))),
          );
          if (!kept) await write(record: claimed.withBannerOf(null));
        }
      }
      // 贴上的背景图行先落盘：旧目录是它们唯一的来源。
      await _database.flushCommitsToDisk();
      await legacy.delete(recursive: true);
    } catch (e, stack) {
      // 文件还被占着 / 库忙：旧目录留着，下一次调用接着搬（已搬的记录已改成新布局，
      // 跳过）。
      _legacyMigration = null;
      ErrorLogService.instance.log('BookArtStore.migrateLegacy', e, stack);
    }
  }

  /// 一条旧记录的横幅：贴上 / 已贴着返回 true；按覆盖策略或文件问题贴不上返回 false。
  Future<bool> _migrateLegacyBanner(BookArtRecord record, File legacy) async {
    final String? url = record.bannerUrl;
    final ItemScrapeKey? key = await _itemKeyOf(record.bookKey);
    if (url == null || key == null) return false;
    if (!legacy.existsSync()) return _isFetched(await _backdropOf(key), url);
    bool alreadyThere = false;
    try {
      final String? written = await _itemScrape.writeScrapedSharedImageFromFile(
        key,
        MediaImageKind.backdrop,
        legacy,
        sourceUrl: url,
        when: (ItemImageRow? row) {
          if (row == null) return true;
          alreadyThere = _isFetched(row, url);
          return false;
        },
      );
      return written != null || alreadyThere;
    } on CoverImageInvalidException catch (e) {
      ErrorLogService.instance.logDiagnostic(
        'BookArtStore.migrateLegacy',
        '$e',
      );
      return false;
    }
  }

  // ── 卷封面 + 记录 ──

  /// 写入一本书的刮削层：[coverBytes] 非空时写卷封面（原子写 + 解码缓存驱逐），
  /// 元数据整份替换。[coverBytes] 为 null 时保留已有卷封面文件不动（只更新元数据，
  /// 例如只拿到了横幅）；[removeCover] 时删掉已有卷封面（换了系列，旧图不属于它）。
  /// 只写本层文件；横幅（书背景图）由 [applyBanner] / [clearBannerFrom] 写。
  Future<void> write({
    required BookArtRecord record,
    List<int>? coverBytes,
    bool removeCover = false,
  }) => _writes.runReentrant(record.bookKey, () async {
    _ensureWritable('write');
    final String bookKey = record.bookKey;
    await _coverDir.create(recursive: true);
    if (coverBytes == null && removeCover) {
      await _deleteCover(bookKey);
    } else if (coverBytes != null) {
      await writeCoverBytesAtomically(
        bytes: coverBytes,
        destPath: coverPathFor(bookKey),
      );
      _scanCovers().add(fileKeyFor(bookKey));
    }
    final File meta = File(_recordPathFor(bookKey));
    final File tmp = File('${meta.path}.tmp');
    await tmp.writeAsString(jsonEncode(record.toJson()), flush: true);
    if (meta.existsSync()) await meta.delete();
    await tmp.rename(meta.path);
    _records[fileKeyFor(bookKey)] = record;
    notifyListeners();
  });

  Future<void> _deleteCover(String bookKey) async {
    final File cover = File(coverPathFor(bookKey));
    if (cover.existsSync()) {
      await cover.delete();
      await evictImageCacheForFile(cover);
    }
    _scanCovers().remove(fileKeyFor(bookKey));
  }

  /// 盘上每本有来源记录的书一条（直接读 `scraped/*.json`，不走内存缓存：存储页要的是盘上
  /// 此刻的样子）。记录读不出、或记录里的 bookKey 与文件名对不上的跳过。
  Future<List<BookArtLayer>> layers() async {
    final Directory dir = _coverDir;
    if (!await dir.exists()) return const <BookArtLayer>[];
    final List<BookArtLayer> out = <BookArtLayer>[];
    await for (final FileSystemEntity e in dir.list(followLinks: false)) {
      if (e is! File || p.extension(e.path) != '.json') continue;
      final BookArtLayer? layer = await _layerFromRecord(e);
      if (layer != null) out.add(layer);
    }
    return out;
  }

  /// [coverPath] 这张卷封面所属那本书的刮削层（重读盘上的来源记录，删之前判钉选用）；
  /// 不是本层的卷封面、或没有记录为 null。
  Future<BookArtLayer?> layerAt(String coverPath) async {
    if (!p.equals(p.dirname(coverPath), _coverDir.path)) return null;
    return _layerFromRecord(File('$coverPath.json'));
  }

  Future<BookArtLayer?> _layerFromRecord(File record) async {
    final BookArtRecord parsed;
    try {
      final Object? json = jsonDecode(await record.readAsString());
      if (json is! Map) return null;
      parsed = BookArtRecord.fromJson(Map<String, Object?>.from(json));
    } on FormatException catch (e) {
      ErrorLogService.instance.logDiagnostic('BookArtStore.layers', '$e');
      return null;
    } on FileSystemException {
      return null;
    }
    final String cover = coverPathFor(parsed.bookKey);
    if (!p.equals('$cover.json', record.path)) return null;
    return BookArtLayer(
      bookKey: parsed.bookKey,
      coverPath: cover,
      recordPath: record.path,
      pinned: parsed.pinned,
      seriesTitle: parsed.seriesTitle,
      volume: parsed.volume,
    );
  }

  /// 删除一本书的刮削层（卷封面 + 元数据 + 本层贴上的横幅；别处来的背景图不动）。书
  /// 还在库里时用（清除、存储页按书删）；删书收尾用 [discardForDeletedBook]。
  Future<void> remove(String bookKey) =>
      updateBooks(<String>[bookKey], () async {
        _ensureWritable('remove');
        await _clearAppliedBanner(bookKey);
        await _deleteLayerFiles(bookKey);
      });

  /// 删书收尾：只删本层自己的文件（卷封面 + 元数据）。本层贴在书背景图上的横幅是书的
  /// `item_images` 行，已随删书事务删掉（`deleteEpubBook` 清附加图行），文件由受管文件
  /// 账本回收——这里不碰库，所以只要缩略图目录（互联 host 删书收尾只持有它）。这个目录的
  /// 存储已经开着就经它删（内存索引一起改、通知监听者）；没开过就只删盘上文件。
  static Future<void> discardForDeletedBook(
    Directory thumbnailsDirectory,
    String bookKey,
  ) async {
    _ensureWritable('remove');
    final BookArtStore? live = _instances[_instanceKey(thumbnailsDirectory)];
    if (live != null) {
      await live._writes.run(bookKey, () => live._deleteLayerFiles(bookKey));
      return;
    }
    final File cover = File(_coverPathIn(thumbnailsDirectory, bookKey));
    final File meta = File('${cover.path}.json');
    if (cover.existsSync()) {
      await cover.delete();
      await evictImageCacheForFile(cover);
    }
    if (meta.existsSync()) await meta.delete();
  }

  Future<void> _deleteLayerFiles(String bookKey) async {
    final String hash = fileKeyFor(bookKey);
    final File meta = File(_recordPathFor(bookKey));
    await _deleteCover(bookKey);
    if (meta.existsSync()) await meta.delete();
    _records[hash] = null;
    notifyListeners();
  }

  /// 用户判定这本书的刮削封面贴错了：删掉卷封面与本层贴上的横幅，只留否决记录
  /// （把这张图的 URL 记进 [BookArtRecord.rejectedCoverUrls]），重刮不会再把它写回来。
  Future<void> rejectCover(String bookKey) =>
      updateBooks(<String>[bookKey], () async {
        _ensureWritable('reject cover');
        final BookArtRecord? previous = recordFor(bookKey);
        final String? url = previous?.coverUrl;
        final List<String> rejected = <String>[
          ...?previous?.rejectedCoverUrls,
          if (url != null && !(previous!.rejectedCoverUrls.contains(url))) url,
        ];
        if (rejected.isEmpty) {
          await remove(bookKey);
          return;
        }
        await _clearAppliedBanner(bookKey);
        await write(
          record: BookArtRecord.rejection(
            bookKey: bookKey,
            rejectedCoverUrls: rejected,
            scrapedAt: _now().millisecondsSinceEpoch,
          ),
          removeCover: true,
        );
      });

  // ── 撤销快照 ──

  /// 写入 / 清除前调用：把旧刮削层（卷封面、本层贴上的横幅、元数据）备份出来，返回
  /// 可撤销的快照。横幅也备份：清除时它随最后一行被回收，撤销要能把它拿回来。
  ///
  /// 横幅备份按内容寻址（`banner_<sha256>`）：一次获取 / 清除整套几十卷，各卷快照
  /// 共用同一份，不按卷各复制一份。每次被快照用到都把修改时间刷成现在，过期清理按
  /// 修改时间判（名字里没有时间戳），所以它跟最后一份引用它的快照一起过期。
  Future<BookArtSnapshot> snapshot(String bookKey) async {
    _ensureWritable('snapshot');
    await migrateLegacyBanners();
    final BookArtRecord? record = recordFor(bookKey);
    final File cover = File(coverPathFor(bookKey));
    final File? banner = await _appliedBannerFile(bookKey);
    if (!cover.existsSync() && banner == null) {
      return BookArtSnapshot(bookKey: bookKey, record: record);
    }
    return _inBackupDir(() async {
      await _backupDir.create(recursive: true);
      await _pruneBackups();
      final int stamp = _now().microsecondsSinceEpoch;
      String? coverBackup;
      if (cover.existsSync()) {
        coverBackup = p.join(
          _backupDir.path,
          '${stamp}_${fileKeyFor(bookKey)}',
        );
        await cover.copy(coverBackup);
      }
      final String? bannerBackup = banner == null
          ? null
          : await _backupBanner(banner);
      return BookArtSnapshot(
        bookKey: bookKey,
        record: record,
        coverBackupPath: coverBackup,
        bannerBackupPath: bannerBackup,
      );
    });
  }

  /// 备份目录的写入与过期清理串行进行：获取按并发逐卷做快照，同系列各卷共用一份
  /// 横幅备份——「已有就复用 + 刷新修改时间」与别的快照的「写同一份」「按修改时间
  /// 清理」不能交错（否则撞「目标已存在」，或刚决定复用的备份被清掉）。
  Future<void> _backupDirTail = Future<void>.value();

  Future<T> _inBackupDir<T>(Future<T> Function() body) {
    final Future<T> run = _backupDirTail.then((_) => body());
    _backupDirTail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  /// 共用横幅文件 → 内容摘要（键含长度与修改时间；共用文件已在就不会被覆盖写，
  /// 一次获取 / 清除整套只读一遍）。
  final Map<String, ({int length, DateTime modified, String digest})>
  _bannerDigests = <String, ({int length, DateTime modified, String digest})>{};

  Future<String> _bannerDigest(File banner) async {
    final FileStat stat = await banner.stat();
    final ({int length, DateTime modified, String digest})? known =
        _bannerDigests[banner.path];
    if (known != null &&
        known.length == stat.size &&
        known.modified == stat.modified) {
      return known.digest;
    }
    final String digest = sha256.convert(await banner.readAsBytes()).toString();
    _bannerDigests[banner.path] = (
      length: stat.size,
      modified: stat.modified,
      digest: digest,
    );
    return digest;
  }

  /// 把 [banner] 备份成内容寻址的 `banner_<sha256>`（已有就复用），刷新它的修改
  /// 时间，返回备份路径。只在 [_inBackupDir] 里调用。
  Future<String> _backupBanner(File banner) async {
    final File backup = File(
      p.join(_backupDir.path, 'banner_${await _bannerDigest(banner)}'),
    );
    if (!backup.existsSync()) {
      final File tmp = File('${backup.path}.tmp');
      if (tmp.existsSync()) await tmp.delete(); // 上次中断留下的半截
      await banner.copy(tmp.path);
      await tmp.rename(backup.path);
    }
    // `File.copy` 在 Windows / macOS 上保留源文件的修改时间；按修改时间判过期，
    // 这里显式刷成「最近一次被快照用到」（调用方持有备份目录锁，清理插不进来）。
    await backup.setLastModified(_now());
    return backup.path;
  }

  /// 丢弃一份没用上的快照（写入失败时、恢复完之后），删掉它的卷封面备份。横幅备份
  /// 是同系列各卷快照共用的，不在这里删（别的快照可能还要用），由过期清理回收。
  Future<void> discardSnapshot(BookArtSnapshot snapshot) async {
    final String? path = snapshot.coverBackupPath;
    if (path == null) return;
    try {
      final File f = File(path);
      if (f.existsSync()) await f.delete();
    } on FileSystemException catch (e) {
      ErrorLogService.instance.logDiagnostic('BookArtStore.discard', '$e');
    }
  }

  /// [snapshot] 还能不能完整恢复（卷封面备份在；要恢复的横幅已经贴在书上或其备份
  /// 在）。撤销多本前先逐本检查，避免恢复到一半才发现缺备份。
  Future<bool> canRestore(BookArtSnapshot snapshot) async {
    final String? cover = snapshot.coverBackupPath;
    if (cover != null && !File(cover).existsSync()) return false;
    final String? url = snapshot.record?.appliedBannerUrl;
    final String? bannerBackup = snapshot.bannerBackupPath;
    if (url != null &&
        bannerBackup != null &&
        !File(bannerBackup).existsSync()) {
      final ItemScrapeKey? key = await _itemKeyOf(snapshot.bookKey);
      final ItemImageRow? row = key == null ? null : await _backdropOf(key);
      if (!_isFetched(row, url)) return false;
    }
    return true;
  }

  /// 把刮削层恢复成 [snapshot]（之前没有 → 清除）。备份已不在时抛 [StateError]
  /// （不拿别的图凑数）；调用方应先用 [canRestore] 逐本检查。
  ///
  /// 记录里的横幅四项只在横幅真的恢复到书上时才照快照写回；书的背景图位置已被
  /// 别处来的图占着（按覆盖策略不动它）时记录不认领横幅，不留指向别人图片的署名。
  @visibleForTesting
  Future<void> restore(BookArtSnapshot snapshot) =>
      updateBooks(<String>[snapshot.bookKey], () async {
        _ensureWritable('restore');
        final BookArtRecord? record = snapshot.record;
        final String? backup = snapshot.coverBackupPath;
        if (record == null && backup == null) {
          await remove(snapshot.bookKey);
          return;
        }
        if (!await canRestore(snapshot)) {
          throw StateError('封面备份已不在（超过 ${backupRetention.inDays} 天会被清理）');
        }
        final bool bannerRestored = await _restoreBanner(snapshot);
        final List<int>? bytes = backup == null
            ? null
            : await File(backup).readAsBytes();
        final BookArtRecord restored =
            record ??
            BookArtRecord(
              bookKey: snapshot.bookKey,
              source: '',
              seriesId: '',
              seriesTitle: '',
              scrapedAt: _now().millisecondsSinceEpoch,
            );
        await write(
          record: restored.withBannerOf(bannerRestored ? record : null),
          coverBytes: bytes,
          // 之前只有元数据、没有卷封面文件：删掉现在的卷封面。
          removeCover: backup == null,
        );
        await discardSnapshot(snapshot);
      });

  /// 书背景图恢复到快照时本层贴的那张，返回快照的横幅是否在书上（恢复了 / 本来就
  /// 贴着）。快照有横幅且有备份：按与获取同一覆盖策略贴回（[applyBanner]：书没有
  /// 背景图或现在是本层按当前记录贴的才换；别处来的不覆盖）。快照没有可贴回的横幅：
  /// 撤掉现在本层贴的那张（已经就是快照那张时保留）。判断与写入都在那一格的写事务里原子完成。
  Future<bool> _restoreBanner(BookArtSnapshot snapshot) async {
    final ItemScrapeKey? key = await _itemKeyOf(snapshot.bookKey);
    if (key == null) return false;
    final String? want = snapshot.record?.appliedBannerUrl;
    final String? current = recordFor(snapshot.bookKey)?.appliedBannerUrl;
    final String? bannerBackup = snapshot.bannerBackupPath;
    if (want != null &&
        bannerBackup != null &&
        File(bannerBackup).existsSync()) {
      return applyBanner(
        snapshot.bookKey,
        File(bannerBackup),
        url: want,
        ownedUrl: current,
      );
    }
    bool wantedThere = false;
    final bool cleared = await _itemScrape.clearScrapedImage(
      key,
      MediaImageKind.backdrop,
      when: (ItemImageRow? row) {
        if (_isFetched(row, want)) {
          wantedThere = true;
          return false;
        }
        return _isFetched(row, current);
      },
    );
    if (cleared) notifyListeners();
    return wantedThere;
  }

  /// 当前状态摘要（撤销前判「之后又被改过」）：卷封面文件 sha256 + 元数据时间戳 +
  /// 书背景图的来源与文件（别处换了背景图——哪怕 URL 相同——也算改过）。
  Future<Map<String, Object?>> fingerprint(String bookKey) async {
    final File cover = File(coverPathFor(bookKey));
    final ItemScrapeKey? key = await _itemKeyOf(bookKey);
    final ItemImageRow? backdrop = key == null ? null : await _backdropOf(key);
    return <String, Object?>{
      'coverSha': cover.existsSync()
          ? sha256.convert(await cover.readAsBytes()).toString()
          : null,
      'recordSha': sha256
          .convert(utf8.encode(jsonEncode(recordFor(bookKey)?.toJson())))
          .toString(),
      'scrapedAt': recordFor(bookKey)?.scrapedAt,
      'bannerKey': recordFor(bookKey)?.bannerKey,
      'backdrop': backdrop == null ? null : (backdrop.sourceUrl ?? ''),
      'backdropFile': backdrop == null
          ? null
          : p.basename(backdrop.path.encode()),
    };
  }

  Future<void> _pruneBackups() => pruneUndoBackups(
    _backupDir,
    cutoff: _now().subtract(backupRetention),
    logTag: 'BookArtStore.prune',
  );
}
