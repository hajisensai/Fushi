/// Jellyfin 书籍库的发现源：一个实例 = 一台已登录、有书籍库的 Jellyfin。
///
/// 凭据、线路切换、请求漏斗都是视频 / 音乐那一份（[JellyfinServerConfig]、[JellyfinApi]），
/// 这里只管书籍库怎么列、怎么下。
///
/// 浏览：根（`path == null`）列出书籍库 → 库 / 文件夹（`item:<id>`）列下一层。搜索在每个
/// 书籍库里递归查文件名对应的条目与文件夹。同一种库里混着三个域：`AudioBook` 是有声书，
/// `Book` 按文件格式分——图片包归漫画，其余归书。EPUB / PDF 默认归书，
/// 下载时可选当漫画导入（[discoveryMangaOptionFor]，与 OPDS / AList 同一口径）。
///
/// ## 服务器给得到什么（2026-12 按 Jellyfin 10.8～13.0 源码核过）
///
/// - 原文件：`/Items/{id}/Download`，账号要有下载权限；`/Items/{id}/File` 不查那个权限，
///   但绕开它等于替管理员做主，不用。
/// - 有声书字幕：扫描器对音频只认 `.lrc` / `.elrc` / `.txt`，经 `/Audio/{id}/Lyrics`
///   给出（10.9 起）。旁边的 `.srt` 它不登记，也没有接口能取——界面写明，不假装支持。
/// - 分成多个文件的有声书：每个文件各是一个 `AudioBook`，只有文件夹知道它们是一本。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha1;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/discovery/media_discovery_source.dart';
import 'package:fushi/src/media/discovery/user_servers/audiobookshelf_discovery_source.dart'
    show formatAudiobookshelfDuration;
import 'package:fushi/src/sync/jellyfin_video_client.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart'
    show kLearningLanguageCode;
import 'package:fushi_engine/media/discovery/discovery_models.dart';
import 'package:fushi_engine/media/discovery/import/discovery_import_plan.dart';
import 'package:fushi_engine/media/external_provider.dart';
import 'package:fushi_engine/media/music/server/jellyfin_music_parse.dart'
    show jellyfinItemsOf, jellyfinTicksToMs, parseJellyfinLyrics;
import 'package:fushi_engine/media/music/server/music_server.dart'
    show MusicServerLyrics;

/// 源 id 前缀。`JellyfinServerConfig.sourceId` 带地址与用户 id，只取它的摘要：源 id 会
/// 出现在命令行输出与控件 key 里。
const String kJellyfinBookSourceIdPrefix = 'jellyfin-';

String jellyfinBookSourceIdFor(JellyfinServerConfig config) =>
    kJellyfinBookSourceIdPrefix +
    '${sha1.convert(utf8.encode(config.sourceId))}'.substring(0, 12);

/// browse 路径前缀：媒体库根 / 库里的文件夹。
const String _kLibraryPath = 'library:';
const String _kFolderPath = 'item:';

/// 「把这个文件夹当一本有声书」的资源 id 前缀；其余资源 id 就是服务器条目 id。
const String _kFolderBookId = 'folder:';

/// 图片包格式：归漫画。`.cbt` 目前导不进来，照列但不给下载。
const Set<String> _kComicExtensions = <String>{'.cbz', '.cbr', '.cb7', '.cbt'};

/// 用户自己能照着改的失败：下载队列把 [toString] 原样写在任务行上。
class JellyfinBookActionRequired implements Exception {
  const JellyfinBookActionRequired(this.message);

  final String message;

  @override
  String toString() => message;
}

class JellyfinBookDiscoverySource extends MediaDiscoverySource {
  JellyfinBookDiscoverySource({
    required this.config,
    this.priority = 30,
    http.Client? client,
  }) : id = jellyfinBookSourceIdFor(config),
       _api = config.buildClient(httpClient: client).api;

  final JellyfinServerConfig config;
  final JellyfinApi _api;

  @override
  final String id;

  @override
  String get displayName => config.serverName ?? config.serverUrl;

  @override
  final int priority;

  @override
  bool get isUserConfigured => true;

