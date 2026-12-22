import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:fushi/src/media/online/host/mihon_media_kind.dart';
import 'package:fushi/src/media/video/anime_source_models.dart';

@immutable
class MihonCapabilities {
  const MihonCapabilities({
    required this.bridgeVersion,
    required this.sourceFactory,
    required this.preferenceCallbacks,
    required this.imageProxy,
    required this.sourceUrls,
  });

  factory MihonCapabilities.fromJson(Map<String, Object?> json) =>
      MihonCapabilities(
        bridgeVersion:
            (json['fushiMihonBridge'] ?? json['mangatanMihonBridge'] ?? 0)
                as int,
        sourceFactory: json['sourceFactory'] == true,
        preferenceCallbacks: json['preferenceCallbacks'] == true,
        imageProxy: json['imageProxy'] == true,
        sourceUrls: json['sourceUrls'] == true,
      );

  final int bridgeVersion;
  final bool sourceFactory;
  final bool preferenceCallbacks;
  final bool imageProxy;
  final bool sourceUrls;

  bool get isUsable =>
      bridgeVersion >= 1 &&
      sourceFactory &&
      preferenceCallbacks &&
      imageProxy &&
      sourceUrls;
}

@immutable
class MihonExtensionInspection {
  const MihonExtensionInspection({
    required this.packageName,
    required this.name,
    required this.apkVersionCode,
    required this.versionName,
    required this.libVersion,
    required this.signerSha256,
    required this.sourceClasses,
    this.kind = MihonMediaKind.manga,
  });

  factory MihonExtensionInspection.fromJson(Map<String, Object?> json) =>
      MihonExtensionInspection(
        packageName: json['packageName']! as String,
        name: json['name']! as String,
        apkVersionCode: (json['versionCode']! as num).toInt(),
        versionName: json['versionName']! as String,
        libVersion: json['libVersion']! as String,
        signerSha256: json['signerSha256']! as String,
        sourceClasses:
            (json['sourceClasses'] as List<Object?>? ?? const <Object?>[])
                .cast<String>(),
        // 旧宿主（没有 kind 字段）只认漫画扩展，缺省即漫画。
        kind: MihonMediaKind.fromInspectionJson(json['kind']),
      );

  final String packageName;
  final String name;

  /// APK manifest 的 `android:versionCode`。名字只标**出处**（来自 APK），不标尺度。
  ///
  /// 与仓库索引的 [MihonAvailableExtension.extensionVersionCode] **是同一个量**，
  /// 可直接比较。BUG-1996 一度写成「两侧不同尺度、索引是裸的 69、APK 是 104069」，
  /// 那是错的：keiyoushi 两侧都由 gradle 的同一个 `androidVersionCodeProvider`
  /// 产出（`ExtensionPlugin.kt` 同时喂给 APK output 与索引元数据），实测
  /// `repo/index.pb` 的 field 5 与 APK 的 `android:versionCode` 逐字相同：
  /// SamuraiScan 两侧都是 104069、Manga Mura 两侧都是 104005。
  ///
  /// DB 里 `manga_extensions.versionCode` 存的也是它（列名冻结），所以身份门、
  /// 降级门 `DOWNGRADE_REJECTED`、「有更新」角标三处两侧同量、自洽。
  final int apkVersionCode;
  final String versionName;
  final String libVersion;
  final String signerSha256;
  final List<String> sourceClasses;

  /// 由 APK manifest 的源类元数据判定（`tachiyomi.extension.class` /
  /// `tachiyomi.animeextension.class`），不看包名。
  final MihonMediaKind kind;
}

@immutable
class MihonExtensionRef {
  const MihonExtensionRef({required this.packageName, required this.apkPath});

  final String packageName;
  final String apkPath;
}

@immutable
class MihonSource {
  const MihonSource({
    required this.extensionPackage,
    required this.id,
    required this.name,
    required this.language,
    required this.baseUrl,
  });

  factory MihonSource.fromJson(
    String extensionPackage,
    Map<String, Object?> json,
  ) => MihonSource(
    extensionPackage: extensionPackage,
    id: json['id'].toString(),
    name: json['name']?.toString() ?? '',
    language: (json['lang'] ?? json['language'])?.toString() ?? '',
    baseUrl: (json['baseUrl'] ?? json['homeUrl'])?.toString() ?? '',
  );

  final String extensionPackage;
  final String id;
  final String name;
  final String language;
  final String baseUrl;
}

