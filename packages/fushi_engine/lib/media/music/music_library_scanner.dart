/// 音乐来源库扫描入库（设计 §4.1）：目录遍历 / 标签 / CUE 拆轨全在 Rust
/// （`package:fushi_music`，后台 isolate），这里只把批次换算成 Drift 行落库、软删
/// 消失的文件。
///
/// 远程来源（SFTP / WebDAV / AList，反馈 QAondMh4M5）同一条落库 / 对账路径：列目录与
/// 取字节留在来源访问层（[SourceFileSystem] + [SourceByteReader]），分类 / CUE / 标签 /
/// uid 仍在 Rust（远程游标按区间要字节）。远程文件没有本地路径可供之后再读封面：内嵌
/// 封面与目录封面在扫描时就落进封面缓存，库里写的是缓存里的本地文件。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart' show Value;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/engine_paths.dart' show enginePaths;
import 'package:fushi_engine/media/library_scan/source_file_system.dart';
import 'package:fushi_engine/media/music/disc/music_disc_import.dart';
import 'package:fushi_engine/media/music/music_local_playlists.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:fushi_music/fushi_music.dart';
import 'package:path/path.dart' as p;

/// 音乐来源上次**全量解析**时 Rust 扫描的解析修订号（int，`musicScanParserRevision`）：后缀 = 来源 id。
/// 与当前修订号不一致时扫描器不传已知文件清单、整源重新解析，让解析改动（如 BUG-4493 合写署名拆分）
/// 落到已入库的曲目上，扫完才记下新值。是这台设备曲库（`music_tracks` 等设备本地表）的扫描状态：
/// 设备本地（偏好键登记表的设备本地键族），不进 Profile 快照 / 备份 / 设置同步。
const String kMusicScanParserRevisionPrefKeyPrefix =
    'music_scan_parser_revision::';

/// 一次音乐来源扫描的结果。
class MusicScanSummary {
  const MusicScanSummary({
    required this.trackCount,
    required this.parsedTrackCount,
    required this.unchangedFileCount,
    required this.removedTrackCount,
    required this.errors,
    this.importedPlaylistCount = 0,
    this.updatedPlaylistCount = 0,
  });

  /// 扫描后本来源的在库曲目数。
  final int trackCount;

  /// 本次重新解析了标签的曲目数（新增或文件变了）。
  final int parsedTrackCount;

  /// 没变、跳过解析的文件数。
  final int unchangedFileCount;

  /// 本次软删的曲目数（文件消失）。
  final int removedTrackCount;

  /// 读不了的文件 / 目录（路径 → 原因）。
  final List<MusicScanError> errors;

  /// 本次新导入的播放列表文件数（`.m3u` / `.m3u8`，见 music_local_playlists.dart）。
  final int importedPlaylistCount;

  /// 本次按文件原地更新的自动导入歌单数（列表文件变了、歌单没被用户改过）。
  final int updatedPlaylistCount;

  /// 给来源行 `lastScanError` 的摘要；全部成功为 null。
  String? get errorSummary => errors.isEmpty
      ? null
      : '${errors.length} file(s) could not be read. First: '
            '${errors.first.path} — ${errors.first.message}';
}

