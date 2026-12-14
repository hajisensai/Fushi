import 'package:flutter/foundation.dart';

/// LNReader 插件仓库索引里的一条（`plugins.min.json` 顶层数组的元素）。
///
/// 字段与上游 `PluginItem` 一一对应；`storeUrl` 是本地补的来源仓库地址。
@immutable
class LnReaderRepoPlugin {
  const LnReaderRepoPlugin({
    required this.id,
    required this.name,
    required this.site,
    required this.lang,
    required this.version,
    required this.url,
    required this.iconUrl,
    required this.storeUrl,
    this.downloadCount,
  });

  /// 解析一条索引项；缺关键字段（id / name / url / version）返回 null——仓库
  /// 里混进的坏条目不该拖垮整份目录。
  static LnReaderRepoPlugin? tryParse(Object? raw, {required String storeUrl}) {
    if (raw is! Map) return null;
    String field(String key) => (raw[key] ?? '').toString().trim();
    final String id = field('id');
    final String name = field('name');
    final String url = field('url');
    final String version = field('version');
    if (id.isEmpty || name.isEmpty || url.isEmpty || version.isEmpty) {
      return null;
    }
    return LnReaderRepoPlugin(
      id: id,
      name: name,
      site: field('site'),
      lang: field('lang'),
      version: version,
      url: url,
      iconUrl: _resolveAgainstStore(field('iconUrl'), storeUrl),
      storeUrl: storeUrl,
    );
  }

  /// 自建仓库的索引常写相对图标路径（相对索引文件）；原样交给图片组件只会是
  /// 一个解析不了的地址，扩展列表整列占位图标。与 Mihon 仓库索引同口径。
  static String _resolveAgainstStore(String value, String storeUrl) {
    if (value.isEmpty) return value;
    final Uri? parsed = Uri.tryParse(value);
    if (parsed == null || parsed.hasScheme) return value;
    final Uri? base = Uri.tryParse(storeUrl);
    if (base == null || !base.hasScheme) return value;
    return base.resolveUri(parsed).toString();
  }

  final String id;
  final String name;
  final String site;

  /// 语言的本地名（`日本語` / `English` / `中文, 汉语, 漢語`），不是语言码。
  final String lang;
  final String version;

  /// 插件 JS 的下载地址。
  final String url;
  final String iconUrl;
  final String storeUrl;

  /// 公开下载量（见 `lnreader_download_counts.dart`）；拿不到就是 null（非
  /// GitHub 托管的仓库、统计接口不可达）。仓库索引本身没有这个字段。
  final int? downloadCount;

  LnReaderRepoPlugin withDownloadCount(int? count) => LnReaderRepoPlugin(
    id: id,
    name: name,
    site: site,
    lang: lang,
    version: version,
    url: url,
    iconUrl: iconUrl,
    storeUrl: storeUrl,
    downloadCount: count,
  );
}

/// 已安装的插件：索引元数据 + 本地启停 / 排序 / 置顶状态。JS 源码在磁盘另存。
@immutable
class LnReaderInstalledPlugin {
  const LnReaderInstalledPlugin({
    required this.id,
    required this.name,
    required this.site,
    required this.lang,
    required this.version,
    required this.url,
    required this.iconUrl,
    required this.storeUrl,
    required this.enabled,
    required this.pinned,
    required this.sortOrder,
    required this.installedAt,
    this.mergeLineBreaks = false,
  });

  factory LnReaderInstalledPlugin.fromRepo(
    LnReaderRepoPlugin plugin, {
    required int sortOrder,
    required int installedAt,
  }) => LnReaderInstalledPlugin(
    id: plugin.id,
    name: plugin.name,
    site: plugin.site,
    lang: plugin.lang,
    version: plugin.version,
    url: plugin.url,
    iconUrl: plugin.iconUrl,
    storeUrl: plugin.storeUrl,
    enabled: true,
    pinned: false,
    sortOrder: sortOrder,
    installedAt: installedAt,
  );

