/// v183 宿主步骤 `d2/layout_server`：把 v182 服务端的数据目录布局搬到与 app 相同的布局
/// （第 3 批 D2-server，设计 §2.5 H2、§10 Q9「服务端搬到 app 的布局」）。
///
/// 搬什么（全部在 `<data_dir>` 之内，同盘改名，不复制大文件）：
///
/// | v182 落点 | 现在（与 app 同） |
/// |---|---|
/// | `<data_dir>/interconnect/*`（互联基目录：`sync-data`、`sync-tls`、指纹表、远程 OCR 任务…） | `<support>/*`（互联基目录就是 support 根） |
/// | `<support>/dictionaries/*` | `<documents>/dictionaryResources/*` |
/// | `<support>/manual_torrents/*` | `<documents>/manual_torrents/*` |
/// | `<support>/torrent/*`（`resume/`、`peer_leases.json`） | `<documents>/anime_downloads/*` |
/// | `<documents>/downloads/*`（下载落盘根） | `<documents>/anime_downloads/content/*` |
/// | `<support>/local_audio_<n>.db`（及 `-wal` / `-shm`） | `<support>/local_audio/` |
/// | `<tmp>/content_hash_cache.json` | `<cache>/content_hash_cache.json` |
/// | `<tmp>/fushidicts`、`<tmp>/graphic_sub_tracks`、`<tmp>/screen_ocr`（可重建缓存 / 临时工作目录） | 删除 |
///
/// 库里要跟着改的值（[ServerLayoutStep.apply]，与账本同一个事务）：
///
/// - `local_audio_dbs` 偏好里 v182 语义的内部副本（文件名是 `local_audio_<n>.db` 的条目；v182
///   按文件名把它重挂到库目录）改成 `fushi-root://support/local_audio/<文件名>`。
/// - 落在被搬目录里的本地来源根（`media_sources.root_path`：服务端自己的下载来源就在
///   `<documents>/downloads`）改成新位置。根的**定义**是绝对路径（设计 §3.1），根一挪定义
///   就得跟着改；来源里的文件存的是相对来源根 / 下载根的逻辑路径，一个字节不用动。
///
/// 下载下来的文件本身在 v183 `d2/*` 段里已经按 v182 布局的下载根（[serverV182MigrationRoots]）
/// 存成 `fushi-root://downloads/…`，搬目录只换 `downloads` 根的落点。
///
/// 崩溃纪律（`host_steps.dart`）：[prepare] 只做冲突检查（目标里已有同名的不同东西就在改库
/// 之前拒绝，宿主中止启动、管理员处理后重启）；[apply] 在账本事务里改值；[finish] 按磁盘
/// 现状搬（每个子项一次改名，已搬的源不在了就跳过），任何时候崩溃下次启动都从剩下的
/// 接着搬——[finish] 对已完成的步骤每次启动都会再调，所以它只看磁盘，不依赖 [prepare] 的
/// 状态。数据目录里的东西搬到一半时任何服务都还没起（宿主步骤在服务之前跑）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/sync/local_audio_library_store.dart'
    show LocalAudioLibraryStore;
import 'package:fushi_server/src/server_paths.dart';
import 'package:path/path.dart' as p;

/// v182 的互联基目录名（`<data_dir>/interconnect`）。
const String kServerV182InterconnectDirName = 'interconnect';

/// 目标里已有同名的不同东西：不覆盖、不合并成谁也说不清的样子，交给管理员处理。
final class ServerLayoutConflictException implements Exception {
  /// 见字段。
  const ServerLayoutConflictException(this.source, this.target);

  /// 要搬的旧位置。
  final String source;

  /// 已被占用的新位置。
  final String target;

  @override
  String toString() =>
      'ServerLayoutConflictException: cannot move $source to $target: the '
      'target already exists. Merge or remove one of them by hand, then '
      'restart fushi_server (layout step ${V183HostStepId.d2LayoutServer.id}).';
}