/// 扫描批次 → Drift 行的纯换算（可单测，不碰数据库与原生库）。
///
/// [coverPathOf]：给出专辑封面要写的路径（缺省 = 曲目的目录封面）。远程曲目由调用方
/// 换成封面缓存里的本地文件，并令 [embeddedCoverReadable] 为 false——远程文件之后读不了
/// 内嵌封面（封面已由 [coverPathOf] 落了缓存），不写 `hasEmbeddedCover` / `coverTrackUid`。
MusicScanBatchWrite musicScanBatchWriteOf(
  Iterable<MusicScannedTrack> tracks, {
  required int? sourceId,
  required int now,
  String? Function(MusicScannedTrack track)? coverPathOf,
  bool embeddedCoverReadable = true,
}) {
  final List<MusicTracksCompanion> trackRows = <MusicTracksCompanion>[];
  final Map<String, MusicAlbumsCompanion> albums =
      <String, MusicAlbumsCompanion>{};
  final Map<String, MusicArtistsCompanion> artists =
      <String, MusicArtistsCompanion>{};
  final List<MusicTrackCreditsCompanion> credits =
      <MusicTrackCreditsCompanion>[];
  for (final MusicScannedTrack t in tracks) {
    trackRows.add(
      MusicTracksCompanion.insert(
        trackUid: t.trackUid,
        sourceId: Value<int?>(sourceId),
        path: rootRegistry.toStored(t.path),
        cueStartMs: Value<int?>(t.cueStartMs),
        cueEndMs: Value<int?>(t.cueEndMs),
        durationMs: Value<int?>(t.durationMs),
        codec: Value<String?>(t.codec),
        sampleRate: Value<int?>(t.sampleRate),
        bitDepth: Value<int?>(t.bitDepth),
        channels: Value<int?>(t.channels),
        bitrate: Value<int?>(t.bitrateKbps),
        isLossless: Value<bool>(t.isLossless),
        title: t.title,
        titleSort: Value<String?>(t.titleSort),
        artistCredit: Value<String?>(t.artistCredit),
        albumUid: Value<String?>(t.albumUid),
        discNo: Value<int?>(t.discNo),
        trackNo: Value<int?>(t.trackNo),
        year: Value<int?>(t.year),
        genre: Value<String?>(t.genre),
        rgTrackGain: Value<double?>(t.rgTrackGain),
        rgTrackPeak: Value<double?>(t.rgTrackPeak),
        rgAlbumGain: Value<double?>(t.rgAlbumGain),
        rgAlbumPeak: Value<double?>(t.rgAlbumPeak),
        // 文件变了 / 新文件：之前的 R128 现扫结果作废（增益列已被新标签覆盖），重扫。
        r128ScannedAt: const Value<int?>(null),
        mbRecordingId: Value<String?>(t.mbRecordingId),
        mbWorkId: Value<String?>(t.mbWorkId),
        fileMtimeAt: t.fileMtimeMs,
        fileSize: t.fileSize,
        hasEmbeddedCover: Value<bool>(
          t.hasEmbeddedCover && embeddedCoverReadable,
        ),
        addedAt: now,
      ),
    );
    final String? albumUid = t.albumUid;
    final String? albumTitle = t.albumTitle;
    if (albumUid != null && albumTitle != null) {
      final MusicAlbumsCompanion? prev = albums[albumUid];
      // 同一批里同一张专辑多首：封面取第一个有的（目录图优先于内嵌图）；没有封面的
      // 曲目不写封面列（absent），不会把别的批次已写的封面冲成 NULL。
      final String? cover = coverPathOf == null
          ? t.folderCoverPath
          : coverPathOf(t);
      final bool hasCover =
          prev != null &&
          prev.coverPath.present &&
          prev.coverPath.value != null;
      albums[albumUid] = MusicAlbumsCompanion.insert(
        albumUid: albumUid,
        title: albumTitle,
        titleSort: Value<String?>(t.albumTitleSort),
        albumArtistCredit: Value<String?>(t.albumArtist),
        releaseDate: Value<String?>(t.releaseDate),
        catalogNo: Value<String?>(t.catalogNo),
        totalDiscs: Value<int?>(t.discTotal),
        mbReleaseId: Value<String?>(t.mbReleaseId),
        mbReleaseGroupId: Value<String?>(t.mbReleaseGroupId),
        coverPath: hasCover
            ? prev.coverPath
            : (cover != null
                  ? Value<StoredPath?>(rootRegistry.toStored(cover))
                  : const Value<StoredPath?>.absent()),
        coverTrackUid: prev != null && prev.coverTrackUid.present
            ? prev.coverTrackUid
            : (t.hasEmbeddedCover && embeddedCoverReadable
                  ? Value<String?>(t.trackUid)
                  : const Value<String?>.absent()),
        addedAt: now,
        updatedAt: now,
      );
    }
    int ord = 0;
    for (final MusicScanCredit c in t.credits) {
      artists.putIfAbsent(
        c.artistUid,
        () => MusicArtistsCompanion.insert(
          artistUid: c.artistUid,
          name: c.name,
          addedAt: now,
        ),
      );
      credits.add(
        MusicTrackCreditsCompanion.insert(
          trackUid: t.trackUid,
          artistUid: c.artistUid,
          role: c.role,
          creditName: c.name,
          ord: Value<int>(ord++),
        ),
      );
    }
  }
  return MusicScanBatchWrite(
    tracks: trackRows,
    albums: albums.values.toList(),
    artists: artists.values.toList(),
    credits: credits,
  );
}