  /// 读 v182 `state.json` 的 `installed` 项，只给旧状态导入
  /// （`lnreader_legacy_state.dart`）用；下一个正式版随导入一起删除。
  ///
  /// 旧文件是不可信输入，**全程不抛**：不是对象或没有字符串 `id` 返回 null；
  /// 某个字段在但类型不对就按缺省值读，并把字段名报给 [malformed]（导入记进
  /// 快照的 `unreadable`）。缺字段不算坏（老版本没有 `mergeLineBreaks`）。
  static LnReaderInstalledPlugin? tryFromJson(
    Object? raw, {
    void Function(String field)? malformed,
  }) {
    if (raw is! Map) return null;
    final Object? id = raw['id'];
    if (id is! String || id.isEmpty) return null;
    T read<T extends Object>(String key, T fallback) {
      final Object? value = raw[key];
      if (value is T) return value;
      if (value != null) malformed?.call(key);
      return fallback;
    }

    String field(String key) => read<String>(key, '');
    // 只收有限数：`jsonDecode` 把溢出的字面量（`1e400`）解成无穷大，
    // 照 `read<num>` 收下再 `toInt()` 会抛 [UnsupportedError]。
    int number(String key) {
      final Object? value = raw[key];
      final int? parsed = lnReaderJsonInt(value);
      if (parsed != null) return parsed;
      if (value != null) malformed?.call(key);
      return 0;
    }

    return LnReaderInstalledPlugin(
      id: id,
      name: field('name'),
      site: field('site'),
      lang: field('lang'),
      version: field('version'),
      url: field('url'),
      iconUrl: field('iconUrl'),
      storeUrl: field('storeUrl'),
      enabled: read<bool>('enabled', true),
      pinned: read<bool>('pinned', false),
      sortOrder: number('sortOrder'),
      installedAt: number('installedAt'),
      mergeLineBreaks: read<bool>('mergeLineBreaks', false),
    );
  }

  final String id;
  final String name;
  final String site;
  final String lang;
  final String version;
  final String url;
  final String iconUrl;
  final String storeUrl;
  final bool enabled;
  final bool pinned;
  final int sortOrder;
  final int installedAt;

  /// 源级开关「合并段内换行」（拍板台 zCkIxtnwcV，默认关）：取章节正文时把
  /// 句中折行接回去，见 `mergeLnReaderSoftLineBreaks`。只影响开启后取的章节。
  final bool mergeLineBreaks;
}

/// 一个插件仓库（索引地址）。
@immutable
class LnReaderStore {
  const LnReaderStore({
    required this.indexUrl,
    required this.name,
    this.lastError,
  });

  /// 读 v182 `state.json` 的 `stores` 项，只给旧状态导入
  /// （`lnreader_legacy_state.dart`）用；下一个正式版随导入一起删除。
  ///
  /// 与 [LnReaderInstalledPlugin.tryFromJson] 同一口径：全程不抛，不是对象或
  /// 没有字符串 `indexUrl` 返回 null，`name` 在但不是字符串就按空串读并报给
  /// [malformed]。
  static LnReaderStore? tryFromJson(
    Object? raw, {
    void Function(String field)? malformed,
  }) {
    if (raw is! Map) return null;
    final Object? url = raw['indexUrl'];
    if (url is! String || url.isEmpty) return null;
    final Object? name = raw['name'];
    if (name != null && name is! String) malformed?.call('name');
    return LnReaderStore(indexUrl: url, name: name is String ? name : '');
  }

  final String indexUrl;
  final String name;

  /// 最近一次刷新的错误；只在内存里，不落盘。
  final String? lastError;

  LnReaderStore withError(String? error) =>
      LnReaderStore(indexUrl: indexUrl, name: name, lastError: error);
}

