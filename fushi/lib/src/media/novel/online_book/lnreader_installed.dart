import 'package:flutter/foundation.dart';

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

/// 不可信 JSON（v182 旧文件、插件返回值、远端统计）里的整数：是有限数就取整，
/// 否则 null。`jsonDecode` 会把溢出的字面量（`1e400`）解成无穷大，直接
/// `toInt()` 抛 [UnsupportedError]、`as num` 遇到别的类型抛 [TypeError]——坏数据
/// 不许变成 `Error`，这一类入口一律走这里。
int? lnReaderJsonInt(Object? value) =>
    value is num && value.isFinite ? value.toInt() : null;
