/// 7c 刮削元数据的 client 侧记账：host 每部作品的资料落到了本机哪个目标上。
///
/// 增量基线（`since`）只回答「host 上哪些作品变过」，回答不了「本机的目标变没变」：
/// 作品在 host 上没动、本机后来才下载到那个视频（或合集后来才同步过来），增量里就再也
/// 不会出现它。所以两件事分开记——基线照常推进，每部作品另记它落到的目标；目标与记下的
/// 不同（从无到有、删掉重下）时按键补拉那几部。
///
/// 记的是**全部**见过的作品，不只是「没有目标」的：只记后者的话，视频下载过、资料落过、
/// 再删掉重下，就没有任何信号让它重新拉一次。
library;

import 'dart:convert';

import 'package:drift/drift.dart'
    show
        BooleanExpressionOperators,
        Expression,
        Join,
        OrderingTerm,
        TypedResult,
        innerJoin;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/metadata/assigned_directory_seasons.dart';
import 'package:fushi_engine/sync/sync_channel_scope.dart';
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:meta/meta.dart';

/// [VideoMetadataPullLedger] 的偏好键族前缀（设备本地、按通道分槽）。
const String kVideoMetadataPullLedgerPrefPrefix =
    'sync_video_metadata_pull_ledger__';

/// 通道 [scope] 的账存在哪个偏好键。
String videoMetadataPullLedgerPrefKey(SyncChannelScope scope) =>
    '$kVideoMetadataPullLedgerPrefPrefix${scope.id}';

/// 账上的一部作品。
@immutable
final class PulledVideoMetadata {
  const PulledVideoMetadata({required this.updatedAt, required this.target});

  /// 拉到它时 host 的 `updatedAt`。
  final int updatedAt;

  /// 资料落到的本机目标（[localVideoMetadataTargets] 的值）；null = 本机还没有目标，
  /// 或有目标但那次没落成。
  final int? target;

  @override
  bool operator ==(Object other) =>
      other is PulledVideoMetadata &&
      other.updatedAt == updatedAt &&
      other.target == target;

  @override
  int get hashCode => Object.hash(updatedAt, target);
}

/// 一条互联通道的账（设备本地偏好）。
@immutable
final class VideoMetadataPullLedger {
  const VideoMetadataPullLedger({
    this.host,
    this.works = const <VideoMetadataWorkKey, PulledVideoMetadata>{},
  });

  /// 这本账（连同同一通道的增量基线）属于哪台 host；null = 还没记过（升级前的基线）。
  final String? host;

  final Map<VideoMetadataWorkKey, PulledVideoMetadata> works;

  /// 现在接的是 [current] 时还能不能接着用这本账与它的增量基线。基线是 host 时钟的
  /// 戳，换了一台 host 就没有意义：接着用会漏掉新 host 上更早刮好的全部作品。
  bool belongsTo(String current) => host == null || host == current;

  /// 目标已经在本机（[targets]）、但资料没落到它身上的作品。
  List<VideoMetadataWorkKey> due(
    Map<VideoMetadataWorkKey, int> targets,
  ) => <VideoMetadataWorkKey>[
    for (final MapEntry<VideoMetadataWorkKey, PulledVideoMetadata> e
        in works.entries)
      if (targets[e.key] case final int target when target != e.value.target)
        e.key,
  ];

  /// 存成偏好的字符串。作品键拆成最短的数组：合集 `[戳, 目标, 名, 类型]`、单条目
  /// `[戳, 目标, bookUid]`。
  String encode() => jsonEncode(<String, Object?>{
    'host': ?host,
    'works': <Object?>[
      for (final MapEntry<VideoMetadataWorkKey, PulledVideoMetadata> e
          in works.entries)
        <Object?>[
          e.value.updatedAt,
          e.value.target,
          if (e.key.bookUid case final String uid)
            uid
          else ...<Object?>[e.key.collectionName, e.key.collectionType],
        ],
    ],
  });

  /// [encode] 的逆；没有或读坏了 = 空账。
  static VideoMetadataPullLedger decode(String raw) {
    if (raw.isEmpty) return const VideoMetadataPullLedger();
    final Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException {
      return const VideoMetadataPullLedger();
    }
    if (json is! Map<String, Object?>) return const VideoMetadataPullLedger();
    final Map<VideoMetadataWorkKey, PulledVideoMetadata> works =
        <VideoMetadataWorkKey, PulledVideoMetadata>{};
    if (json['works'] case final List<Object?> rows) {
      for (final Object? row in rows) {
        switch (row) {
          case [final int updatedAt, final int? target, final String uid]:
            works[VideoMetadataWorkKey.book(uid)] = PulledVideoMetadata(
              updatedAt: updatedAt,
              target: target,
            );
          case [
            final int updatedAt,
            final int? target,
            final String name,
            final String type,
          ]:
            works[VideoMetadataWorkKey.collection(
              name: name,
              collectionType: type,
            )] = PulledVideoMetadata(
              updatedAt: updatedAt,
              target: target,
            );
        }
      }
    }
    return VideoMetadataPullLedger(
      host: switch (json['host']) {
        final String h => h,
        _ => null,
      },
      works: works,
    );
  }
}