  @override
  DiscoveryCapabilities get capabilities => DiscoveryCapabilities(
    kinds: const <DiscoveryMediaKind>{
      DiscoveryMediaKind.novel,
      DiscoveryMediaKind.manga,
      DiscoveryMediaKind.audiobook,
    },
    supportsSearch: true,
    supportsBrowse: true,
    supportsPaging: true,
  );

  @override
  String? hintFor(Iterable<DiscoveryMediaKind> kinds) =>
      kinds.contains(DiscoveryMediaKind.audiobook)
      ? t.discovery_jellyfin_audiobook_hint
      : kinds.contains(DiscoveryMediaKind.manga)
      ? t.discovery_jellyfin_manga_hint
      : null;

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> browse(
    DiscoveryRequest request,
  ) => _guard('browse', () async {
    final String? path = request.path;
    if (path == null) {
      return DiscoveryResultPage(
        entries: <DiscoveryEntry>[
          if (request.page <= 1)
            for (final JellyfinLibraryView library in await _libraries())
              DiscoveryFolder(
                sourceId: id,
                title: library.name,
                path: '$_kLibraryPath${library.id}',
              ),
        ],
        page: request.page,
        hasMore: false,
      );
    }
    final bool atLibraryRoot = path.startsWith(_kLibraryPath);
    final String parentId = path.substring(
      atLibraryRoot ? _kLibraryPath.length : _kFolderPath.length,
    );
    final _ItemsPage page = await _items(
      parentId: parentId,
      startIndex: (request.page - 1) * request.pageSize,
      limit: request.pageSize,
    );
    final List<DiscoveryEntry> entries = _entriesOf(page.items, request.kind);
    final List<Map<String, Object?>> tracks = <Map<String, Object?>>[
      for (final Map<String, Object?> item in page.items)
        if (item['Type'] == 'AudioBook') item,
    ];
    // 一个文件夹里有几个音频：多半是一本书的各章。服务器不说它们是一本，所以给出
    // 「整个文件夹当一本」的选择，单个文件仍各自可下（一个文件夹里也可能是几本书）。
    if (request.kind == DiscoveryMediaKind.audiobook &&
        !atLibraryRoot &&
        request.page <= 1 &&
        tracks.length > 1) {
      final String? file = _str(tracks.first['Path']);
      entries.insert(
        0,
        DiscoveryResourceItem(
          sourceId: id,
          id: '$_kFolderBookId$parentId',
          title: file == null
              ? _str(tracks.first['Album']) ?? displayName
              : _segments(file).reversed.elementAtOrNull(1) ?? displayName,
          kind: DiscoveryMediaKind.audiobook,
          payloadKind: DiscoveryPayloadKind.httpFile,
          note: t.discovery_jellyfin_folder_as_book,
        ),
      );
    }
    return DiscoveryResultPage(
      entries: entries,
      page: request.page,
      hasMore: page.hasMore,
    );
  });

  @override
  Future<ProviderBatchResult<DiscoveryResultPage>> search(
    DiscoveryRequest request,
  ) => _guard('search', () async {
    final List<Map<String, Object?>> hits = <Map<String, Object?>>[];
    bool hasMore = false;
    for (final JellyfinLibraryView library in await _libraries()) {
      // `IncludeItemTypes` 一次只传一个值：部分兼容层对逗号多值静默回空（BUG-2254）。
      for (final String type in <String>[
        'Folder',
        if (request.kind == DiscoveryMediaKind.audiobook)
          'AudioBook'
        else
          'Book',
      ]) {
        final _ItemsPage page = await _items(
          parentId: library.id,
          includeItemType: type,
          searchTerm: request.query!.trim(),
          startIndex: (request.page - 1) * request.pageSize,
          limit: request.pageSize,
        );
        hits.addAll(page.items);
        hasMore = hasMore || page.hasMore;
      }
    }
    return DiscoveryResultPage(
      entries: _entriesOf(hits, request.kind),
      page: request.page,
      hasMore: hasMore,
    );
  });

