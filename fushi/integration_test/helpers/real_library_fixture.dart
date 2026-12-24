import 'dart:convert' show jsonDecode, jsonEncode;
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
import 'package:fushi/src/storage/app_database_host_context.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/ffmpeg_backend.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sql;

/// UI 性能测试用的真实书库数据集：从本机安装版的库**只读**抽取内容行和封面原图，
/// 存成固定的一份，之后每次测量都灌同一份。
///
/// - 只搬 [_contentTables]：账号、同步、下载、订阅、追踪、扩展、偏好一概不搬，测试 app
///   起来后不会替用户去同步或下载。
/// - 每个本机路径都改写到数据集目录里：图片拷原件，其余（视频、字幕、可执行文件……）
///   是空的占位文件。测试库里没有指向用户真实文件的路径。
/// - 图片的远端地址改指本机的关闭端口：没下载过的图照样走「加载失败」，不真的联网。
///
/// 数据集含用户的书名与学习记录，只存在本机，不入库、不上传。
const List<String> _contentTables = <String>[
  'media_sources',
  'epub_books', 'srt_books', 'reader_positions', 'book_tags', //
  'tag_assignments', 'epub_spread_cache', 'manga_chapter_states',
  'video_books', 'video_progress', 'video_file_specs', //
  'media_collections', 'media_collection_items', 'collection_relations',
  'collection_scrape_meta', 'video_scrape_meta', 'media_images',
  'video_metadata_works', 'video_metadata_seasons', 'video_metadata_episodes',
  'video_metadata_images', 'video_metadata_people', 'video_metadata_credits',
  'video_metadata_characters', 'video_metadata_terms',
  'video_metadata_work_terms', 'video_metadata_extras',
  'video_metadata_provider_identities',
  'music_tracks', 'music_albums', 'music_artists', 'music_track_credits', //
  'music_playlists', 'music_playlist_entries', 'music_play_events',
  'music_lyrics', 'music_scrape_meta',
  'study_segments', 'reading_statistics', 'video_watch_statistics', //
  'mining_statistics', 'media_play_coverage',
  'galgames', 'galgame_sessions',
];

/// 图片列：拷原件。其余路径列只放占位文件。
const Set<String> _imageColumns = <String>{
  'video_books.cover_path',
  'media_collections.cover_path',
  'media_images.path',
  'video_metadata_images.local_path',
  'video_metadata_extras.thumbnail_path',
  'music_albums.cover_path',
  'music_play_events.cover_path',
  'galgames.cover_path',
};

const String _kDatabase = 'library.db';
const String _kDeadHost = 'http://127.0.0.1:9/';

/// 从数据根 [dataRoot]（下有 `support/fushi.db` 与 `documents/`）抽取到 [out]。
/// 返回可读的统计；[_kDatabase] 最后改名落位，存在即完整。
Future<Map<String, int>> extractRealLibrary({
  required String dataRoot,
  required String out,
}) async {
  await Directory(out).create(recursive: true);
  final File partial = File(p.join(out, '$_kDatabase.part'));
  if (partial.existsSync()) await partial.delete();
  final sql.Database db = sql.sqlite3.open(
    Uri.file(partial.path).toString(),
    uri: true,
  );
  final _Extraction work = _Extraction(db, dataRoot, out);
  try {
    final Uri live = Uri.file(p.join(dataRoot, 'support', 'fushi.db'));
    db.execute('ATTACH DATABASE ? AS live', <Object?>['$live?mode=ro']);
    db.execute('BEGIN');
    final Set<String> present = <String>{
      for (final sql.Row r in db.select(
        "SELECT name FROM live.sqlite_master WHERE type = 'table'",
      ))
        r['name'] as String,
    };
    for (final String t in _contentTables.where(present.contains)) {
      db.execute('CREATE TABLE main."$t" AS SELECT * FROM live."$t"');
    }
    db.execute('COMMIT');
    db.execute('DETACH DATABASE live');
    await work.run();
  } finally {
    db.close();
  }
  await partial.rename(p.join(out, _kDatabase));
  return work.counts;
}

class _Extraction {
  _Extraction(this.db, this.dataRoot, this.out);

  final sql.Database db;
  final String dataRoot;
  final String out;
  final Map<String, int> counts = <String, int>{
    'images': 0,
    'missingImages': 0,
    'albumClips': 0,
    'stubs': 0,
  };
  final Map<int, String> _sourceRoots = <int, String>{};
  static final RegExp _drivePath = RegExp(r'^[A-Za-z]:[\\/]');

