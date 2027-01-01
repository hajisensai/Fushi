/// 书架条目 ↔ 媒体服务器上的书类条目（`media_server_book_links` 表的领域模型）。
///
/// 归属规则：
///
/// - 一个书架条目至多对应**一台服务器的一个条目**。从哪台下载（或在哪台在线播放）就记哪台；
///   已有归属的条目不因为又从另一台下载了同名的书而改归属（同名在本机就是同一本，第二次
///   导入会被跳过），除非原归属那个账号已经登出。
/// - 服务器用「账号 id」认（[accountId]：Jellyfin 的用户 GUID，每个服务器数据库随机生成）。
///   地址、线路、服务器名怎么改都不影响归属；两台服务器上条目 id 相同（Jellyfin 的条目 id
///   是路径的散列，同样的目录结构会撞）也不会串。
/// - 删掉 / 登出服务器时本表不动：归属休眠，进度留在本机；同一个账号重新登录后自动续上，
///   这期间读到的位置照常补传。删书时同事务删归属，服务器上的记录不动。
library;

import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio_core.dart'
    show RemoteAudioBinding, RemoteAudioTrack;
import 'package:fushi_core/fushi_core.dart';

/// 服务器给这个条目记位置用的单位，由**服务器上的文件格式**决定，与它在本机被导入成什么
/// 无关（EPUB 可以当漫画导入，服务器上它仍按全书比例记）。
enum MediaServerPositionUnit {
  /// 全书比例（EPUB、以及服务器自己打不开的其它文字格式）。
  fraction('fraction'),

  /// 第几页，从 0 数（PDF、CBZ 等图片包）。
  page('page'),

  /// 播放毫秒。
  audio('audio');

  const MediaServerPositionUnit(this.dbValue);

  /// 落库值（冻结）。
  final String dbValue;

  static MediaServerPositionUnit? tryParse(String value) {
    for (final MediaServerPositionUnit unit in values) {
      if (unit.dbValue == value) return unit;
    }
    return null;
  }
}

/// 归属挂在哪一侧：书（`epub_books.uid`，含漫画 / PDF）还是有声书（`srt_books.uid`）。
enum MediaServerLinkHost {
  book('epub'),
  audiobook('srt');

  const MediaServerLinkHost(this.dbValue);

  /// 落库值（冻结，与 `MediaKind` 的同名值一致）。
  final String dbValue;
}

/// 一条归属；字段含义见 `MediaServerBookLinks` 表。
final class MediaServerBookLink {
  const MediaServerBookLink({
    required this.host,
    required this.hostUid,
    required this.provider,
    required this.accountId,
    required this.itemId,
    required this.unit,
    required this.createdAt,
    this.tracks = const <RemoteAudioTrack>[],
    this.syncedLocalAt,
    this.syncedServerMark,
  });

  static const String providerJellyfin = 'jellyfin';

  final MediaServerLinkHost host;
  final String hostUid;
  final String provider;
  final String accountId;

  /// 服务器条目 id；「整个文件夹当一本」的有声书是文件夹 id（每个文件各是一个条目，
  /// 见 [tracks]）。
  final String itemId;
  final MediaServerPositionUnit unit;

  /// 有声书的各音频条目（`ino` = 服务器条目 id），按本机播放顺序；还没问过服务器时为空。
  final List<RemoteAudioTrack> tracks;
  final int createdAt;

  /// 上次两边一致时本机位置的戳；null = 从没对过。
  final int? syncedLocalAt;

  /// 上次两边一致时服务器那条记录的样子（位置 + 已读 + 时刻），见
  /// `MediaServerBookState.mark`；或 [goneMark]。
  final String? syncedServerMark;

  /// [syncedServerMark] 取这个值 = 条目在服务器上找不到了，已经告诉过用户。
  String get goneMark => '$itemId|gone';

  /// 进程内唯一键（锁、去重用）。
  String get key => keyOf(host, hostUid);

  static String keyOf(MediaServerLinkHost host, String hostUid) =>
      '${host.dbValue}:$hostUid';

  /// 两边的位置对齐过没有。
  bool get aligned => syncedLocalAt != null;

  MediaServerBookLink withTracks(List<RemoteAudioTrack> tracks) =>
      MediaServerBookLink(
        host: host,
        hostUid: hostUid,
        provider: provider,
        accountId: accountId,
        itemId: itemId,
        unit: unit,
        createdAt: createdAt,
        tracks: tracks,
        syncedLocalAt: syncedLocalAt,
        syncedServerMark: syncedServerMark,
      );