  @override
  Future<DiscoveryPayload> resolvePayload(DiscoveryResourceItem item) async {
    try {
      return item.id.startsWith(_kFolderBookId)
          ? await _folderBookPayload(item.id.substring(_kFolderBookId.length))
          : await _filePayload(item);
    } on JellyfinApiException catch (e) {
      throw switch (e.statusCode) {
        401 => JellyfinBookActionRequired(t.discovery_jellyfin_session_expired),
        403 => JellyfinBookActionRequired(
          t.discovery_jellyfin_download_forbidden,
        ),
        _ => _failureOf('download', e),
      };
    }
  }

  Future<DiscoveryPayload> _filePayload(DiscoveryResourceItem item) async {
    final Map<String, Object?> detail = await _item(item.id);
    _requireDownloadable(detail);
    final List<String> folders = await _foldersAbove(item.id);
    final String fileName = _qualified(_fileNameOf(detail), folders);
    final MusicServerLyrics? lyrics = detail['HasLyrics'] == true
        ? parseJellyfinLyrics(
            await _api.getDecodedJson(
              '/Audio/${Uri.encodeComponent(item.id)}/Lyrics',
            ),
          )
        : null;
    return DiscoveryHttpPayload(
      url: _downloadUrl(item.id),
      headers: _api.downloadHeaders,
      fileName: fileName,
      sizeBytes: _sizeOf(detail),
      subdirectory: folders.isEmpty ? null : folders.reversed.join(' - '),
      companions: <DiscoveryCompanionFile>[
        // 没有时间的歌词（`.txt`）当不了字幕：不附，照旧去转录。
        if (lyrics != null && lyrics.synced)
          DiscoveryCompanionFile.text(
            text: lyrics.toRaw().text,
            fileName: '${p.withoutExtension(fileName)}.lrc',
          ),
      ],
    );
  }

  /// 整个文件夹当一本：直属的全部音频，缺一个都不入库。各文件的歌词不附——分轨字幕
  /// 没法当整本书的一条时间轴（导入规则同样不收）。
  Future<DiscoveryPayload> _folderBookPayload(String folderId) async {
    final List<Map<String, Object?>> tracks = <Map<String, Object?>>[];
    bool hasMore = true;
    while (hasMore) {
      final _ItemsPage page = await _items(
        parentId: folderId,
        includeItemType: 'AudioBook',
        recursive: false,
        startIndex: tracks.length,
        limit: 200,
      );
      tracks.addAll(page.items);
      hasMore = page.hasMore && page.items.isNotEmpty;
    }
    if (tracks.isEmpty) {
      throw _failureOf('download', const JellyfinApiException(404, '/Items'));
    }
    tracks.forEach(_requireDownloadable);
    final List<String> folders = <String>[
      ?_str((await _item(folderId))['Name']),
      ...await _foldersAbove(folderId),
    ];
    final Map<String, String> headers = _api.downloadHeaders;
    return DiscoveryHttpPayload(
      url: _downloadUrl(_str(tracks.first['Id'])!),
      headers: headers,
      fileName: _fileNameOf(tracks.first),
      subdirectory: folders.reversed.join(' - '),
      companions: <DiscoveryCompanionFile>[
        for (final Map<String, Object?> track in tracks.skip(1))
          DiscoveryCompanionFile(
            url: _downloadUrl(_str(track['Id'])!),
            headers: headers,
            fileName: _fileNameOf(track),
            required: true,
          ),
      ],
    );
  }

  /// 没有下载权限时服务器只回一个 403；先问清楚，才说得出该找谁。没报这个字段的兼容层放行。
  static void _requireDownloadable(Map<String, Object?> item) {
    if (item['CanDownload'] == false) {
      throw JellyfinBookActionRequired(t.discovery_jellyfin_download_forbidden);
    }
  }

  String _downloadUrl(String itemId) =>
      '${_api.serverUrl}/Items/${Uri.encodeComponent(itemId)}/Download';