  Future<void> run() async {
    for (final sql.Row r in db.select(
      'SELECT id, root_path FROM media_sources',
    )) {
      _sourceRoots[r['id'] as int] = r['root_path'] as String;
    }
    // 目录相同的文件仍放在同一目录：按目录归组的界面不变样。
    final String sources = p.join(out, 'sources');
    await Directory(sources).create(recursive: true);

    await _books();
    final Set<String> clips = await _albumClips();
    final List<String> tables = <String>[
      for (final sql.Row r in db.select(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      ))
        r['name'] as String,
    ];
    db.execute('BEGIN');
    for (final String t in tables) {
      if (t == 'media_sources' || t == 'epub_books') continue;
      for (final sql.Row c in db.select('PRAGMA table_info("$t")')) {
        await _rewriteColumn(t, c['name'] as String, clips);
      }
    }
    // 不扫描、不带来源自己的配置（可能有网络盘凭据）。
    db.execute(
      "UPDATE media_sources SET root_path = ? || '/' || id, "
      'auto_scan = 0, config_json = NULL, last_scan_error = NULL',
      <Object?>[sources],
    );
    for (final int id in _sourceRoots.keys) {
      await Directory(p.join(sources, '$id')).create();
    }
    db.execute('COMMIT');
  }

  Future<void> _rewriteColumn(
    String table,
    String column,
    Set<String> clips,
  ) async {
    final bool image = _imageColumns.contains('$table.$column');
    for (final sql.Row r in db.select(
      'SELECT DISTINCT "$column" AS v FROM "$table" '
      "WHERE typeof(\"$column\") = 'text'",
    )) {
      final String value = r['v'] as String;
      final String to = await _localize(value, image: image, clips: clips);
      if (to == value) continue;
      db.execute(
        'UPDATE "$table" SET "$column" = ? WHERE "$column" = ?',
        <Object?>[to, value],
      );
    }
  }

  /// 一个值改写成数据集里的说法；既不是路径也不是网址时原样返回。路径也可能装在 JSON
  /// 列表里（有声书的音频清单）。
  Future<String> _localize(
    String value, {
    required bool image,
    required Set<String> clips,
  }) async {
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return '$_kDeadHost${value.substring(value.indexOf('://') + 3)}';
    }
    if (value.startsWith('["')) {
      final List<Object?> items;
      try {
        items = jsonDecode(value) as List<Object?>;
      } on FormatException {
        return value;
      }
      return jsonEncode(<Object?>[
        for (final Object? item in items)
          item is String
              ? await _localize(item, image: image, clips: clips)
              : item,
      ]);
    }
    final String? from = _absolute(value);
    if (from == null) return value;
    final String target = _target(from);
    if (image) {
      await _copyImage(from, target);
    } else if (!clips.contains(target)) {
      await _stub(target);
    }
    return StoredPath.isFushiForm(value)
        ? StoredPath.external(target).encode()
        : target;
  }

  /// 库里的值指向的本机绝对路径；不是路径返回 null。
  String? _absolute(String value) {
    if (_drivePath.hasMatch(value)) return value;
    if (!StoredPath.isFushiForm(value)) return null;
    return switch (StoredPath.parse(value)) {
      RootedPath(:final StorageRootId root, :final String rel) => p.join(
        dataRoot,
        root == StorageRootId.support ? 'support' : 'documents',
        rel,
      ),
      SourcePath(:final int sourceId, :final String rel) => p.join(
        _sourceRoots[sourceId] ?? dataRoot,
        rel,
      ),
      ExternalPath(:final String absolute) => absolute,
      UriPath() => null,
    };
  }

  /// 数据集里的落点。文件名用散列：不留书名，也不撞 260 字符路径上限。
  String _target(String from) {
    final String norm = p.normalize(from).toLowerCase();
    return p.join(
      out,
      'files',
      _hash(p.dirname(norm)),
      '${_hash(norm)}${p.extension(norm)}',
    );
  }

  Future<void> _copyImage(String from, String to) async {
    if (File(to).existsSync()) return;
    if (!File(from).existsSync()) {
      counts['missingImages'] = counts['missingImages']! + 1;
      return;
    }
    await Directory(p.dirname(to)).create(recursive: true);
    await File(from).copy(to);
    counts['images'] = counts['images']! + 1;
  }

  Future<void> _stub(String to) async {
    if (FileSystemEntity.typeSync(to) != FileSystemEntityType.notFound) return;
    await File(to).create(recursive: true);
    counts['stubs'] = counts['stubs']! + 1;
  }

  /// 书 / 漫画：解包目录里只放封面和判断「内容还在不在」的入口文件（epub 的
  /// `container.xml`、漫画的 `manga.json`；`bookManagedContentIntact`）。原件本来就
  /// 不在的书照样是「不可用」。
  Future<void> _books() async {
    for (final sql.Row r in db.select(
      'SELECT book_key, cover_path, extract_dir, epub_path, format FROM epub_books',
    )) {
      final String from = _absolute(r['extract_dir'] as String)!;
      final String to = p.join(out, 'books', _hash(r['book_key'] as String));
      await Directory(to).create(recursive: true);
      final String? cover = r['cover_path'] as String?;
      if (cover != null && p.isRelative(cover)) {
        await _copyImage(p.join(from, cover), p.join(to, cover));
      }
      // source_metadata 带在线来源信息，留着会触发追更请求。
      db.execute(
        'UPDATE epub_books SET extract_dir = ?, source_metadata = NULL '
        'WHERE book_key = ?',
        <Object?>[StoredPath.external(to).encode(), r['book_key']],
      );
      final String entry = r['format'] == 'epub'
          ? p.join('META-INF', 'container.xml')
          : r['epub_path'] as String;
      final File original = File(p.join(from, entry));
      if (!p.isRelative(entry) || !original.existsSync()) continue;
      final String copy = p.join(to, entry);
      if (p.extension(entry) == '.pdf') {
        await _stub(copy);
      } else {
        await Directory(p.dirname(copy)).create(recursive: true);
        await original.copy(copy);
      }
    }
  }

  /// 没有封面文件的专辑从曲目里取内嵌封面：截开头 1 秒、原样保留封面流。返回已截好的
  /// 落点。
  Future<Set<String>> _albumClips() async {
    final Set<String> done = <String>{};
    for (final sql.Row r in db.select(
      'SELECT DISTINCT t.path AS path FROM music_albums a '
      'JOIN music_tracks t ON t.track_uid = a.cover_track_uid '
      'WHERE a.cover_path IS NULL',
    )) {
      final String? from = _absolute(r['path'] as String);
      if (from == null || !File(from).existsSync()) continue;
      final String to = _target(from);
      if (!File(to).existsSync()) {
        await Directory(p.dirname(to)).create(recursive: true);
        final FfmpegRunResult run = await resolveFfmpegBackend().run(<String>[
          '-y', '-t', '1', '-i', from, '-map', '0', '-c', 'copy', to, //
        ], const Duration(minutes: 1));
        if (!run.isSuccess) {
          if (File(to).existsSync()) await File(to).delete();
          continue;
        }
      }
      done.add(to);
    }
    counts['albumClips'] = done.length;
    return done;
  }
}