/// 扫描结果流的来源（真 app = Rust 后台 isolate；测试注入替身）。
typedef MusicRootScanner =
    Stream<MusicScanBatch> Function(
      String root, {
      bool recursive,
      Map<String, ({int mtimeMs, int size})> known,
    });

Stream<MusicScanBatch> _nativeScanner(
  String root, {
  bool recursive = true,
  Map<String, ({int mtimeMs, int size})> known =
      const <String, ({int mtimeMs, int size})>{},
}) => scanMusicRoot(root, recursive: recursive, known: known);

/// 远程扫描结果流的来源（真 app = Rust 远程游标 [scanMusicListing]；测试注入替身）。
typedef MusicListingScanner =
    Stream<MusicScanBatch> Function({
      required String root,
      required List<MusicListedFile> files,
      required Map<String, Uint8List> cueBytes,
      required MusicRangeFetcher fetch,
      Map<String, ({int mtimeMs, int size})> known,
    });

Stream<MusicScanBatch> _nativeListingScanner({
  required String root,
  required List<MusicListedFile> files,
  required Map<String, Uint8List> cueBytes,
  required MusicRangeFetcher fetch,
  Map<String, ({int mtimeMs, int size})> known =
      const <String, ({int mtimeMs, int size})>{},
}) => scanMusicListing(
  root: root,
  files: files,
  cueBytes: cueBytes,
  fetch: fetch,
  known: known,
);

/// 远程曲目的封面缓存文件名（按远程路径派生，同一张图重扫覆盖同一个文件）。
String musicRemoteCoverFileName(String remotePath, Uint8List bytes) {
  final String digest = sha1.convert(remotePath.codeUnits).toString();
  return 'remote-$digest${_imageExtensionOf(bytes)}';
}

String _imageExtensionOf(Uint8List b) {
  if (b.length >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E) {
    return '.png';
  }
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
    return '.jpg';
  }
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return '.webp';
  }
  return '.img';
}

/// 远程扫描同时在途的整文件读取数（CUE / 播放列表）。
const int kMusicRemoteFileReadConcurrency = 4;

/// 有界并发读 [paths] 的全部字节（至多 [concurrency] 个同时在途）。任一读取失败后不再领新
/// 路径，等已在途的结束后整体抛出第一个错误（与串行时一样：取字节失败整次扫描失败，不据此
/// 软删曲目；也不在已经失败的扫描上继续发远程往返）。
Future<Map<String, Uint8List>> readMusicRemoteFiles(
  List<String> paths,
  SourceByteReader reader, {
  int concurrency = kMusicRemoteFileReadConcurrency,
}) async {
  final Map<String, Uint8List> out = <String, Uint8List>{};
  int next = 0;
  bool failed = false;
  Future<void> worker() async {
    while (!failed && next < paths.length) {
      final String path = paths[next++];
      try {
        out[path] = await reader.readBytes(path);
      } on Object {
        failed = true;
        rethrow;
      }
    }
  }

  await Future.wait(<Future<void>>[
    for (int i = 0; i < concurrency && i < paths.length; i++) worker(),
  ]);
  return out;
}

/// 来源扫描顺带登记目录树里的光盘（演唱会 / MV 合集 DVD·BD，音乐方案 §9.2）：返回登记
/// 失败的盘（路径 → 原因）。
///
/// [recursive] 与来源行一致：不递归的来源只认根本身是不是盘，不下钻子目录（音乐库收视频
/// 来源里的纯音频时登记的单层来源，子目录里常是番剧 BD 原盘，不能被当成音乐专辑）。
typedef MusicDiscRegistrar =
    Future<Map<String, String>> Function(String root, {bool recursive});

/// 播放列表文件字节 → 条目（真 app = Rust [parseMusicPlaylistFile]；测试注入替身）。
typedef MusicPlaylistParser =
    MusicPlaylistFile Function(Uint8List bytes, {String? baseDir});