  /// 读不懂（未知单位 / 宿主，来自更新版本的库）返回 null：不同步，也不改它。
  static MediaServerBookLink? fromRow(MediaServerBookLinkRow row) {
    final MediaServerPositionUnit? unit = MediaServerPositionUnit.tryParse(
      row.positionUnit,
    );
    final MediaServerLinkHost? host = MediaServerLinkHost.values
        .where((MediaServerLinkHost h) => h.dbValue == row.hostKind)
        .firstOrNull;
    if (unit == null || host == null) return null;
    return MediaServerBookLink(
      host: host,
      hostUid: row.hostUid,
      provider: row.provider,
      accountId: row.accountId,
      itemId: row.itemId,
      unit: unit,
      createdAt: row.createdAt,
      tracks: switch (row.tracksJson) {
        // 解不出来 = 没问过，下一轮重新问。
        final String json =>
          RemoteAudioBinding.decodeTracks(json) ?? const <RemoteAudioTrack>[],
        null => const <RemoteAudioTrack>[],
      },
      syncedLocalAt: row.syncedLocalAt,
      syncedServerMark: row.syncedServerMark,
    );
  }

  MediaServerBookLinksCompanion toCompanion() =>
      MediaServerBookLinksCompanion.insert(
        hostKind: host.dbValue,
        hostUid: hostUid,
        provider: provider,
        accountId: accountId,
        itemId: itemId,
        positionUnit: unit.dbValue,
        tracksJson: Value<String?>(
          tracks.isEmpty ? null : RemoteAudioBinding.encodeTracks(tracks),
        ),
        createdAt: createdAt,
        syncedLocalAt: Value<int?>(syncedLocalAt),
        syncedServerMark: Value<String?>(syncedServerMark),
      );
}

/// 归属的读写口。
final class MediaServerBookLinkRepository {
  const MediaServerBookLinkRepository(this._db);

  final FushiDatabase _db;

  Future<List<MediaServerBookLink>> all() async => <MediaServerBookLink>[
    for (final MediaServerBookLinkRow row
        in await _db.getAllMediaServerBookLinks())
      ?MediaServerBookLink.fromRow(row),
  ];

  Future<MediaServerBookLink?> get(
    MediaServerLinkHost host,
    String hostUid,
  ) async {
    final MediaServerBookLinkRow? row = await _db.getMediaServerBookLink(
      host.dbValue,
      hostUid,
    );
    return row == null ? null : MediaServerBookLink.fromRow(row);
  }

  /// 记下归属（规则见库文档）：已有归属、且 [accountAvailable] 说那个账号还登录着时不动，
  /// 返回 false。同一个条目重复登记也不动（不丢已对齐的基线）。
  Future<bool> claim(
    MediaServerBookLink link, {
    required bool Function(MediaServerBookLink existing) accountAvailable,
  }) => _db.transaction(() async {
    final MediaServerBookLink? existing = await get(link.host, link.hostUid);
    if (existing != null &&
        (accountAvailable(existing) ||
            (existing.accountId == link.accountId &&
                existing.itemId == link.itemId))) {
      return false;
    }
    await _db.upsertMediaServerBookLink(link.toCompanion());
    return true;
  });

  /// 服务器上找不到这个条目了，已经告诉过用户：记在服务器那一侧的基线里，重启后不再提。
  /// 条目回来时它的记录与这个不同，照「服务器那边动过」重新对齐；本机一侧的基线不动。
  Future<void> markGone(MediaServerBookLink link) =>
      _db.updateMediaServerBookLink(
        MediaServerBookLinksCompanion(
          hostKind: Value<String>(link.host.dbValue),
          hostUid: Value<String>(link.hostUid),
          syncedServerMark: Value<String?>(link.goneMark),
        ),
        itemId: link.itemId,
        accountId: link.accountId,
      );

  /// 记下问到的音轨表。
  Future<void> saveTracks(MediaServerBookLink link) =>
      _db.updateMediaServerBookLink(
        link.toCompanion(),
        itemId: link.itemId,
        accountId: link.accountId,
      );

  /// 两边此刻一致。归属期间改过的（改归属 / 删书）不写。[localAt] 为 null = 本机没有位置
  /// （服务器只标了读完），仍算从没对齐过。
  Future<void> markSynced(
    MediaServerBookLink link, {
    required int? localAt,
    required String serverMark,
  }) => _db.updateMediaServerBookLink(
    MediaServerBookLinksCompanion(
      hostKind: Value<String>(link.host.dbValue),
      hostUid: Value<String>(link.hostUid),
      syncedLocalAt: localAt == null
          ? const Value<int?>.absent()
          : Value<int?>(localAt),
      syncedServerMark: Value<String?>(serverMark),
    ),
    itemId: link.itemId,
    accountId: link.accountId,
  );
}