@immutable
class MihonManga implements MihonCatalogueEntry {
  const MihonManga({
    required this.url,
    required this.title,
    this.coverUrl,
    this.artist,
    this.author,
    this.description,
    this.genre,
    this.status = 0,
    this.initialized = false,
  });

  factory MihonManga.fromJson(Map<String, Object?> json) => MihonManga(
    url: json['url']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    coverUrl: (json['thumbnail_url'] ?? json['coverUrl'])?.toString(),
    artist: json['artist']?.toString(),
    author: json['author']?.toString(),
    description: json['description']?.toString(),
    genre: json['genre']?.toString(),
    status: extensionJsonInt(json['status']) ?? 0,
    initialized: json['initialized'] == true,
  );

  @override
  final String url;
  @override
  final String title;
  @override
  final String? coverUrl;
  final String? artist;
  final String? author;
  final String? description;
  final String? genre;
  final int status;
  final bool initialized;

  /// 把一次详情拉取的结果合回本条目。
  ///
  /// Mihon 的详情解析返回的是**增量**：`url` 是条目身份，扩展从不
  /// 回填，上游官方 app 也从不读它。两个后端各自暴露了这个假设：
  /// Android 原生桥直接读 `lateinit url` 而崩（RUNTIME_FAILURE），桌面
  /// sidecar 则把它静默读成空串，导致接下来拉章节用空 url（BUG-1767）。
  ///
  /// 所以身份统一在这里收敛：新值只能覆盖元数据，覆盖不了 `url`。
  MihonManga mergedWithDetails(MihonManga update) => MihonManga(
    url: url,
    title: update.title.isNotEmpty ? update.title : title,
    coverUrl: update.coverUrl ?? coverUrl,
    artist: update.artist ?? artist,
    author: update.author ?? author,
    description: update.description ?? description,
    genre: update.genre ?? genre,
    status: update.status != 0 ? update.status : status,
    initialized: update.initialized || initialized,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'url': url,
    'title': title,
    'thumbnail_url': coverUrl,
    'artist': artist,
    'author': author,
    'description': description,
    'genre': genre,
    'status': status,
    'initialized': initialized,
  };
}

@immutable
class MihonMangaPage {
  const MihonMangaPage({required this.items, required this.hasNextPage});

  factory MihonMangaPage.fromJson(Map<String, Object?> json) => MihonMangaPage(
    items: (json['mangas'] as List<Object?>? ?? const <Object?>[])
        .cast<Map<Object?, Object?>>()
        .map(
          (Map<Object?, Object?> value) =>
              MihonManga.fromJson(value.cast<String, Object?>()),
        )
        .toList(growable: false),
    hasNextPage: json['hasNextPage'] == true,
  );

  final List<MihonManga> items;
  final bool hasNextPage;
}

@immutable
class MihonChapter {
  const MihonChapter({
    required this.url,
    required this.name,
    required this.uploadedAt,
    required this.number,
    this.scanlator,
  });

  factory MihonChapter.fromJson(Map<String, Object?> json) => MihonChapter(
    url: json['url']?.toString() ?? '',
    name: json['name']?.toString() ?? '',
    uploadedAt: extensionJsonInt(json['date_upload']) ?? 0,
    number: extensionJsonDouble(json['chapter_number']) ?? 0,
    scanlator: json['scanlator']?.toString(),
  );

  final String url;
  final String name;
  final int uploadedAt;
  final double number;
  final String? scanlator;

  Map<String, Object?> toJson() => <String, Object?>{
    'url': url,
    'name': name,
    'date_upload': uploadedAt,
    'chapter_number': number,
    'scanlator': scanlator,
  };
}

@immutable
class MihonPage {
  const MihonPage({
    required this.index,
    required this.url,
    this.imageUrl,
    this.sourceImageUrl,
    this.issuerGeneration,
  });

  factory MihonPage.fromJson(Map<String, Object?> json) => MihonPage(
    index: extensionJsonInt(json['index']) ?? 0,
    url: json['url']?.toString() ?? '',
    imageUrl: json['imageUrl']?.toString(),
    sourceImageUrl: json['sourceImageUrl']?.toString(),
  );

  final int index;
  final String url;

  /// 取图用的地址。桌面 sidecar 上是它本进程的 `http://127.0.0.1:<端口>/image/<令牌>`
  /// 代理地址（每次重启都变），Android 上是扩展原样给的值。
  final String? imageUrl;

  /// 扩展在 `getPageList` 里原样给的图片地址（代理之前）；null = 源按页懒解析
  /// （取图时才经 `getImageUrl` 从 [url] 换出来）。两个宿主都在桥上单独报这一项
  /// （audit-035），不随运行时进程变。
  final String? sourceImageUrl;

