/// 音声 / ASMR 专辑的 DLsite 资料（拍板台 NCzkl6oLnf）引擎侧编排：专辑 → 作品编号
/// （`musicAlbumDlsiteWorkId`）→ DLsite product.json + 评分端点 → 原始快照落
/// `music_metadata_raw_snapshots` → R-18 作品默认把专辑标成 NSFW → 专辑没有封面时补
/// DLsite 主图（拍板台 NCzkl6oLnf-adult-cover：主图照补，封面归「模糊 NSFW 封面」管）。
///
/// 只认作品编号（文件夹 / 专辑名 / 目录编号里带的 `RJ…`），不按名模糊搜。
/// 出站经 `DlsiteClient`（全应用代理装配、跨实例 700 ms 节流）。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart' show enginePaths;
import 'package:fushi_engine/media/metadata/dlsite/dlsite_client.dart';
import 'package:fushi_engine/media/metadata/image_download.dart';
import 'package:fushi_engine/media/music/metadata/music_dlsite_album.dart';
import 'package:fushi_engine/media/music/metadata/music_metadata_models.dart';
import 'package:path/path.dart' as p;

/// 整张专辑能不能自动交给外部服务（按专辑 / 整库识别的默认判据：上锁专辑不出境）。
typedef MusicAlbumsAutoShareLoader =
    Future<bool Function(String? albumUid)> Function(FushiDatabase db);

Future<bool Function(String? albumUid)> defaultMusicAlbumsMayAutoShare(
  FushiDatabase db,
) async {
  final Set<String> locked = await db.lockedEntryKeys(TagHostKind.musicAlbum);
  return (String? albumUid) => !locked.contains(albumUid);
}

/// 按请求区域造 DLsite 客户端（测试注入假客户端）。
typedef MusicDlsiteClientFactory = DlsiteClient Function(String locale);

/// 一张专辑的 DLsite 状态：认出的编号 + 已取到的快照（没取过为 null）。
class MusicDlsiteAlbumInfo {
  const MusicDlsiteAlbumInfo({required this.id, this.snapshot, this.fetchedAt});

  final DlsiteWorkId id;
  final MusicDlsiteSnapshot? snapshot;

  /// 快照写入时刻（毫秒）。
  final int? fetchedAt;

  bool get fetched => snapshot != null;
}

/// 曲库批量取 DLsite 资料的统计。
class MusicDlsiteLibraryReport {
  /// 认出编号、这次需要取的专辑数。
  int total = 0;

  /// 取到作品资料的。
  int matched = 0;

  /// DLsite 上查无此作的。
  int notFound = 0;

  /// 网络 / 结构错误的。
  int failed = 0;

  Map<String, Object?> toJson() => <String, Object?>{
    'total': total,
    'matched': matched,
    'notFound': notFound,
    'failed': failed,
  };
}

String _defaultDlsiteLocale() => dlsiteLocaleFor('ja');