/// 一项搬迁：把 [source] 目录的每个子项挪进 [target] 目录（[source] 本身挪完删掉）；或者
/// [file] 为 true 时把 [source] 这个文件改名成 [target]。
final class _Move {
  const _Move.children(this.source, this.target) : file = false;
  const _Move.file(this.source, this.target) : file = true;

  final String source;
  final String target;
  final bool file;
}

/// `d2/layout_server` 的实现（见库文档）。
final class ServerLayoutStep extends FileHostStep {
  /// [paths] 是当前（新布局）的数据目录。
  ServerLayoutStep(this.paths) : super(V183HostStepId.d2LayoutServer);

  /// 数据目录。
  final ServerPaths paths;

  String get _v182Interconnect =>
      p.join(paths.dataDir, kServerV182InterconnectDirName);
  String get _v182Dictionaries => p.join(paths.support.path, 'dictionaries');
  String get _v182ManualTorrents =>
      p.join(paths.support.path, 'manual_torrents');
  String get _v182Torrent => p.join(paths.support.path, 'torrent');
  String get _v182Downloads =>
      p.join(paths.documents.path, kServerV182DownloadsDirName);
  String get _v182ContentHashCache =>
      p.join(paths.temp.path, 'content_hash_cache.json');

  /// 下载数据根 `<documents>/anime_downloads`（fastResume 与租约文件的上一级）。
  String get _downloadDataRoot => paths.torrentResume.parent.path;

  /// v182 留在临时根里的可重建缓存 / 临时工作目录（新布局在别处，旧的直接删）。
  List<String> get _v182Caches => <String>[
    p.join(paths.temp.path, 'fushidicts'),
    p.join(paths.temp.path, 'graphic_sub_tracks'),
    p.join(paths.temp.path, 'screen_ocr'),
  ];

  /// 目录级搬迁（按顺序）。本地音频库副本是按文件名挑的一组文件，另算（[_localAudioMoves]）。
  List<_Move> get _directoryMoves => <_Move>[
    _Move.children(_v182Interconnect, paths.syncData.path),
    _Move.children(_v182Dictionaries, paths.dictionaryResources.path),
    _Move.children(
      _v182ManualTorrents,
      paths.area(EngineStorageArea.manualTorrents).path,
    ),
    _Move.children(_v182Torrent, _downloadDataRoot),
    _Move.children(_v182Downloads, paths.downloads.path),
    _Move.file(
      _v182ContentHashCache,
      paths.area(EngineStorageArea.contentHashCache).path,
    ),
  ];

  /// `<support>` 顶层的本地音频库副本（`local_audio_<n>.db` 与 `-wal` / `-shm`）→
  /// `<support>/local_audio/`。
  List<_Move> _localAudioMoves() {
    final Directory support = paths.support;
    if (!support.existsSync()) return const <_Move>[];
    return <_Move>[
      for (final FileSystemEntity e in support.listSync(followLinks: false))
        if (e is File && _localAudioFile.hasMatch(p.basename(e.path)))
          _Move.file(
            e.path,
            p.join(paths.localAudioLibraries.path, p.basename(e.path)),
          ),
    ];
  }

  static final RegExp _localAudioFile = RegExp(
    r'^local_audio_\d+\.db(-wal|-shm)?$',
  );
  static final RegExp _localAudioDb = RegExp(r'^local_audio_\d+\.db$');

  List<_Move> _allMoves() => <_Move>[..._directoryMoves, ..._localAudioMoves()];

  @override
  Future<void> prepare() async {
    for (final _Move move in _allMoves()) {
      _checkConflicts(move);
    }
  }