/// 稳定的短散列（FNV-1a 64 位）。
String _hash(String s) {
  int h = 0xcbf29ce484222325;
  for (final int unit in s.codeUnits) {
    h = (h ^ unit) * 0x100000001b3;
  }
  return BigInt.from(h).toUnsigned(64).toRadixString(16).padLeft(16, '0');
}

/// 把数据集 [dataset] 灌进当前测试根的库。要在 app 启动之前调用。
Future<void> installRealLibrary(String dataset) async {
  final AppPaths paths = await AppPaths.resolve();
  final FushiDatabase db = FushiDatabase(
    paths.supportRoot.path,
    hostContext: AppDatabaseHostContexts.live,
  );
  try {
    await db.customStatement('PRAGMA foreign_keys = OFF');
    await db.customStatement('ATTACH DATABASE ? AS lib', <Object?>[
      p.join(dataset, _kDatabase),
    ]);
    Future<List<String>> columns(String schema, String table) async => <String>[
      for (final row
          in await db
              .customSelect(
                'SELECT name FROM pragma_table_info(?, ?)',
                variables: <Variable<Object>>[
                  Variable<String>(table),
                  Variable<String>(schema),
                ],
              )
              .get())
        row.read<String>('name'),
    ];
    await db.transaction(() async {
      for (final String t in _contentTables) {
        final Set<String> to = (await columns('main', t)).toSet();
        // 两个版本的表结构可能差几列：只灌两边都有的。
        final String cols = (await columns(
          'lib',
          t,
        )).where(to.contains).map((String c) => '"$c"').join(', ');
        if (cols.isEmpty) continue;
        await db.customStatement(
          'INSERT OR REPLACE INTO main."$t" ($cols) SELECT $cols FROM lib."$t"',
        );
      }
    });
    await db.customStatement('DETACH DATABASE lib');
  } finally {
    await db.close();
  }
}