class MusicDlsiteScraper {
  MusicDlsiteScraper({
    required FushiDatabase? Function() database,
    String Function()? locale,
    MusicDlsiteClientFactory? clientFactory,
    Future<File> Function(String url)? downloadImage,
    Future<Directory> Function()? coverDirectory,
    int Function()? clock,
    MusicAlbumsAutoShareLoader? albumsMayAutoShare,
  }) : _database = database,
       _locale = locale ?? _defaultDlsiteLocale,
       _clientFactory =
           clientFactory ?? ((String l) => DlsiteClient(locale: l)),
       _download = downloadImage ?? downloadImageToTempFile,
       _coverDirectory =
           coverDirectory ?? (() => enginePaths.musicCoversDirectory()),
       _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch),
       _albumsMayAutoShare =
           albumsMayAutoShare ?? defaultMusicAlbumsMayAutoShare;

  final FushiDatabase? Function() _database;
  final String Function() _locale;
  final MusicDlsiteClientFactory _clientFactory;
  final Future<File> Function(String url) _download;
  final Future<Directory> Function() _coverDirectory;
  final int Function() _clock;
  final MusicAlbumsAutoShareLoader _albumsMayAutoShare;

  static final String _provider = MusicMetadataProviderKind.dlsite.wire;

  /// 专辑对应的作品编号（专辑不在 / 认不出为 null）。
  Future<DlsiteWorkId?> workIdForAlbum(String albumUid) async {
    final FushiDatabase? db = _database();
    if (db == null) return null;
    final MusicAlbumRow? album = await db.getMusicAlbum(albumUid);
    if (album == null) return null;
    return _workIdOf(album, await db.listMusicTracks(albumUid: albumUid));
  }

  DlsiteWorkId? _workIdOf(MusicAlbumRow album, List<MusicTrackRow> tracks) =>
      musicAlbumDlsiteWorkId(
        title: album.title,
        catalogNo: album.catalogNo,
        trackPaths: <String>[
          for (final MusicTrackRow t in tracks)
            rootRegistry.localPathOrEmpty(t.path),
        ],
      );

  /// 专辑的编号与已缓存的快照；认不出编号为 null。不发请求。
  Future<MusicDlsiteAlbumInfo?> albumInfo(String albumUid) async {
    final FushiDatabase? db = _database();
    if (db == null) return null;
    final DlsiteWorkId? id = await workIdForAlbum(albumUid);
    if (id == null) return null;
    return _cached(db, id);
  }

  /// 作品 [id] 已缓存的快照（没取过时 `snapshot` 为 null）。不发请求。
  Future<MusicDlsiteAlbumInfo?> cachedInfo(DlsiteWorkId id) async {
    final FushiDatabase? db = _database();
    return db == null ? null : _cached(db, id);
  }

  Future<MusicDlsiteAlbumInfo> _cached(
    FushiDatabase db,
    DlsiteWorkId id,
  ) async {
    final MusicMetadataRawSnapshotRow? row = await db.getMusicRawSnapshot(
      provider: _provider,
      snapshotKind: kMusicDlsiteSnapshotKind,
      externalId: id.value,
    );
    if (row == null) return MusicDlsiteAlbumInfo(id: id);
    return MusicDlsiteAlbumInfo(
      id: id,
      snapshot: decodeMusicDlsiteSnapshot(row.rawJson, id),
      fetchedAt: row.fetchedAt,
    );
  }

  /// 取（或重取）一张专辑的 DLsite 资料并落库。认不出编号返回 null；网络 / 结构错误
  /// 抛 [DlsiteException]（调用方提示）。
  Future<MusicDlsiteAlbumInfo?> scrapeAlbum(String albumUid) async {
    final FushiDatabase? db = _database();
    if (db == null) return null;
    final MusicAlbumRow? album = await db.getMusicAlbum(albumUid);
    if (album == null || !(await _albumsMayAutoShare(db))(albumUid)) {
      return null;
    }
    final List<MusicTrackRow> tracks = await db.listMusicTracks(
      albumUid: albumUid,
    );
    final DlsiteWorkId? id = _workIdOf(album, tracks);
    if (id == null) return null;
    return _scrape(db, album, tracks, id);
  }

  Future<MusicDlsiteAlbumInfo> _scrape(
    FushiDatabase db,
    MusicAlbumRow album,
    List<MusicTrackRow> tracks,
    DlsiteWorkId id,
  ) async {
    final String locale = _locale();
    final DlsiteClient client = _clientFactory(locale);
    final String product;
    String? rating;
    try {
      product = await client.fetchProductBody(id);
      // 查无此作就不打评分端点；评分端点失败不影响主数据。
      if (parseDlsiteProductJson(product, id) != null) {
        try {
          rating = await client.fetchRatingBody(id);
        } on DlsiteException {
          rating = null;
        }
      }
    } finally {
      client.close();
    }
    final int now = _clock();
    await db.upsertMusicRawSnapshot(
      MusicMetadataRawSnapshotsCompanion.insert(
        provider: _provider,
        snapshotKind: kMusicDlsiteSnapshotKind,
        externalId: id.value,
        rawJson: encodeMusicDlsiteSnapshot(
          productBody: product,
          ratingBody: rating,
          locale: locale,
        ),
        fetchedAt: now,
      ),
    );
    final MusicDlsiteAlbumInfo info = await _cached(db, id);
    await _applyToAlbum(db, album, tracks, id, info.snapshot?.work);
    return info;
  }

  /// 把作品资料落到一张专辑上：先按分级标 NSFW，再补封面（先标后补，补上的 R-18
  /// 主图一出现就是模糊的）。
  Future<void> _applyToAlbum(
    FushiDatabase db,
    MusicAlbumRow album,
    List<MusicTrackRow> tracks,
    DlsiteWorkId id,
    DlsiteWork? work,
  ) async {
    if (work == null) return;
    if (work.ageCategory?.isAdult ?? false) {
      await _markAdultByDefault(db, album.albumUid);
    }
    final String? coverUrl = work.coverUrl;
    if (coverUrl != null) {
      await _maybeSetCover(db, album, tracks, id, coverUrl);
    }
  }

  /// R-18 作品的专辑默认是 NSFW：只在这张专辑的 NSFW 标记从没动过（两只时钟都空）
  /// 时标上。用户取消过（或别的设备同步来取消）就尊重用户，重取资料不再标回去。
  /// 「没动过才标」在库里一条语句判定并写入，与并发落库的取消之间没有空档
  /// （HBK-AUDIT-216）。
  Future<void> _markAdultByDefault(FushiDatabase db, String albumUid) => db
      .markMediaNsfwIfUndecided(TagHostKind.musicAlbum, albumUid, at: _clock());

  /// 专辑没有目录封面、曲目也没有内嵌封面、封面没上锁 → 用 DLsite 主图。
  /// 目录图 / 内嵌图是用户自己文件里的，优先级更高，不覆盖。
  Future<void> _maybeSetCover(
    FushiDatabase db,
    MusicAlbumRow album,
    List<MusicTrackRow> tracks,
    DlsiteWorkId id,
    String coverUrl,
  ) async {
    if (album.coverPath != null) return;
    if (tracks.any((MusicTrackRow t) => t.hasEmbeddedCover)) return;
    final Set<String> locks = await db.listMusicLockedFields(
      entityKind: 'album',
      entityUid: album.albumUid,
    );
    if (locks.contains('cover')) return;
    final File tmp;
    try {
      tmp = await _download(coverUrl);
    } on ImageDownloadException {
      // 主图下不来（网络 / 非图片响应）不影响资料；下次刷新 / 整库识别再试。
      // 只兜下载这一步：封面目录写不进、落库失败是本地故障，照常抛给调用方。
      return;
    }
    try {
      final Directory dir = await _coverDirectory();
      if (!dir.existsSync()) await dir.create(recursive: true);
      final File target = File(
        p.join(dir.path, 'dlsite_${id.value}${_coverExtension(coverUrl)}'),
      );
      await tmp.copy(target.path);
      await db.setMusicAlbumScrapedCover(
        albumUid: album.albumUid,
        coverPath: rootRegistry.toStored(target.path),
        updatedAt: _clock(),
      );
    } finally {
      if (tmp.existsSync()) {
        try {
          tmp.deleteSync();
        } on FileSystemException {
          // 临时文件删不掉留给系统清理。
        }
      }
    }
  }

  /// 封面文件扩展名取主图 URL 的（下载器的临时文件一律是 `.img`，看不出格式）；
  /// 认不出的按 `.jpg`（DLsite 主图实际都是 JPEG）。
  static String _coverExtension(String coverUrl) {
    final String ext = p.url
        .extension(Uri.tryParse(coverUrl)?.path ?? coverUrl)
        .toLowerCase();
    return const <String>{'.jpg', '.jpeg', '.png', '.webp'}.contains(ext)
        ? ext
        : '.jpg';
  }

  /// 曲库里认得出编号、还没取过资料的专辑逐张取（串行，DLsite 客户端自带节流）。
  /// 同一部作品分在几张专辑里（分卷 / 特典）：资料只取一次，分级标记与封面各自补。
  ///
  /// 分两趟：第一趟只读（认编号、查缓存），不下载不写库；第二趟逐项落地，**每一项
  /// （缓存命中的专辑、要联网取的作品、同作品的其余专辑）开始前都查 [cancelled]**——
  /// 取消后不再有任何下载、改元数据或写 NSFW（HBK-AUDIT-229）。
  Future<MusicDlsiteLibraryReport> scrapeLibrary({
    bool Function()? cancelled,
  }) async {
    final MusicDlsiteLibraryReport report = MusicDlsiteLibraryReport();
    final FushiDatabase? db = _database();
    if (db == null) return report;
    bool isCancelled() => cancelled?.call() ?? false;
    final List<_CachedApply> cachedHits = <_CachedApply>[];
    final Map<DlsiteWorkId, List<_AlbumTracks>> todo =
        <DlsiteWorkId, List<_AlbumTracks>>{};
    final Map<DlsiteWorkId, DlsiteWork?> cachedWorks =
        <DlsiteWorkId, DlsiteWork?>{};
    final bool Function(String? albumUid) mayAutoShare =
        await _albumsMayAutoShare(db);
    for (final MusicAlbumRow album in await db.listMusicAlbums()) {
      if (isCancelled()) return report;
      if (!mayAutoShare(album.albumUid)) continue;
      final List<MusicTrackRow> tracks = await db.listMusicTracks(
        albumUid: album.albumUid,
      );
      final DlsiteWorkId? id = _workIdOf(album, tracks);
      if (id == null) continue;
      final List<_AlbumTracks>? pending = todo[id];
      if (pending != null) {
        pending.add((album: album, tracks: tracks));
        continue;
      }
      if (!cachedWorks.containsKey(id)) {
        final MusicDlsiteAlbumInfo cached = await _cached(db, id);
        if (!cached.fetched) {
          todo[id] = <_AlbumTracks>[(album: album, tracks: tracks)];
          continue;
        }
        cachedWorks[id] = cached.snapshot?.work;
      }
      cachedHits.add((
        target: (album: album, tracks: tracks),
        id: id,
        work: cachedWorks[id],
      ));
    }
    report.total = todo.length;
    for (final _CachedApply hit in cachedHits) {
      if (isCancelled()) return report;
      await _applyToAlbum(
        db,
        hit.target.album,
        hit.target.tracks,
        hit.id,
        hit.work,
      );
    }
    for (final MapEntry<DlsiteWorkId, List<_AlbumTracks>> job in todo.entries) {
      if (isCancelled()) break;
      final _AlbumTracks first = job.value.first;
      try {
        final MusicDlsiteAlbumInfo info = await _scrape(
          db,
          first.album,
          first.tracks,
          job.key,
        );
        final DlsiteWork? work = info.snapshot?.work;
        if (work != null) {
          report.matched++;
        } else {
          report.notFound++;
        }
        for (final _AlbumTracks other in job.value.skip(1)) {
          if (isCancelled()) return report;
          await _applyToAlbum(db, other.album, other.tracks, job.key, work);
        }
      } on DlsiteException {
        report.failed++;
      }
    }
    return report;
  }
}