  /// 发出这一页的运行时进程代号（桌面 sidecar 的会话代号）。[imageUrl] 只在那个
  /// 进程活着时有效；运行时据此判「旧进程发的页」并报
  /// [kMihonStalePageReferenceCode]。null = 运行时不按进程区分（Android）。
  /// 只在内存里随页引用走，不进 JSON。
  final int? issuerGeneration;

  /// 同一页，标上发出它的进程代号。
  MihonPage issuedBy(int generation) => MihonPage(
    index: index,
    url: url,
    imageUrl: imageUrl,
    sourceImageUrl: sourceImageUrl,
    issuerGeneration: generation,
  );

  String get resolvedUrl => imageUrl?.isNotEmpty == true ? imageUrl! : url;

  /// 源端稳定页身份：扩展原样给的图片地址，懒解析的源退到页地址 [url]。
  ///
  /// 下载续跑按它认「磁盘上这页还是不是源端现在的这一页」（audit-035）。**不**看
  /// [imageUrl]：桌面上那是进程内代理地址，sidecar 一重启就全变。都没有（旧宿主没报
  /// [sourceImageUrl]、源又没给页地址）时为 null = 认不出，续跑不复用这页。
  String? get pageKey {
    final String? image = sourceImageUrl;
    if (image != null && image.isNotEmpty) return image;
    return url.isEmpty ? null : url;
  }
}

enum MihonFilterKind {
  header,
  separator,
  select,
  text,
  checkBox,
  triState,
  group,
  sort,
  unsupported,
}

@immutable
class MihonFilter {
  const MihonFilter({
    required this.name,
    required this.kind,
    this.state,
    this.values = const <String>[],
    this.children = const <MihonFilter>[],
  });

  final String name;
  final MihonFilterKind kind;
  final Object? state;
  final List<String> values;
  final List<MihonFilter> children;

  Map<String, Object?> toBridgeJson() {
    final Map<Object?, Object?>? sortState = state is Map<Object?, Object?>
        ? state as Map<Object?, Object?>
        : null;
    return <String, Object?>{
      'name': name,
      'type': kind.name,
      if (state is String) 'stateString': state,
      if (state is int) 'stateInt': state,
      if (kind == MihonFilterKind.checkBox)
        'stateList': <Map<String, Object?>>[
          <String, Object?>{'name': name, 'stateBoolean': state == true},
        ],
      if (kind == MihonFilterKind.sort)
        'stateSort': <String, Object?>{
          'index': extensionJsonInt(sortState?['index']) ?? 0,
          'ascending': sortState?['ascending'] != false,
        },
      if (children.isNotEmpty)
        'stateList': children
            .map(
              (MihonFilter child) => <String, Object?>{
                'name': child.name,
                'type': child.kind.name,
                if (child.state is bool) 'stateBoolean': child.state,
                if (child.state is int) 'stateInt': child.state,
                if (child.state is String) 'stateString': child.state,
              },
            )
            .toList(growable: false),
    };
  }
}

enum MihonPreferenceKind {
  checkBox,
  switchControl,
  text,
  list,
  multiSelect,
  unsupported,
}

@immutable
class MihonPreference {
  const MihonPreference({
    required this.key,
    required this.kind,
    required this.title,
    required this.value,
    this.summary = '',
    this.entries = const <String>[],
    this.entryValues = const <String>[],
  });