/// 仓库地址的可读名：`raw.githubusercontent.com/<user>/<repo>/…` 取 `user/repo`，
/// 其它取主机名。
String lnReaderStoreDisplayName(String indexUrl) {
  final Uri? uri = Uri.tryParse(indexUrl);
  if (uri == null || uri.host.isEmpty) return indexUrl;
  final List<String> segments = uri.pathSegments
      .where((String segment) => segment.isNotEmpty)
      .toList(growable: false);
  if (uri.host == 'raw.githubusercontent.com' && segments.length >= 2) {
    return '${segments[0]}/${segments[1]}';
  }
  return uri.host;
}

/// 浏览网格里的一条作品。
@immutable
class LnReaderNovelItem {
  const LnReaderNovelItem({required this.name, required this.path, this.cover});

  factory LnReaderNovelItem.fromJson(Map<Object?, Object?> json) =>
      LnReaderNovelItem(
        name: (json['name'] ?? '').toString(),
        path: (json['path'] ?? '').toString(),
        cover: _optionalString(json['cover']),
      );

  final String name;

  /// 插件内的相对路径（身份键）；网页地址要经插件 `resolveUrl`。
  final String path;
  final String? cover;
}

/// 章节条目。
@immutable
class LnReaderChapter {
  const LnReaderChapter({
    required this.name,
    required this.path,
    this.chapterNumber,
    this.releaseTime,
    this.page,
  });

  factory LnReaderChapter.fromJson(Map<Object?, Object?> json) =>
      LnReaderChapter(
        name: (json['name'] ?? '').toString(),
        path: (json['path'] ?? '').toString(),
        chapterNumber: (json['chapterNumber'] as num?)?.toDouble(),
        releaseTime: _optionalString(json['releaseTime']),
        page: _optionalString(json['page']),
      );

  final String name;
  final String path;
  final double? chapterNumber;
  final String? releaseTime;
  final String? page;
}

/// 作品详情（`parseNovel` 的结果，章节已按分页补齐）。
@immutable
class LnReaderNovel {
  const LnReaderNovel({
    required this.name,
    required this.path,
    required this.chapters,
    required this.totalPages,
    this.cover,
    this.genres,
    this.summary,
    this.author,
    this.artist,
    this.status,
  });

  factory LnReaderNovel.fromJson(Map<Object?, Object?> json) => LnReaderNovel(
    name: (json['name'] ?? '').toString(),
    path: (json['path'] ?? '').toString(),
    cover: _optionalString(json['cover']),
    genres: _optionalString(json['genres']),
    summary: _optionalString(json['summary']),
    author: _optionalString(json['author']),
    artist: _optionalString(json['artist']),
    status: _optionalString(json['status']),
    chapters: _chapterList(json['chapters']),
    totalPages: lnReaderJsonInt(json['totalPages']) ?? 1,
  );

  final String name;
  final String path;
  final String? cover;

  /// 逗号分隔的类型标签。
  final String? genres;

  /// 简介；部分插件给的是 HTML 片段。
  final String? summary;
  final String? author;
  final String? artist;
  final String? status;
  final List<LnReaderChapter> chapters;
  final int totalPages;

  LnReaderNovel withChapters(List<LnReaderChapter> chapters) => LnReaderNovel(
    name: name,
    path: path,
    cover: cover,
    genres: genres,
    summary: summary,
    author: author,
    artist: artist,
    status: status,
    chapters: chapters,
    totalPages: totalPages,
  );
}

List<LnReaderChapter> _chapterList(Object? raw) => raw is List
    ? <LnReaderChapter>[
        for (final Object? entry in raw)
          if (entry is Map) LnReaderChapter.fromJson(entry),
      ]
    : const <LnReaderChapter>[];