typedef _AlbumTracks = ({MusicAlbumRow album, List<MusicTrackRow> tracks});

/// 资料已缓存的专辑：第二趟直接按缓存的作品资料补分级标记与封面。
typedef _CachedApply = ({
  _AlbumTracks target,
  DlsiteWorkId id,
  DlsiteWork? work,
});

/// 控制通道输出的 JSON 形状（`music.album.dlsite`）。
Map<String, Object?> musicDlsiteInfoJson(MusicDlsiteAlbumInfo info) {
  final MusicDlsiteSnapshot? snap = info.snapshot;
  final DlsiteWork? w = snap?.work;
  return <String, Object?>{
    'workId': info.id.value,
    'pageUrl': info.id.pageUrl,
    'status': snap == null ? 'none' : (w == null ? 'not_found' : 'matched'),
    'fetchedAt': info.fetchedAt,
    if (snap?.locale != null) 'locale': snap!.locale,
    if (w != null) ...<String, Object?>{
      'title': w.title,
      'circle': w.circle,
      'voiceActors': w.voiceActors,
      'authors': w.authors,
      'scenarioWriters': w.scenarioWriters,
      'illustrators': w.illustrators,
      'musicians': w.musicians,
      'tags': w.genres,
      'workType': w.workTypeLabel ?? w.workType,
      'ageCategory': w.ageCategory?.name,
      'releaseDate': w.releaseDate?.toIso8601String().substring(0, 10),
      'rating': w.rating?.average,
      'ratingCount': w.rating?.count,
      'downloads': w.rating?.downloads,
      'wishlists': w.rating?.wishlists,
      'coverUrl': w.coverUrl,
    },
  };
}