  /// [move] 会不会撞上目标里已有的东西（同名目录两边都是目录时往下比）。
  void _checkConflicts(_Move move) {
    if (move.file) {
      if (File(move.source).existsSync() &&
          FileSystemEntity.typeSync(move.target, followLinks: false) !=
              FileSystemEntityType.notFound) {
        throw ServerLayoutConflictException(move.source, move.target);
      }
      return;
    }
    final Directory source = Directory(move.source);
    if (!source.existsSync()) return;
    for (final FileSystemEntity child in source.listSync(followLinks: false)) {
      final String target = p.join(move.target, p.basename(child.path));
      final FileSystemEntityType existing = FileSystemEntity.typeSync(
        target,
        followLinks: false,
      );
      if (existing == FileSystemEntityType.notFound) continue;
      if (child is Directory && existing == FileSystemEntityType.directory) {
        _checkConflicts(_Move.children(child.path, target));
        continue;
      }
      throw ServerLayoutConflictException(child.path, target);
    }
  }

  @override
  Future<Map<String, Object?>> apply(FushiDatabase db) async {
    final int localAudio = await _rewriteLocalAudioEntries(db);
    final List<Map<String, Object?>> sources = await _rewriteSourceRoots(db);
    return <String, Object?>{
      'moves': <Map<String, String>>[
        for (final _Move m in _directoryMoves)
          <String, String>{'from': m.source, 'to': m.target},
        <String, String>{
          'from': p.join(paths.support.path, 'local_audio_<n>.db'),
          'to': paths.localAudioLibraries.path,
        },
      ],
      'localAudioEntriesRewritten': localAudio,
      'sourceRootsRewritten': sources,
    };
  }

  /// `local_audio_dbs` 里 v182 的内部副本（文件名形如 `local_audio_<n>.db`，v182 不论记的
  /// 绝对前缀是什么都按文件名重挂到库目录）→ 新库目录下的逻辑路径。返回改了几条。
  Future<int> _rewriteLocalAudioEntries(FushiDatabase db) async {
    const String key = LocalAudioLibraryStore.entriesPrefKey;
    final String? raw = await db.getPref(key);
    if (raw == null) return 0;
    final Object? decoded = PrefCodec.decode<Object?>(raw, null);
    if (decoded is! String || decoded.isEmpty) return 0;
    final Object? list;
    try {
      list = jsonDecode(decoded);
    } on FormatException {
      return 0;
    }
    if (list is! List<Object?>) return 0;
    int rewritten = 0;
    final List<Object?> out = <Object?>[
      for (final Object? entry in list)
        if (entry is Map<String, Object?> && entry['path'] is String)
          () {
            final String? moved = _movedLocalAudioPath(
              entry['path']! as String,
            );
            if (moved == null) return entry;
            rewritten++;
            return <String, Object?>{...entry, 'path': moved};
          }()
        else
          entry,
    ];
    if (rewritten == 0) return 0;
    await db.putPrefRowUnstamped(key, PrefCodec.encode(jsonEncode(out)));
    return rewritten;
  }

  /// [stored]（库内形态）若是 v182 的内部副本，返回新库目录下的逻辑路径文本；否则 null。
  String? _movedLocalAudioPath(String stored) {
    final String name;
    try {
      name = switch (StoredPath.parse(stored)) {
        RootedPath(:final String rel) => rel.split('/').last,
        ExternalPath(:final String absolute) => _basenameAnySeparator(absolute),
        SourcePath() || UriPath() => '',
      };
    } on FormatException {
      return null;
    }
    if (!_localAudioDb.hasMatch(name)) return null;
    final EngineStorageArea area = EngineStorageArea.localAudioLibraries;
    return StoredPath.inRoot(area.root, '${area.relativePath}/$name').encode();
  }

