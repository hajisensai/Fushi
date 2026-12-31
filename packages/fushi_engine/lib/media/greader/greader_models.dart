/// Google Reader 兼容接口的数据模型（见 `greader_api.dart`）。
library;

/// 文章流的 id。订阅的 id（`feed/…`）由服务器给，另外三个是固定的。
abstract final class GReaderStream {
  static const String all = 'user/-/state/com.google/reading-list';
  static const String starred = 'user/-/state/com.google/starred';
  static const String read = 'user/-/state/com.google/read';

  /// 全部订阅里的未读。协议没有通用的「未读」流（Miniflux 不认），请求时写成
  /// [all] 排除 [read]。
  static const String unread = 'user/-/state/com.google/unread';

  /// 服务器把 `-` 写成自己的用户号（Miniflux：`user/1/state/…`）也算。
  static bool isAll(String id) => _sameState(id, all);
}

bool _sameState(String id, String state) =>
    id.startsWith('user/') &&
    id.endsWith(state.substring(state.indexOf('/state/')));

/// 一篇文章在服务器上的两个状态。[name] 是待发送队列的持久化值，不能改。
enum GReaderFlag {
  read(GReaderStream.read),
  starred(GReaderStream.starred);

  const GReaderFlag(this.tag);

  /// `edit-tag` 用的标记。
  final String tag;

  bool matches(String category) => _sameState(category, tag);
}

class GReaderSubscription {
  const GReaderSubscription({
    required this.id,
    required this.title,
    this.folder,
  });

  final String id;
  final String title;
  final String? folder;

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    'folder': ?folder,
  };

  static GReaderSubscription? fromJson(Object? json) => switch (json) {
    {'id': final String id, 'title': final String title} => GReaderSubscription(
      id: id,
      title: title,
      folder: json['folder'] is String ? json['folder']! as String : null,
    ),
    _ => null,
  };
}

class GReaderEntry {
  const GReaderEntry({
    required this.id,
    required this.streamId,
    required this.title,
    required this.link,
    required this.published,
    required this.read,
    required this.starred,
  });

  /// 64 位 id 的 16 位十六进制（[greaderItemId]）。
  final String id;

  /// 来自哪个订阅（[GReaderSubscription.id]）。
  final String streamId;
  final String title;

  /// 原文地址；条目没给或不是网页时为 null。
  final Uri? link;

  /// 发布时间，Unix 秒。
  final int published;
  final bool read;
  final bool starred;

  bool flag(GReaderFlag flag) => switch (flag) {
    GReaderFlag.read => read,
    GReaderFlag.starred => starred,
  };

  GReaderEntry withFlag(GReaderFlag flag, bool value) => GReaderEntry(
    id: id,
    streamId: streamId,
    title: title,
    link: link,
    published: published,
    read: flag == GReaderFlag.read ? value : read,
    starred: flag == GReaderFlag.starred ? value : starred,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'streamId': streamId,
    'title': title,
    'link': ?link?.toString(),
    'published': published,
    'read': read,
    'starred': starred,
  };

  static GReaderEntry? fromJson(Object? json) => switch (json) {
    {
      'id': final String id,
      'streamId': final String streamId,
      'title': final String title,
      'published': final int published,
      'read': final bool read,
      'starred': final bool starred,
    } =>
      GReaderEntry(
        id: id,
        streamId: streamId,
        title: title,
        link: json['link'] is String
            ? Uri.tryParse(json['link']! as String)
            : null,
        published: published,
        read: read,
        starred: starred,
      ),
    _ => null,
  };
}

const String _longIdPrefix = 'tag:google.com,2005:reader/item/';

final RegExp _decimalId = RegExp(r'^-?\d{1,20}$');
final RegExp _hexId = RegExp(r'^[0-9a-fA-F]{1,16}$');

/// 协议里条目 id 的两种写法（十进制、带前缀的十六进制）→ 16 位小写十六进制；认不出
/// 回 null。
String? greaderItemId(String raw) {
  final BigInt? value = switch (raw) {
    _ when raw.startsWith(_longIdPrefix) => _hex(
      raw.substring(_longIdPrefix.length),
    ),
    _ when _decimalId.hasMatch(raw) => BigInt.parse(raw),
    _ => _hex(raw),
  };
  if (value == null || value == BigInt.zero) return null;
  return value.toUnsigned(64).toRadixString(16).padLeft(16, '0');
}

BigInt? _hex(String text) =>
    _hexId.hasMatch(text) ? BigInt.parse(text, radix: 16) : null;

/// [greaderItemId] 的结果 → 发给服务器的长写法。
String greaderLongItemId(String id) => '$_longIdPrefix$id';