/// 来源 [sourceId] 已知文件的两份索引：路径 → 指纹（交给 Rust 判「没变」，[reparseAll] 时
/// 为空）与路径键 → 曲目 uid（收尾判「消失」）。整个来源的行在后台 isolate 里读、解路径、
/// 建表，不占调用方 isolate：两万首时在主 isolate 上做要卡两三百毫秒。
///
/// 顶层函数：交给 isolate 的闭包只捕获这几个可发送的参数。
Future<
  ({
    Map<String, ({int mtimeMs, int size})> knownFiles,
    Map<String, List<String>> pendingByPath,
  })
>
_loadKnownMusicFiles(
  FushiSharedConnection connection, {
  required int sourceId,
  required bool reparseAll,
}) => runIsolateWithRoots(() async {
  final FushiDatabase db = await connection.open();
  try {
    final Map<String, ({int mtimeMs, int size})> knownFiles =
        <String, ({int mtimeMs, int size})>{};
    final Map<String, List<String>> pendingByPath = <String, List<String>>{};
    for (final ({String path, int mtimeAt, int size, String trackUid}) k
        in await db.musicTrackFilesOfSource(sourceId)) {
      if (!reparseAll) {
        knownFiles[k.path] = (mtimeMs: k.mtimeAt, size: k.size);
      }
      pendingByPath
          .putIfAbsent(musicTrackPathKey(k.path), () => <String>[])
          .add(k.trackUid);
    }
    return (knownFiles: knownFiles, pendingByPath: pendingByPath);
  } finally {
    await db.close();
  }
}, debugName: 'fushi-music-known-files');

/// 扫描收尾：没再见到的曲目软删，来源成员表对齐。两步都要过一遍整个来源的行，在后台
/// isolate 里经共用连接做；写入的表变更照样通知回调用方的库。返回新软删的曲目数。
Future<int> _settleMusicSource(
  FushiSharedConnection connection, {
  required int sourceId,
  required String rootPath,
  required bool isLocal,
  required Set<String> seenTrackUids,
}) => runIsolateWithRoots(() async {
  final FushiDatabase db = await connection.open();
  try {
    final int removed = await db.softDeleteMissingMusicTracks(
      sourceId: sourceId,
      seenTrackUids: seenTrackUids,
      deletedAt: DateTime.now().millisecondsSinceEpoch,
    );
    await _syncMusicSourceEntries(
      db,
      sourceId: sourceId,
      rootPath: rootPath,
      isLocal: isLocal,
      seenTrackUids: seenTrackUids,
    );
    return removed;
  } finally {
    await db.close();
  }
}, debugName: 'fushi-music-settle-source');

/// 来源成员表（`source_entries`，引擎 [SourceEntryStore]）对齐成本来源的曲目：每个文件
/// 一行（CUE 整轨的多首共用一个文件，代表曲目按 [musicSourceMemberPrefers] 挑，与 v183
/// 回填同一个选法），本轮见到的在场、其余（含软删的）标缺失。曲目的软删 / 隐藏仍由
/// `music_tracks` 自己记（缺失策略 softDelete）。
Future<void> _syncMusicSourceEntries(
  FushiDatabase db, {
  required int sourceId,
  required String rootPath,
  required bool isLocal,
  required Set<String> seenTrackUids,
}) async {
  final Map<String, MusicSourceFileRow> byRel = <String, MusicSourceFileRow>{};
  final Set<String> seenRels = <String>{};
  MusicSourceMemberCandidate candidateOf(MusicSourceFileRow t) =>
      (trackUid: t.trackUid, softDeleted: t.softDeleted);
  for (final MusicSourceFileRow track in await db.musicSourceFileRows(
    sourceId,
  )) {
    final String? rel = sourceEntryRelPath(
      sourceId: sourceId,
      rootPath: rootPath,
      path: rootRegistry.localPathOrEmpty(track.path),
      isLocal: isLocal,
    );
    if (rel == null) continue;
    final MusicSourceFileRow? have = byRel[rel];
    if (have == null ||
        musicSourceMemberPrefers(candidateOf(track), candidateOf(have))) {
      byRel[rel] = track;
    }
    if (seenTrackUids.contains(track.trackUid)) seenRels.add(rel);
  }
  await SourceEntryStore(db).syncMembers(
    sourceId,
    mediaType: SourceLibraryKind.music.dbValue,
    members: <String, SourceMember>{
      for (final MapEntry<String, MusicSourceFileRow> e in byRel.entries)
        e.key: (
          uid: e.value.trackUid,
          sizeBytes: e.value.fileSize,
          mtimeMs: e.value.fileMtimeAt,
          signature: null,
        ),
    },
    seenRels: seenRels,
    nowMs: DateTime.now().millisecondsSinceEpoch,
  );
}