  static String _basenameAnySeparator(String path) {
    final int cut = path.lastIndexOf('/') > path.lastIndexOf(r'\')
        ? path.lastIndexOf('/')
        : path.lastIndexOf(r'\');
    return cut < 0 ? path : path.substring(cut + 1);
  }

  /// 落在被搬目录里的本地来源根改到新位置。返回改了哪些（id、旧、新）。
  Future<List<Map<String, Object?>>> _rewriteSourceRoots(
    FushiDatabase db,
  ) async {
    final List<Map<String, Object?>> changed = <Map<String, Object?>>[];
    for (final MediaSourceRow row in await db.getAllMediaSources()) {
      if (row.transport != 'local' || row.rootPath.isEmpty) continue;
      final String root = p.normalize(row.rootPath);
      for (final _Move move in _directoryMoves) {
        if (move.file) continue;
        final String from = p.normalize(move.source);
        if (!p.equals(root, from) && !p.isWithin(from, root)) continue;
        final String moved = p.normalize(
          p.join(move.target, p.relative(root, from: from)),
        );
        await db.customStatement(
          'UPDATE media_sources SET root_path = ? WHERE id = ?',
          <Object?>[moved, row.id],
        );
        changed.add(<String, Object?>{
          'id': row.id,
          'from': row.rootPath,
          'to': moved,
        });
        break;
      }
    }
    return changed;
  }

  @override
  Future<void> finish() async {
    for (final _Move move in _allMoves()) {
      if (move.file) {
        await _moveFile(move.source, move.target);
      } else {
        await _moveChildren(Directory(move.source), move.target);
      }
    }
    for (final String cache in _v182Caches) {
      final FileSystemEntityType type = FileSystemEntity.typeSync(
        cache,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) continue;
      await (type == FileSystemEntityType.directory
              ? Directory(cache)
              : File(cache))
          .delete(recursive: true);
    }
  }

  static Future<void> _moveFile(String source, String target) async {
    final File file = File(source);
    if (!file.existsSync()) return;
    if (FileSystemEntity.typeSync(target, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw ServerLayoutConflictException(source, target);
    }
    await Directory(p.dirname(target)).create(recursive: true);
    await _rename(file, target);
  }

  /// 把 [source] 的每个子项挪进 [target]（同名目录两边都在时往下合并），挪空后删掉 [source]。
  static Future<void> _moveChildren(Directory source, String target) async {
    if (!source.existsSync()) return;
    await Directory(target).create(recursive: true);
    for (final FileSystemEntity child in source.listSync(followLinks: false)) {
      final String to = p.join(target, p.basename(child.path));
      final FileSystemEntityType existing = FileSystemEntity.typeSync(
        to,
        followLinks: false,
      );
      if (existing == FileSystemEntityType.notFound) {
        await _rename(child, to);
      } else if (child is Directory &&
          existing == FileSystemEntityType.directory) {
        await _moveChildren(child, to);
      } else {
        throw ServerLayoutConflictException(child.path, to);
      }
    }
    await source.delete();
  }

  /// 同盘改名。改不动（典型：旧目录是单独挂载的卷，跨文件系统不能改名）时报出两边路径与
  /// 原因、中止启动，由管理员把挂载点换到新位置后重启——不退回「复制再删」：大目录复制要
  /// 双倍空间、半途崩溃会留下两份，且挂载点本身也删不掉。
  static Future<void> _rename(FileSystemEntity entity, String target) async {
    try {
      await entity.rename(target);
    } on FileSystemException catch (e) {
      throw ServerLayoutMoveException(entity.path, target, e);
    }
  }
}

/// 旧落点改名到新落点失败（见 [ServerLayoutStep] 的 `_rename`）。
final class ServerLayoutMoveException implements Exception {
  /// 见字段。
  const ServerLayoutMoveException(this.source, this.target, this.cause);

  /// 要搬的旧位置。
  final String source;

  /// 新位置。
  final String target;

  /// 改名失败的原因（原样）。
  final FileSystemException cause;

  @override
  String toString() =>
      'ServerLayoutMoveException: cannot move $source to $target ($cause). '
      'If the old directory is a separately mounted volume, mount it at the '
      'new location instead, then restart fushi_server (layout step '
      '${V183HostStepId.d2LayoutServer.id}).';
}