  factory MihonPreference.fromBridgeJson(Map<String, Object?> json) {
    const Map<String, MihonPreferenceKind> kinds =
        <String, MihonPreferenceKind>{
          'checkBoxPreference': MihonPreferenceKind.checkBox,
          'switchPreferenceCompat': MihonPreferenceKind.switchControl,
          'editTextPreference': MihonPreferenceKind.text,
          'listPreference': MihonPreferenceKind.list,
          'multiSelectListPreference': MihonPreferenceKind.multiSelect,
        };
    final String payloadKey = kinds.keys.firstWhere(
      json.containsKey,
      orElse: () => '',
    );
    final Map<String, Object?> props =
        (json[payloadKey] as Map<Object?, Object?>? ??
                const <Object?, Object?>{})
            .cast<String, Object?>();
    final MihonPreferenceKind decodedKind =
        kinds[payloadKey] ?? MihonPreferenceKind.unsupported;
    final List<String> entries =
        (props['entries'] as List<Object?>? ?? const <Object?>[])
            .map((Object? entry) => entry.toString())
            .toList(growable: false);
    final List<String> entryValues =
        (props['entryValues'] as List<Object?>? ?? const <Object?>[])
            .map((Object? entry) => entry.toString())
            .toList(growable: false);
    final MihonPreferenceKind kind =
        (decodedKind == MihonPreferenceKind.list && entries.isEmpty) ||
            (decodedKind == MihonPreferenceKind.multiSelect &&
                (entries.isEmpty || entryValues.length != entries.length))
        ? MihonPreferenceKind.unsupported
        : decodedKind;
    final Object? value = switch (kind) {
      MihonPreferenceKind.checkBox ||
      MihonPreferenceKind.switchControl => props['value'] ?? false,
      MihonPreferenceKind.text => props['value'] ?? '',
      MihonPreferenceKind.list => props['valueIndex'] ?? 0,
      MihonPreferenceKind.multiSelect =>
        (props['values'] as List<Object?>? ?? const <Object?>[])
            .map((Object? value) => value.toString())
            .toList(growable: false),
      MihonPreferenceKind.unsupported => null,
    };
    return MihonPreference(
      key: json['key']?.toString() ?? '',
      kind: kind,
      title: props['title']?.toString() ?? json['key']?.toString() ?? '',
      summary: props['summary']?.toString() ?? '',
      value: value,
      entries: entries,
      entryValues: entryValues,
    );
  }

  final String key;
  final MihonPreferenceKind kind;
  final String title;
  final String summary;
  final Object? value;
  final List<String> entries;
  final List<String> entryValues;

  String encodeValue() => jsonEncode(value);

  Map<String, Object?> toBridgeJson() {
    final String payloadKey = switch (kind) {
      MihonPreferenceKind.checkBox => 'checkBoxPreference',
      MihonPreferenceKind.switchControl => 'switchPreferenceCompat',
      MihonPreferenceKind.text => 'editTextPreference',
      MihonPreferenceKind.list => 'listPreference',
      MihonPreferenceKind.multiSelect => 'multiSelectListPreference',
      MihonPreferenceKind.unsupported => 'unsupportedPreference',
    };
    return <String, Object?>{
      'key': key,
      payloadKey: <String, Object?>{
        'title': title,
        'summary': summary,
        if (kind == MihonPreferenceKind.checkBox ||
            kind == MihonPreferenceKind.switchControl ||
            kind == MihonPreferenceKind.text)
          'value': value,
        if (kind == MihonPreferenceKind.list) 'valueIndex': value,
        if (kind == MihonPreferenceKind.multiSelect) 'values': value,
        if (entries.isNotEmpty) 'entries': entries,
        if (entryValues.isNotEmpty) 'entryValues': entryValues,
      },
    };
  }
}

/// [MihonRuntimeException.code]：页引用是已退出的运行时进程发的，在当前进程上
/// 取不到（桌面 sidecar 重启后，旧页表的图片 URL 指向旧进程的端口与令牌）。
/// 调用方要重新解析页表换引用，再取。
const String kMihonStalePageReferenceCode = 'STALE_PAGE_REFERENCE';

@immutable
class MihonAnimePage {
  const MihonAnimePage({required this.items, required this.hasNextPage});

  factory MihonAnimePage.fromJson(Map<String, Object?> json) => MihonAnimePage(
    items: (json['animes'] as List<Object?>? ?? const <Object?>[])
        .cast<Map<Object?, Object?>>()
        .map(
          (Map<Object?, Object?> value) =>
              MihonAnime.fromJson(value.cast<String, Object?>()),
        )
        .toList(growable: false),
    hasNextPage: json['hasNextPage'] == true,
  );

  final List<MihonAnime> items;
  final bool hasNextPage;
}

/// 一条外挂字幕/音轨（Aniyomi `Track`）。
@immutable
class MihonVideoTrack {
  const MihonVideoTrack({required this.url, required this.lang});

  factory MihonVideoTrack.fromJson(Map<String, Object?> json) =>
      MihonVideoTrack(
        url: json['url']?.toString() ?? '',
        lang: json['lang']?.toString() ?? '',
      );

  final String url;

  /// 扩展给的语言**标签**（如 `日本語` / `English`），不是 BCP-47 码。
  final String lang;
}