class MusicLibraryScanner {
  MusicLibraryScanner(
    this._db, {
    MusicRootScanner? scanner,
    MusicDiscRegistrar? discRegistrar,
    MusicListingScanner? listingScanner,
    Future<Directory> Function()? coverDirectory,
    MusicPlaylistParser? playlistParser,
    int Function()? parserRevision,
  }) : _playlistParser = playlistParser ?? parseMusicPlaylistFile,
       _parserRevision = parserRevision ?? musicScanParserRevision,
       _scanner = scanner ?? _nativeScanner,
       _discRegistrar =
           discRegistrar ?? MusicDiscImportService(_db).registerDiscsUnder,
       _listingScanner = listingScanner ?? _nativeListingScanner,
       _coverDirectory =
           coverDirectory ?? (() => enginePaths.musicCoversDirectory());

  final FushiDatabase _db;
  final MusicRootScanner _scanner;
  final MusicDiscRegistrar _discRegistrar;
  final MusicListingScanner _listingScanner;
  final Future<Directory> Function() _coverDirectory;
  final MusicPlaylistParser _playlistParser;

  /// Rust 扫描的解析修订号来源（真 app = [musicScanParserRevision]；测试注入替身）。
  final int Function() _parserRevision;

  /// 扫一个**远程**音乐来源（SFTP / WebDAV / AList）：[entries] 是来源访问层列出的条目
  /// （SFTP 已换进 `sftp://` 命名空间，与视频行、播放期解析同一口径），[bytes] 按区间
  /// 取字节。`.cue` 读原始字节交给 Rust 判编码。取字节失败（断网 / 认证）整次扫描抛错，
  /// 不据此软删任何曲目；单个文件读不到只记一条错误。
  Future<MusicScanSummary> scanRemoteSource({
    required int sourceId,
    required String rootPath,
    required List<SourceFileEntry> entries,
    required SourceByteReader bytes,
  }) async {
    final List<MusicListedFile> files = <MusicListedFile>[
      for (final SourceFileEntry e in entries)
        if (!e.isDirectory)
          (path: e.path, mtimeMs: e.modifiedAt, size: e.sizeBytes),
    ];
    // 播放列表文件：Rust 远程游标不认它们，这里读字节、解析、按远程路径拼相对条目。
    // 判据（[musicPlaylistFileAutoImportAction]）说不动的连字节都不取——每个远程文件一次
    // 往返；筛过的经 extraPlaylists 交给 [_importPlaylists]，导入时在事务里再判一次。
    final List<MusicListedFile> playlistFiles = <MusicListedFile>[
      for (final MusicListedFile f in files)
        if (_isPlaylistFile(f.path) &&
            await musicPlaylistFileAutoImportAction(
                  _db,
                  f.path,
                  stamp: _listedStamp(f),
                ) !=
                MusicPlaylistFileAutoImportAction.skip)
          f,
    ];
    // CUE 与待导入的播放列表有界并发地取（远程每个文件一次往返，串行时扫描时延随文件数
    // 线性放大）。CUE 每次都要：库里没记 CUE 文件本身的修改时刻 / 大小与它覆盖了哪些整轨，
    // 在那之前跳过会把分轨曲目当成消失。落库与 Rust 游标「CUE 没变就沿用分轨」的契约见
    // BUG-5707（第 3 批迁移）。
    final Map<String, Uint8List> fetched = await readMusicRemoteFiles(<String>[
      for (final MusicListedFile f in files)
        if (f.path.toLowerCase().endsWith('.cue')) f.path,
      for (final MusicListedFile f in playlistFiles) f.path,
    ], bytes);
    final Map<String, Uint8List> cueBytes = <String, Uint8List>{
      for (final MusicListedFile f in files)
        if (f.path.toLowerCase().endsWith('.cue')) f.path: fetched[f.path]!,
    };
    final List<MusicScanPlaylist> playlists = <MusicScanPlaylist>[
      for (final MusicListedFile f in playlistFiles)
        MusicScanPlaylist(
          f.path,
          mtimeMs: _listedStamp(f).mtimeMs,
          sizeBytes: _listedStamp(f).sizeBytes,
          playlist: resolveRemoteMusicPlaylistEntries(
            f.path,
            _playlistParser(fetched[f.path]!),
          ),
        ),
    ];
    final Map<String, String> coverCache = <String, String>{};
    Directory? coverDir;
    Future<String> cacheCover(String remotePath, Uint8List data) async {
      coverDir ??= await (await _coverDirectory()).create(recursive: true);
      final File f = File(
        p.join(coverDir!.path, musicRemoteCoverFileName(remotePath, data)),
      );
      await f.writeAsBytes(data, flush: true);
      return coverCache[remotePath] = f.path;
    }

    // 远程目录封面：同一张图（一个目录一张）只下载一次。
    final Map<String, Future<String?>> folderCovers =
        <String, Future<String?>>{};
    Future<String?> folderCover(String remotePath) =>
        folderCovers.putIfAbsent(remotePath, () async {
          final Uint8List data = await bytes.readBytes(remotePath);
          if (data.isEmpty) return null;
          return cacheCover(remotePath, data);
        });

    return _ingest(
      sourceId: sourceId,
      rootPath: rootPath,
      isLocal: false,
      open: (Map<String, ({int mtimeMs, int size})> known) => _listingScanner(
        root: rootPath,
        files: files,
        cueBytes: cueBytes,
        fetch: bytes.readRange,
        known: known,
      ),
      onCover: (MusicScanCover c) => cacheCover(c.path, c.bytes),
      prepareBatch: (List<MusicScannedTrack> tracks) async {
        for (final MusicScannedTrack t in tracks) {
          final String? folder = t.folderCoverPath;
          if (folder != null) await folderCover(folder);
        }
      },
      coverPathOf: (MusicScannedTrack t) {
        final String? folder = t.folderCoverPath;
        if (folder != null && coverCache[folder] != null) {
          return coverCache[folder];
        }
        return coverCache[t.path];
      },
      embeddedCoverReadable: false,
      extraPlaylists: playlists,
    );
  }