/// 分页目录合并：保序、按 path 去重（parseNovel 的首页与 parsePage(1) 常重叠）。
List<LnReaderChapter> mergeLnReaderChapterPages(
  Iterable<List<LnReaderChapter>> pages,
) {
  final Set<String> seen = <String>{};
  return <LnReaderChapter>[
    for (final List<LnReaderChapter> page in pages)
      for (final LnReaderChapter chapter in page)
        if (seen.add(chapter.path)) chapter,
  ];
}

/// 插件筛选器的种类（`@libs/filterInputs` 的 `FilterTypes` 取值）。
enum LnReaderFilterType {
  text('Text'),
  picker('Picker'),
  checkbox('Checkbox'),
  toggle('Switch'),
  excludableCheckbox('XCheckbox');

  const LnReaderFilterType(this.wireValue);

  final String wireValue;

  static LnReaderFilterType? fromWire(Object? value) {
    for (final LnReaderFilterType type in values) {
      if (type.wireValue == value) return type;
    }
    return null;
  }
}

@immutable
class LnReaderFilterOption {
  const LnReaderFilterOption({required this.label, required this.value});

  final String label;
  final String value;
}

/// 一个筛选器的定义 + 当前值。
///
/// 当前值的形状随种类：text / picker → `String`，toggle → `bool`，checkbox →
/// `List<String>`，excludableCheckbox → `{include: [...], exclude: [...]}`。
@immutable
class LnReaderFilter {
  const LnReaderFilter({
    required this.key,
    required this.label,
    required this.type,
    required this.value,
    this.options = const <LnReaderFilterOption>[],
  });

  /// 解析插件的 `filters` 对象；认不出的种类整条跳过（传给插件时它会用自己的
  /// 默认值，宿主侧 `popular` 已补齐）。
  static List<LnReaderFilter> parseAll(Object? raw) {
    if (raw is! Map) return const <LnReaderFilter>[];
    final List<LnReaderFilter> out = <LnReaderFilter>[];
    for (final MapEntry<Object?, Object?> entry in raw.entries) {
      final Object? definition = entry.value;
      if (definition is! Map) continue;
      final LnReaderFilterType? type = LnReaderFilterType.fromWire(
        definition['type'],
      );
      if (type == null) continue;
      final List<LnReaderFilterOption> options = <LnReaderFilterOption>[
        if (definition['options'] is List)
          for (final Object? option in definition['options'] as List)
            if (option is Map)
              LnReaderFilterOption(
                label: (option['label'] ?? '').toString(),
                value: (option['value'] ?? '').toString(),
              ),
      ];
      out.add(
        LnReaderFilter(
          key: entry.key.toString(),
          label: (definition['label'] ?? entry.key).toString(),
          type: type,
          value: _normaliseFilterValue(type, definition['value']),
          options: options,
        ),
      );
    }
    return out;
  }

  final String key;
  final String label;
  final LnReaderFilterType type;
  final Object value;
  final List<LnReaderFilterOption> options;

  LnReaderFilter withValue(Object value) => LnReaderFilter(
    key: key,
    label: label,
    type: type,
    value: _normaliseFilterValue(type, value),
    options: options,
  );
}

Object _normaliseFilterValue(LnReaderFilterType type, Object? value) {
  List<String> strings(Object? raw) => raw is List
      ? <String>[for (final Object? item in raw) item.toString()]
      : const <String>[];
  return switch (type) {
    LnReaderFilterType.text ||
    LnReaderFilterType.picker => (value ?? '').toString(),
    LnReaderFilterType.toggle => value == true,
    LnReaderFilterType.checkbox => strings(value),
    LnReaderFilterType.excludableCheckbox => <String, List<String>>{
      'include': strings(value is Map ? value['include'] : null),
      'exclude': strings(value is Map ? value['exclude'] : null),
    },
  };
}

/// 传给插件 `popularNovels` 的形态：`{key: {type, value}}`，不带 label / options。
Map<String, Object?> lnReaderFilterValues(List<LnReaderFilter> filters) =>
    <String, Object?>{
      for (final LnReaderFilter filter in filters)
        filter.key: <String, Object?>{
          'type': filter.type.wireValue,
          'value': filter.value,
        },
    };