/// [keys] 里本机现在有目标的那些 → 目标的本机标识：合集是自增行 id，视频是加入本机的
/// 时刻。删掉再建 / 再下载，标识就变。有手动指定的季集或目录季号时，标识还含那些指定：认不出
/// 指定的季不落（见 `PersistedVideoMetadata.skippedSeasons`），指定清除或改过之后要再落一次。
/// 查询条数与 [keys] 多少无关。
Future<Map<VideoMetadataWorkKey, int>> localVideoMetadataTargets(
  FushiDatabase db,
  Iterable<VideoMetadataWorkKey> keys,
) async {
  final Set<VideoMetadataWorkKey> wanted = keys.toSet();
  final Map<VideoMetadataWorkKey, int> out = <VideoMetadataWorkKey, int>{};
  void note(VideoMetadataWorkKey key, int target) {
    if (wanted.contains(key)) out[key] = target;
  }

  final AssignedDirectorySeasons assigned = await AssignedDirectorySeasons.load(
    db,
  );
  if (wanted.any((VideoMetadataWorkKey k) => k.isCollection)) {
    final Map<int, int> pins = await _pinFingerprints(db, assigned);
    final $MediaCollectionsTable t = db.mediaCollections;
    for (final TypedResult row
        in await (db.selectOnly(
              t,
            )..addColumns(<Expression<Object>>[t.id, t.name, t.collectionType]))
            .get()) {
      note(
        VideoMetadataWorkKey.collection(
          name: row.read(t.name)!,
          collectionType: row.read(t.collectionType)!,
        ),
        switch (row.read(t.id)!) {
          final int id when pins.containsKey(id) => _mix(pins[id]!, id),
          final int id => id,
        },
      );
    }
  }
  if (wanted.any((VideoMetadataWorkKey k) => !k.isCollection)) {
    final Map<String, VideoEpisodeBindingOverrideRow> pins =
        <String, VideoEpisodeBindingOverrideRow>{
          for (final VideoEpisodeBindingOverrideRow pin
              in await db.select(db.videoEpisodeBindingOverrides).get())
            pin.bookUid: pin,
        };
    final $VideoBooksTable t = db.videoBooks;
    for (final TypedResult row
        in await (db.selectOnly(t)..addColumns(<Expression<Object>>[
              t.bookUid,
              t.videoPath,
              t.localAddedAt,
              t.importedAt,
            ]))
            .get()) {
      final String uid = row.read(t.bookUid)!;
      final int added = switch ((
        row.read(t.localAddedAt) ?? row.read(t.importedAt) ?? 0,
        assigned.seasonOf(
          row.readWithConverter<StoredPath?, String>(t.videoPath),
        ),
      )) {
        (final int at, null) => at,
        (final int at, final int season) => _mix(
          _mixAssigned(17, uid, season),
          at,
        ),
      };
      note(VideoMetadataWorkKey.book(uid), switch (pins[uid]) {
        null => added,
        final VideoEpisodeBindingOverrideRow pin => _mix(
          _mixPin(17, uid, pin.seasonNumber, pin.episodeNumber),
          added,
        ),
      });
    }
  }
  return out;
}

/// 合集 id → 它的成员此刻的手动指定（逐文件、按目录）的指纹；没有指定的合集不在表里。
Future<Map<int, int>> _pinFingerprints(
  FushiDatabase db,
  AssignedDirectorySeasons assigned,
) async {
  final $VideoEpisodeBindingOverridesTable pin =
      db.videoEpisodeBindingOverrides;
  final $MediaCollectionItemsTable item = db.mediaCollectionItems;
  final Map<int, int> out = <int, int>{};
  for (final TypedResult row
      in await (db.selectOnly(pin)
            ..join(<Join>[
              innerJoin(
                item,
                item.entryKey.equalsExp(pin.bookUid) &
                    item.mediaType.equals(MediaKind.video.dbValue),
                useColumns: false,
              ),
            ])
            ..addColumns(<Expression<Object>>[
              item.collectionId,
              pin.bookUid,
              pin.seasonNumber,
              pin.episodeNumber,
            ])
            ..orderBy(<OrderingTerm>[OrderingTerm(expression: pin.bookUid)]))
          .get()) {
    final int collection = row.read(item.collectionId)!;
    out[collection] = _mixPin(
      out[collection] ?? 17,
      row.read(pin.bookUid)!,
      row.read(pin.seasonNumber)!,
      row.read(pin.episodeNumber)!,
    );
  }
  if (assigned.isEmpty) return out;
  final $VideoBooksTable book = db.videoBooks;
  for (final TypedResult row
      in await (db.selectOnly(item)
            ..join(<Join>[
              innerJoin(
                book,
                book.bookUid.equalsExp(item.entryKey),
                useColumns: false,
              ),
            ])
            ..addColumns(<Expression<Object>>[
              item.collectionId,
              item.entryKey,
              book.videoPath,
            ])
            ..where(item.mediaType.equals(MediaKind.video.dbValue))
            ..orderBy(<OrderingTerm>[OrderingTerm(expression: item.entryKey)]))
          .get()) {
    if (assigned.seasonOf(
          row.readWithConverter<StoredPath?, String>(book.videoPath),
        )
        case final int season) {
      final int collection = row.read(item.collectionId)!;
      out[collection] = _mixAssigned(
        out[collection] ?? 17,
        row.read(item.entryKey)!,
        season,
      );
    }
  }
  return out;
}

int _mixAssigned(int hash, String uid, int season) =>
    _mix(uid.codeUnits.fold(hash, _mix), season);

int _mixPin(int hash, String uid, int season, int episode) =>
    _mix(_mix(uid.codeUnits.fold(hash, _mix), season), episode);

/// 记进偏好、跨进程比较，所以不用 [Object.hash]（每个进程的种子不同）。
int _mix(int hash, int value) => (hash * 31 + value) & 0x3fffffffffff;