  /// 本地与远程共用的落库 + 对账：[open] 按已知文件开扫描流；新解析的曲目逐批写库，
  /// 没变的文件只记「还在」，扫完软删本来源下没再出现的曲目。
  Future<MusicScanSummary> _ingest({
    required int sourceId,
    required String rootPath,
    required bool isLocal,
    required Stream<MusicScanBatch> Function(
      Map<String, ({int mtimeMs, int size})> known,
    )
    open,
    Future<void> Function(MusicScanCover cover)? onCover,
    Future<void> Function(List<MusicScannedTrack> tracks)? prepareBatch,
    String? Function(MusicScannedTrack track)? coverPathOf,
    bool embeddedCoverReadable = true,
    // 调用方已按 [musicPlaylistFileAutoImportAction] 筛过的列表（远程扫描）。
    List<MusicScanPlaylist> extraPlaylists = const <MusicScanPlaylist>[],
  }) async {
    // 解析修订号变了（或这个来源从没按当前修订号全量解析过）就不传已知文件：mtime / size
    // 没变的文件也整源重新解析，解析改动（BUG-4493 合写署名拆分等）才落得到存量曲目上——
    // writeMusicScanBatch 按曲目重写 music_track_credits。扫完才记新值，中途失败下次照样全量。
    final String revision = '${_parserRevision()}';
    final String revisionKey =
        '$kMusicScanParserRevisionPrefKeyPrefix$sourceId';
    final bool reparseAll = await _db.getPref(revisionKey) != revision;
    // Rust 把「没变」的文件按它的统一拼法报回来，库里存的可能是旧版本的混合分隔符
    // 写法：按路径键（[musicTrackPathKey]）对，不按原文对，否则没变的曲目全被当成消失。
    // 只保留尚未确认过的旧文件。一次目录枚举可能同时产出成功文件和错误，
    // 已经重解析的文件须以新分轨结果为准，不能再靠父目录的错误留住旧分轨。
    final (
      :Map<String, ({int mtimeMs, int size})> knownFiles,
      :Map<String, List<String>> pendingByPath,
    ) = await _loadKnownMusicFiles(
      await _db.backgroundConnection(),
      sourceId: sourceId,
      reparseAll: reparseAll,
    );

    final Set<String> seen = <String>{};
    final List<MusicScanError> errors = <MusicScanError>[];
    final List<MusicScanPlaylist> playlists = <MusicScanPlaylist>[
      ...extraPlaylists,
    ];
    int parsed = 0;
    int unchanged = 0;
    final int now = DateTime.now().millisecondsSinceEpoch;
    await for (final MusicScanBatch batch in open(knownFiles)) {
      final List<MusicScannedTrack> tracks = <MusicScannedTrack>[];
      for (final MusicScanRecord r in batch.records) {
        switch (r) {
          case MusicScannedTrack():
            tracks.add(r);
          case MusicScanUnchanged(:final String path):
            unchanged++;
            seen.addAll(
              pendingByPath.remove(musicTrackPathKey(path)) ?? const <String>[],
            );
          case MusicScanError():
            errors.add(r);
          case MusicScanCover():
            // 远程曲目的内嵌封面：本地扫描不会产出这种记录（封面之后按路径现读）。
            await onCover?.call(r);
          case MusicScanPlaylist():
            // 本地扫描每次都报回目录里的全部列表文件：只留判据说要动的。
            if (await musicPlaylistFileAutoImportAction(
                  _db,
                  r.path,
                  stamp: (mtimeMs: r.mtimeMs, sizeBytes: r.sizeBytes),
                ) !=
                MusicPlaylistFileAutoImportAction.skip) {
              playlists.add(r);
            }
        }
      }
      if (tracks.isNotEmpty) {
        parsed += tracks.length;
        await prepareBatch?.call(tracks);
        // 库里已有同一个文件的沿用旧 uid（见 writeMusicScanBatch）：记实际落库的 uid。
        final Map<String, String> remapped = await _db.writeMusicScanBatch(
          musicScanBatchWriteOf(
            tracks,
            sourceId: sourceId,
            now: now,
            coverPathOf: coverPathOf,
            embeddedCoverReadable: embeddedCoverReadable,
          ),
        );
        for (final MusicScannedTrack t in tracks) {
          pendingByPath.remove(musicTrackPathKey(t.path));
          seen.add(remapped[t.trackUid] ?? t.trackUid);
        }
      }
    }
    // 读取失败不能证明文件消失。按完整路径段回溯，既能保护单文件和未完整
    // 枚举的子树，又不会把同名前缀的兄弟目录一起保留。两张表共用这份判据。
    bool hasUnreadTracks = false;
    if (errors.isNotEmpty && pendingByPath.isNotEmpty) {
      final Set<String> unread = <String>{
        for (final MusicScanError error in errors)
          musicTrackPathKey(error.path),
      };
      for (final MapEntry<String, List<String>> file in pendingByPath.entries) {
        String key = file.key;
        while (true) {
          if (unread.contains(key)) {
            seen.addAll(file.value);
            hasUnreadTracks = true;
            break;
          }
          final String parent = p.dirname(key);
          if (parent == key) break;
          key = parent;
        }
      }
    }
    final int removed = await _settleMusicSource(
      await _db.backgroundConnection(),
      sourceId: sourceId,
      rootPath: rootPath,
      isLocal: isLocal,
      seenTrackUids: seen,
    );
    // 同一张 CD 只有部分曲目写了专辑艺人时的「同目录同名」并回一张（BUG-5164）不在这里
    // 整源再做：writeMusicScanBatch / softDeleteMissingMusicTracks 各自在同一事务里只对
    // 改动到的目录重算（HBK-AUDIT-027），零变化的增量扫描不读任何归组数据。
    // 沿用旧标签的文件还没用新版解析器读过，不能提前推进来源的解析修订号。
    if (reparseAll && !hasUnreadTracks) {
      await _db.setPref(revisionKey, revision);
    }
    // 歌单没有上锁宿主，不能把上锁来源里的歌单名、路径导入公开列表。
    final ({int created, int updated}) imported =
        await _db.isMusicSourceLocked(sourceId)
        ? (created: 0, updated: 0)
        : await _importPlaylists(playlists, errors);
    return MusicScanSummary(
      trackCount: seen.length,
      parsedTrackCount: parsed,
      unchangedFileCount: unchanged,
      removedTrackCount: removed,
      errors: errors,
      importedPlaylistCount: imported.created,
      updatedPlaylistCount: imported.updated,
    );
  }