/// 插件装载后自报的元数据（宿主 `describe`）。
@immutable
class LnReaderPluginInfo {
  const LnReaderPluginInfo({
    required this.id,
    required this.name,
    required this.site,
    required this.version,
    required this.filters,
    required this.imageHeaders,
    required this.hasParsePage,
  });

  factory LnReaderPluginInfo.fromJson(Map<Object?, Object?> json) =>
      LnReaderPluginInfo(
        id: (json['id'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
        site: (json['site'] ?? '').toString(),
        version: (json['version'] ?? '').toString(),
        filters: LnReaderFilter.parseAll(json['filters']),
        imageHeaders: <String, String>{
          if (json['imageHeaders'] is Map)
            for (final MapEntry<Object?, Object?> entry
                in (json['imageHeaders'] as Map).entries)
              entry.key.toString(): entry.value.toString(),
        },
        hasParsePage: json['hasParsePage'] == true,
      );

  final String id;
  final String name;
  final String site;
  final String version;
  final List<LnReaderFilter> filters;

  /// 封面请求需要的头（Referer 等），来自插件的 `imageRequestInit`。
  final Map<String, String> imageHeaders;
  final bool hasParsePage;
}

/// 章节 HTML 规整后的 XHTML 片段与其引用的图片。
@immutable
class LnReaderXhtml {
  const LnReaderXhtml({required this.xhtml, required this.images});

  factory LnReaderXhtml.fromJson(Map<Object?, Object?> json) => LnReaderXhtml(
    xhtml: (json['xhtml'] ?? '').toString(),
    images: <({String url, String fileName})>[
      if (json['images'] is List)
        for (final Object? image in json['images'] as List)
          if (image is Map)
            (
              url: (image['url'] ?? '').toString(),
              fileName: (image['fileName'] ?? '').toString(),
            ),
    ],
  );

  final String xhtml;
  final List<({String url, String fileName})> images;
}

/// 不可信 JSON（v182 旧文件、插件返回值、远端统计）里的整数：是有限数就取整，
/// 否则 null。`jsonDecode` 会把溢出的字面量（`1e400`）解成无穷大，直接
/// `toInt()` 抛 [UnsupportedError]、`as num` 遇到别的类型抛 [TypeError]——坏数据
/// 不许变成 `Error`，这一类入口一律走这里。
int? lnReaderJsonInt(Object? value) =>
    value is num && value.isFinite ? value.toInt() : null;

String? _optionalString(Object? value) {
  if (value == null) return null;
  final String text = value.toString().trim();
  return text.isEmpty ? null : text;
}

/// 插件语言本地名 → BCP 47 主标签（EPUB `dc:language` / `xml:lang` 用）。
/// 认不出的给 `und`，不瞎猜。
String lnReaderLanguageTag(String lang) {
  final String value = lang.toLowerCase();
  const List<(String, String)> table = <(String, String)>[
    ('日本語', 'ja'),
    ('japanese', 'ja'),
    ('english', 'en'),
    ('中文', 'zh'),
    ('汉语', 'zh'),
    ('漢語', 'zh'),
    ('chinese', 'zh'),
    ('한국어', 'ko'),
    ('korean', 'ko'),
    ('español', 'es'),
    ('português', 'pt'),
    ('français', 'fr'),
    ('deutsch', 'de'),
    ('русский', 'ru'),
    ('bahasa indonesia', 'id'),
    ('tiếng việt', 'vi'),
    ('ไทย', 'th'),
    ('العربية', 'ar'),
    ('türkçe', 'tr'),
    ('italiano', 'it'),
    ('polski', 'pl'),
    ('українська', 'uk'),
  ];
  for (final (String needle, String tag) in table) {
    if (value.contains(needle)) return tag;
  }
  return 'und';
}