/// 一集的一个可播候选（Aniyomi lib 14 `Video`，经 sidecar/Android 投影后的五字段）。
///
/// 一集通常回多条：不同画质、不同 hoster。播放器要的是 [resolvedUrl] + [headers]
/// （站点防盗链几乎都靠 Referer/User-Agent）；[quality] 只是给用户挑的标签。
@immutable
class MihonVideo {
  const MihonVideo({
    required this.url,
    required this.quality,
    this.videoUrl,
    this.resolution,
    this.bitrate,
    this.preferred = false,
    this.headers = const <String, String>{},
    this.subtitleTracks = const <MihonVideoTrack>[],
    this.audioTracks = const <MihonVideoTrack>[],
    this.mpvArgs = const <MapEntry<String, String>>[],
  });

  /// 宿主投影（sidecar `DalvikHandler.Video.toBridgeMap` / Android
  /// `MihonModelBridge.Video.toBridgeMap`）：lib 14 的 `url` / `quality` /
  /// `videoUrl` 与 lib 16 的 `videoTitle` / `resolution` / `bitrate` / `preferred`
  /// 并存；`quality` 缺省时取 `videoTitle`，反之亦然。
  factory MihonVideo.fromJson(Map<String, Object?> json) {
    final String quality = json['quality']?.toString() ?? '';
    final String videoTitle = json['videoTitle']?.toString() ?? '';
    final String? videoUrl = json['videoUrl']?.toString();
    return MihonVideo(
      url: json['url']?.toString() ?? '',
      quality: quality.isNotEmpty ? quality : videoTitle,
      videoUrl: videoUrl == null || videoUrl.isEmpty || videoUrl == 'null'
          ? null
          : videoUrl,
      resolution: extensionJsonInt(json['resolution']),
      bitrate: extensionJsonInt(json['bitrate']),
      preferred: json['preferred'] == true,
      headers: (json['headers'] as Map<Object?, Object?>? ?? const {}).map(
        (Object? key, Object? value) =>
            MapEntry<String, String>(key.toString(), value?.toString() ?? ''),
      ),
      subtitleTracks: _tracks(json['subtitleTracks']),
      audioTracks: _tracks(json['audioTracks']),
      mpvArgs: _mpvArgs(json['mpvArgs']),
    );
  }

  static List<MapEntry<String, String>> _mpvArgs(Object? value) =>
      (value as List<Object?>? ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map(
            (Map<Object?, Object?> item) => MapEntry<String, String>(
              item['key']?.toString() ?? '',
              item['value']?.toString() ?? '',
            ),
          )
          .where((MapEntry<String, String> entry) => entry.key.isNotEmpty)
          .toList(growable: false);

  static List<MihonVideoTrack> _tracks(Object? value) =>
      (value as List<Object?>? ?? const <Object?>[])
          .whereType<Map<Object?, Object?>>()
          .map(
            (Map<Object?, Object?> item) =>
                MihonVideoTrack.fromJson(item.cast<String, Object?>()),
          )
          .where((MihonVideoTrack track) => track.url.isNotEmpty)
          .toList(growable: false);

  /// lib 14 的页面 / embed 地址；宿主已做过 `getVideoUrl` 解析，这里只作展示与回退。
  final String url;

  /// 显示名（lib 14 `quality` / lib 16 `videoTitle`）。
  final String quality;

  /// 可播地址。宿主（`AnimeVideoLoader`）已把 `resolveVideo` / `getVideoUrl` 跑完，
  /// 解析不出的候选不会过桥，所以到这里恒非空；null 只剩测试 fake 会造出来。
  final String? videoUrl;

  /// lib 16 扩展自报的行数（`resolution`）；lib 14 只能从 [quality] 文本猜。
  final int? resolution;
  final int? bitrate;

  /// lib 16：扩展按用户偏好标出的首选候选（可多条为 true），选流时优先于行数。
  final bool preferred;
  final Map<String, String> headers;
  final List<MihonVideoTrack> subtitleTracks;
  final List<MihonVideoTrack> audioTracks;

  /// lib 16：扩展要求附加给 mpv 的选项（`http-header-fields` 之类），本期只透传记录。
  final List<MapEntry<String, String>> mpvArgs;

  /// 直接交给播放器的地址。
  String get resolvedUrl {
    final String? direct = videoUrl;
    return direct != null && direct.isNotEmpty && direct != 'null'
        ? direct
        : url;
  }

  /// 行数：lib 16 自报的 [resolution] 优先，否则从画质标签解（`1080p` → 1080；
  /// `Auto` / hoster 名 → null），供选流排序。
  int? get resolutionHint {
    final int? declared = resolution;
    if (declared != null && declared > 0) return declared;
    final RegExpMatch? match = RegExp(r'(\d{3,4})\s*[pP]').firstMatch(quality);
    return match == null ? null : int.tryParse(match.group(1)!);
  }
}