  /// 条目上方、媒体库以下的文件夹名，由近到远。
  ///
  /// `/Items/{id}/Ancestors` 由近到远回父级，媒体库自己是 `CollectionFolder`。
  Future<List<String>> _foldersAbove(String itemId) async {
    final Object? json = await _api.getDecodedJson(
      '/Items/${Uri.encodeComponent(itemId)}/Ancestors',
      <String, String>{'userId': config.userId},
    );
    final List<String> folders = <String>[];
    if (json is! List<Object?>) return folders;
    for (final Object? ancestor in json) {
      if (ancestor is! Map<String, Object?> ||
          ancestor['Type'] == 'CollectionFolder' ||
          ancestor['Type'] == 'UserRootFolder' ||
          ancestor['Type'] == 'AggregateFolder') {
        break;
      }
      if (_str(ancestor['Name']) case final String name) folders.add(name);
    }
    return folders;
  }

  /// 图片包与单文件有声书的书名取自文件名，而 `Vol 01.cbz` 离开文件夹就认不出是谁：
  /// 文件名里没有上一级文件夹名时补在前面。
  static String _qualified(String fileName, List<String> folders) =>
      folders.isEmpty ||
          fileName.toLowerCase().contains(folders.first.toLowerCase())
      ? fileName
      : '${folders.first} - $fileName';

  static String _fileNameOf(Map<String, Object?> item) {
    if (_str(item['Path']) case final String path) return _segments(path).last;
    // 兼容层不给路径时：有声书还有容器格式可用。
    final String title = _str(item['Name']) ?? _str(item['Id']) ?? '';
    final String? container = _str(item['Container'])?.split(',').first;
    return container == null ? title : '$title.$container';
  }

  static int? _sizeOf(Map<String, Object?> item) {
    if (item['MediaSources'] case <Object?>[
      final Map<String, Object?> source,
      ...,
    ]) {
      final Object? size = source['Size'];
      if (size is int && size > 0) return size;
    }
    return null;
  }

  /// 服务器可能是 Windows：路径两种分隔符都要认。
  static List<String> _segments(String path) =>
      path.split(RegExp(r'[\\/]')).where((String s) => s.isNotEmpty).toList();

  static String? _str(Object? value) =>
      value is String && value.trim().isNotEmpty ? value.trim() : null;

  List<DiscoveryEntry> _entriesOf(
    List<Map<String, Object?>> items,
    DiscoveryMediaKind wanted,
  ) => <DiscoveryEntry>[
    for (final Map<String, Object?> item in items)
      if (item['IsFolder'] == true)
        if (_str(item['Id']) case final String folderId)
          DiscoveryFolder(
            sourceId: id,
            title: _str(item['Name']) ?? folderId,
            path: '$_kFolderPath$folderId',
          )
        else
          ...const <DiscoveryEntry>[]
      else if (_resourceOf(item) case final DiscoveryResourceItem resource
          when resource.kind == wanted)
        resource,
  ];

  /// 一个文件条目 → 资源；不是书 / 有声书（库里混进的图片等）时为 null。
  DiscoveryResourceItem? _resourceOf(Map<String, Object?> item) {
    final String? itemId = _str(item['Id']);
    final String? type = _str(item['Type']);
    if (itemId == null || (type != 'Book' && type != 'AudioBook')) return null;
    final String fileName = _fileNameOf(item);
    final String extension = p.extension(fileName).toLowerCase();
    final DiscoveryMediaKind kind = type == 'AudioBook'
        ? DiscoveryMediaKind.audiobook
        : _kComicExtensions.contains(extension)
        ? DiscoveryMediaKind.manga
        : DiscoveryMediaKind.novel;
    final int? durationMs = jellyfinTicksToMs(item['RunTimeTicks']);
    final List<String> notes = <String>[
      ?_str(item['AlbumArtist']) ?? _str(item['SeriesName']),
      if (durationMs != null && durationMs > 0)
        formatAudiobookshelfDuration(durationMs / 1000),
      if (kind != DiscoveryMediaKind.audiobook && extension.length > 1)
        extension.substring(1).toUpperCase(),
      if (item['HasLyrics'] == true) t.discovery_jellyfin_has_lyrics,
    ];
    return DiscoveryResourceItem(
      sourceId: id,
      id: itemId,
      title: _str(item['Name']) ?? fileName,
      kind: kind,
      payloadKind: DiscoveryPayloadKind.httpFile,
      // payload 留空：下载前现问权限、现取当前线路的地址（[resolvePayload]）。
      dateText: switch (item['ProductionYear']) {
        final int year => '$year',
        _ => null,
      },
      coverUrl: switch (item['ImageTags']) {
        {'Primary': final String tag} =>
          '${_api.serverUrl}/Items/${Uri.encodeComponent(itemId)}/Images/Primary'
              '?maxWidth=240&quality=90&tag=${Uri.encodeQueryComponent(tag)}',
        _ => null,
      },
      coverHeaders: _api.downloadHeaders,
      note: notes.isEmpty ? null : notes.join(' · '),
      // 下得到但导不进来的格式不给下载；能导什么只由导入分类器说了算。
      isDownloadable:
          classifyDiscoveryFile(
                kind,
                fileName,
                subtitleLangCode: kLearningLanguageCode,
              )
              is! UnsupportedPlan,
      mangaOption: discoveryMangaOptionFor(fileName),
    );
  }