  /// 远程列出的文件的指纹：来源报不出修改时刻 / 大小的记 -1（未知，见 [MusicPlaylistFileStamp]）。
  static MusicPlaylistFileStamp _listedStamp(MusicListedFile f) =>
      (mtimeMs: f.mtimeMs ?? -1, sizeBytes: f.size ?? -1);

  static bool _isPlaylistFile(String path) {
    final int dot = path.lastIndexOf('.');
    return dot >= 0 &&
        kMusicPlaylistFileExtensions.contains(
          path.substring(dot + 1).toLowerCase(),
        );
  }

  /// 曲目落库之后再自动导入本次见到的、判据说要动的播放列表文件（条目要对上刚扫进来的
  /// 曲目）：新建或按文件原地更新；一条都没对上的不动，下次扫描再试。单份列表出错记进
  /// [errors]，不影响其余。
  Future<({int created, int updated})> _importPlaylists(
    List<MusicScanPlaylist> pending,
    List<MusicScanError> errors,
  ) async {
    // [pending] 已按 [musicPlaylistFileAutoImportAction] 筛过（远程在取字节前、本地在
    // 收扫描记录时）：一份要动的都没有就不读曲库全表。
    if (pending.isEmpty) return (created: 0, updated: 0);
    final List<MusicTrackRow> library = await _db.listMusicTracks();
    final int now = DateTime.now().millisecondsSinceEpoch;
    int created = 0;
    int updated = 0;
    for (final MusicScanPlaylist pl in pending) {
      try {
        final ({MusicPlaylistAutoImportOutcome outcome, String playlistUid}) r =
            await autoImportMusicPlaylistFile(
              _db,
              path: pl.path,
              file: pl.playlist,
              stamp: (mtimeMs: pl.mtimeMs, sizeBytes: pl.sizeBytes),
              now: now,
              libraryTracks: library,
            );
        switch (r.outcome) {
          case MusicPlaylistAutoImportOutcome.created:
            created++;
          case MusicPlaylistAutoImportOutcome.updated:
            updated++;
          case MusicPlaylistAutoImportOutcome.unchanged:
          case MusicPlaylistAutoImportOutcome.skipped:
          case MusicPlaylistAutoImportOutcome.noMatches:
            break;
        }
      } on Object catch (e) {
        errors.add(MusicScanError(pl.path, '$e'));
      }
    }
    return (created: created, updated: updated);
  }

  /// 扫一个音乐来源（本地目录）。原生库缺失（[NativeLibraryUnavailableError]）与根不可读
  /// （[MusicScanRootError]）照常抛给调用方：前者是部署缺陷，后者由来源行记录错误。
  Future<MusicScanSummary> scanSource({
    required int sourceId,
    required String rootPath,
    bool recursive = true,
  }) async {
    final MusicScanSummary summary = await _ingest(
      sourceId: sourceId,
      rootPath: rootPath,
      isLocal: true,
      open: (Map<String, ({int mtimeMs, int size})> known) =>
          _scanner(rootPath, recursive: recursive, known: known),
    );
    // 盘不是音频文件，Rust 扫描不认；登记成专辑（章节由用户在专辑页导入）。
    final List<MusicScanError> discErrors = <MusicScanError>[
      for (final MapEntry<String, String> f in (await _discRegistrar(
        rootPath,
        recursive: recursive,
      )).entries)
        MusicScanError(f.key, f.value),
    ];
    if (discErrors.isEmpty) return summary;
    return MusicScanSummary(
      trackCount: summary.trackCount,
      parsedTrackCount: summary.parsedTrackCount,
      unchangedFileCount: summary.unchangedFileCount,
      removedTrackCount: summary.removedTrackCount,
      errors: <MusicScanError>[...summary.errors, ...discErrors],
      importedPlaylistCount: summary.importedPlaylistCount,
      updatedPlaylistCount: summary.updatedPlaylistCount,
    );
  }
}