  Future<List<JellyfinLibraryView>> _libraries() async => <JellyfinLibraryView>[
    for (final JellyfinLibraryView view in await _api.views(config.userId))
      if (view.isBooks) view,
  ];

  Future<Map<String, Object?>> _item(String itemId) async {
    final Object? json = await _api.getDecodedJson(
      '/Users/${config.userId}/Items/${Uri.encodeComponent(itemId)}',
      const <String, String>{'Fields': 'Path,CanDownload,MediaSources'},
    );
    return json is Map<String, Object?>
        ? json
        : throw const FormatException('not a Jellyfin item');
  }

  Future<_ItemsPage> _items({
    required String parentId,
    required int startIndex,
    required int limit,
    String? includeItemType,
    String? searchTerm,
    bool? recursive,
  }) async {
    final Object? json = await _api
        .getDecodedJson('/Users/${config.userId}/Items', <String, String>{
          'ParentId': parentId,
          if (recursive ?? searchTerm != null) 'Recursive': 'true',
          if (includeItemType != null) 'IncludeItemTypes': includeItemType,
          if (searchTerm != null) 'SearchTerm': searchTerm,
          'StartIndex': '$startIndex',
          'Limit': '$limit',
          'Fields': 'Path,CanDownload,ProductionYear',
          'SortBy': 'SortName',
          'SortOrder': 'Ascending',
        });
    final List<Map<String, Object?>> items = jellyfinItemsOf(json);
    final Object? total = json is Map<String, Object?>
        ? json['TotalRecordCount']
        : null;
    return _ItemsPage(
      items,
      hasMore: total is int && total > startIndex + items.length,
    );
  }

  Future<ProviderBatchResult<DiscoveryResultPage>> _guard(
    String operation,
    Future<DiscoveryResultPage> Function() load,
  ) async {
    try {
      return ProviderBatchResult<DiscoveryResultPage>.success(
        <DiscoveryResultPage>[await load()],
      );
    } on JellyfinApiException catch (e) {
      return ProviderBatchResult<DiscoveryResultPage>.failure(
        _failureOf(operation, e),
      );
    }
  }

  ExternalProviderFailure _failureOf(
    String operation,
    JellyfinApiException error,
  ) => ExternalProviderFailure(
    providerId: id,
    operation: operation,
    kind: switch (error.statusCode) {
      401 => ExternalProviderFailureKind.unauthorized,
      403 => ExternalProviderFailureKind.forbidden,
      404 => ExternalProviderFailureKind.notFound,
      429 => ExternalProviderFailureKind.rateLimited,
      _ => ExternalProviderFailureKind.unavailable,
    },
    message: 'Jellyfin request failed',
    statusCode: error.statusCode,
    retryable: error.statusCode >= 500,
  );

  @override
  void close() => _api.close();
}

/// 一页条目的原始 JSON。
class _ItemsPage {
  const _ItemsPage(this.items, {required this.hasMore});

  final List<Map<String, Object?>> items;
  final bool hasMore;
}
