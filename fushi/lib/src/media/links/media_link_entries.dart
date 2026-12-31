import 'dart:io' show File;

import 'package:fushi/src/mining/galgame_repository.dart'
    show galgameEntryFromRow;
import 'package:fushi/src/utils/cover_image.dart'
    show kLocalCoverDecodePixelWidth, resizedFileImage;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/collections/collection_cover.dart'
    show
        collectionOwnCoverCandidates,
        firstExistingCoverPath,
        loadCollectionOwnCoverCandidates;
import 'package:material_ui/material_ui.dart';

/// 作品图谱一个端点在本机的展示信息（[resolveMediaLinkEntry] 产出）。
@immutable
class MediaLinkEntry {
  const MediaLinkEntry({
    required this.endpoint,
    required this.title,
    required this.inLibrary,
    this.coverPath,
    this.remoteMemberKeys = const <String>[],
  });

  final MediaLinkEndpoint endpoint;

  /// 显示标题；本机没有该条目时是由键推出的最佳猜测（书 bookKey 由标题派生）。
  final String title;

  /// 本机库里是否存在该条目。false = 「未入库」灰卡。
  final bool inLibrary;

  /// 本地封面绝对路径（可空）。
  final String? coverPath;

  /// 视频合集里「本机没有对应视频行」的成员的 entryKey（= 远端视频 id）——合集
  /// 清单是跨端 union，这些是 Jellyfin / Emby 混排或互联 host 上的集
  /// （`CollectionEpisodeSlot` 文件头）。按成员序，最多
  /// [kMediaLinkRemoteMemberKeysMax] 个：卡片只拿它们问远端要一张海报，不需要全部。
  /// 其余种类恒为空。
  final List<String> remoteMemberKeys;

  /// 有远端成员：卡片据此画云图标，与视频库合集卡同一提示。
  bool get hasRemoteMembers => remoteMemberKeys.isNotEmpty;
}

/// [MediaLinkEntry.remoteMemberKeys] 最多留几个。海报只要一张，多留几个是为了
/// 第一个成员在服务器上已删掉 / 换了 id 时仍能从同一次查询里拿到下一个的海报。
const int kMediaLinkRemoteMemberKeysMax = 5;

/// 某个详情页视角下的一条连接：[other] 是另一端，[otherIsFrom] 表示另一端是不是
/// 连接的 `from`（adaptation 的原作、theme_song 的音乐那一端）。
@immutable
class MediaLinkView {
  const MediaLinkView({
    required this.row,
    required this.other,
    required this.otherIsFrom,
  });

  final MediaLinkRow row;
  final MediaLinkEntry other;
  final bool otherIsFrom;

  MediaLinkId get id => mediaLinkIdOf(row);
  MediaLinkRelation? get relation => MediaLinkRelation.tryParse(row.relation);
  MediaLinkState get state => mediaLinkStateOf(row);
}

/// 端点种类 ↔ 合集 / 库页的 [MediaKind]（只用于封面解析与图标；作品图谱自己的
/// 值域与 [MediaKind] 不同，跨域换算只在这里写一次）。
MediaKind? mediaKindOfLinkKind(MediaLinkKind kind) => switch (kind) {
  MediaLinkKind.book || MediaLinkKind.audiobook => MediaKind.epub,
  MediaLinkKind.videoCollection ||
  MediaLinkKind.videoEpisode => MediaKind.video,
  MediaLinkKind.game => MediaKind.game,
  MediaLinkKind.musicAlbum || MediaLinkKind.musicTrack => null,
};

/// 条目的本机封面文件，按库页解码上限缩放；没有返回 null。任何种类都能用——专辑 / 曲目
/// 不在 [MediaKind] 里，拿 [mediaKindOfLinkKind] 当「有没有封面」的判据会漏掉它们。
ImageProvider? mediaLinkLocalCoverImage(MediaLinkEntry entry) {
  final String? path = entry.coverPath;
  return path == null || path.isEmpty
      ? null
      : resizedFileImage(File(path), width: kLocalCoverDecodePixelWidth);
}

/// 端点种类的显示名。
String mediaLinkKindLabel(MediaLinkKind kind) => switch (kind) {
  MediaLinkKind.videoCollection => t.media_link_kind_video_collection,
  MediaLinkKind.videoEpisode => t.media_link_kind_video_episode,
  MediaLinkKind.book => t.media_link_kind_book,
  MediaLinkKind.game => t.media_link_kind_game,
  MediaLinkKind.musicAlbum => t.media_link_kind_music_album,
  MediaLinkKind.musicTrack => t.media_link_kind_music_track,
  MediaLinkKind.audiobook => t.media_link_kind_audiobook,
};

/// 端点种类的图标（占位封面与选择器行首用）。
IconData mediaLinkKindIcon(MediaLinkKind kind) => switch (kind) {
  MediaLinkKind.videoCollection => FushiIcons.video,
  MediaLinkKind.videoEpisode => FushiIcons.video,
  MediaLinkKind.book => FushiIcons.books,
  MediaLinkKind.game => FushiIcons.game,
  MediaLinkKind.musicAlbum => FushiIcons.music,
  MediaLinkKind.musicTrack => FushiIcons.music,
  MediaLinkKind.audiobook => FushiIcons.audiobook,
};

/// 关系的显示名。
String mediaLinkRelationLabel(MediaLinkRelation relation) => switch (relation) {
  MediaLinkRelation.adaptation => t.media_link_relation_adaptation,
  MediaLinkRelation.themeSong => t.media_link_relation_theme_song,
  MediaLinkRelation.soundtrack => t.media_link_relation_soundtrack,
  MediaLinkRelation.sameWork => t.media_link_relation_same_work,
  MediaLinkRelation.cast => t.media_link_relation_cast,
  MediaLinkRelation.sequel => t.media_link_relation_sequel,
  MediaLinkRelation.sideStory => t.media_link_relation_side_story,
};

/// 卡片角标：站在本页条目的视角描述另一端是什么（「原作」「改编作」「主题曲」…）。
String mediaLinkBadgeLabel(MediaLinkView view) {
  final MediaLinkRelation? relation = view.relation;
  if (relation == null) return view.row.relation;
  if (relation == MediaLinkRelation.adaptation) {
    return view.otherIsFrom
        ? t.media_link_role_original
        : t.media_link_role_adapted;
  }
  return mediaLinkRelationLabel(relation);
}

/// 把一个端点解析成本机展示信息。本机不存在时 [MediaLinkEntry.inLibrary] 为
/// false，标题由键推出（不抛）。
Future<MediaLinkEntry> resolveMediaLinkEntry(
  FushiDatabase db,
  MediaLinkEndpoint endpoint,
) async {
  MediaLinkEntry missing(String title) =>
      MediaLinkEntry(endpoint: endpoint, title: title, inLibrary: false);
  switch (endpoint.kind) {
    case MediaLinkKind.book:
    case MediaLinkKind.audiobook:
      final EpubBookRow? book = await db.getEpubBook(endpoint.key);
      if (book == null) return missing(endpoint.key);
      return MediaLinkEntry(
        endpoint: endpoint,
        title: book.title,
        inLibrary: true,
        coverPath: book.coverPath,
      );
    case MediaLinkKind.videoEpisode:
      final VideoBookRow? video = await db.getVideoBookByBookUid(endpoint.key);
      if (video == null) return missing(endpoint.key);
      return MediaLinkEntry(
        endpoint: endpoint,
        title: video.title,
        inLibrary: true,
        coverPath: rootRegistry.tryResolveNullable(video.coverPath),
      );
    case MediaLinkKind.videoCollection:
      final int? id = collectionIdOfTagEntryKey(endpoint.key);
      final MediaCollectionRow? collection = id == null
          ? null
          : await db.getMediaCollectionById(id);
      if (collection == null) return missing(endpoint.key);
      final _CollectionMembersScan members = await _scanCollectionMembers(
        db,
        collection.id,
      );
      return MediaLinkEntry(
        endpoint: endpoint,
        title: collection.name,
        inLibrary: true,
        coverPath: await _videoCollectionPosterPath(db, collection, members),
        remoteMemberKeys: members.remoteKeys,
      );
    case MediaLinkKind.game:
      final GalgameRow? game = await db.getGalgame(endpoint.key);
      if (game == null) return missing(endpoint.key);
      final List<GalgameSourceRow> sources = await db.getGalgameSources(
        endpoint.key,
      );
      return MediaLinkEntry(
        endpoint: endpoint,
        title: galgameEntryFromRow(game, sources: sources).displayName,
        inLibrary: true,
        coverPath: rootRegistry.tryResolveNullable(game.coverPath),
      );
    case MediaLinkKind.musicAlbum:
      final MusicAlbumRow? album = await db.getMusicAlbum(endpoint.key);
      if (album == null) return missing(endpoint.key);
      return MediaLinkEntry(
        endpoint: endpoint,
        title: album.title,
        inLibrary: true,
        coverPath: rootRegistry.tryResolveNullable(album.coverPath),
      );
    case MediaLinkKind.musicTrack:
      final MusicTrackRow? track = await db.getMusicTrack(endpoint.key);
      if (track == null || track.deletedAt != null) {
        return missing(endpoint.key);
      }
      final String? albumUid = track.albumUid;
      final MusicAlbumRow? album = albumUid == null
          ? null
          : await db.getMusicAlbum(albumUid);
      return MediaLinkEntry(
        endpoint: endpoint,
        title: track.title,
        inLibrary: true,
        coverPath: rootRegistry.tryResolveNullable(album?.coverPath),
      );
  }
}

/// 某个本机条目的全部连接（不含墓碑），已解析好另一端。未知种类 / 关系的行
/// （对端未来版本写的）跳过。已确认在前、建议在后，各自按创建时间。
Future<List<MediaLinkView>> loadMediaLinkViews(
  FushiDatabase db,
  MediaLinkEndpoint self,
) async {
  final List<MediaLinkView> views = <MediaLinkView>[];
  for (final MediaLinkRow row in await db.mediaLinksForEndpoint(
    self.kind,
    self.key,
  )) {
    final bool selfIsFrom =
        row.fromKind == self.kind.dbValue && row.fromKey == self.key;
    final MediaLinkKind? otherKind = MediaLinkKind.tryParse(
      selfIsFrom ? row.toKind : row.fromKind,
    );
    if (otherKind == null || MediaLinkRelation.tryParse(row.relation) == null) {
      continue;
    }
    final MediaLinkEntry other = await resolveMediaLinkEntry(db, (
      kind: otherKind,
      key: selfIsFrom ? row.toKey : row.fromKey,
    ));
    views.add(MediaLinkView(row: row, other: other, otherIsFrom: !selfIsFrom));
  }
  return views;
}

/// 手动连接对话框里可选的目标种类（有声书与其 EPUB 共用 bookKey，连书即可）。
const List<MediaLinkKind> kMediaLinkPickableKinds = <MediaLinkKind>[
  MediaLinkKind.videoCollection,
  MediaLinkKind.videoEpisode,
  MediaLinkKind.book,
  MediaLinkKind.game,
  // 主题曲连接（作品图谱 L2）的音乐端。专辑端点只由同步 / 推断带来：OP / ED 是单曲，
  // 手动连接选曲目即可，分段按钮也放不下第六段。
  MediaLinkKind.musicTrack,
];

/// 主题曲连接要求一端是音乐、一端是视频（合集或单个视频）。
bool mediaLinkThemeSongCompatible(MediaLinkKind a, MediaLinkKind b) {
  bool isMusic(MediaLinkKind k) =>
      k == MediaLinkKind.musicTrack || k == MediaLinkKind.musicAlbum;
  bool isVideo(MediaLinkKind k) =>
      k == MediaLinkKind.videoCollection || k == MediaLinkKind.videoEpisode;
  return (isMusic(a) && isVideo(b)) || (isVideo(a) && isMusic(b));
}

/// 主题曲连接的方向固定为「音乐 → 视频」（`MediaLinkRelation.themeSong` 的约定）。
bool mediaLinkIsMusicKind(MediaLinkKind k) =>
    k == MediaLinkKind.musicTrack || k == MediaLinkKind.musicAlbum;

/// 某种类的全部本机条目（手动连接的候选），按标题排序。
Future<List<MediaLinkEntry>> loadMediaLinkCandidates(
  FushiDatabase db,
  MediaLinkKind kind,
) async {
  final List<MediaLinkEntry> out = <MediaLinkEntry>[];
  switch (kind) {
    case MediaLinkKind.book:
    case MediaLinkKind.audiobook:
      for (final EpubBookRow b in await db.getAllEpubBooks()) {
        out.add(
          MediaLinkEntry(
            endpoint: (kind: kind, key: b.bookKey),
            title: b.title,
            inLibrary: true,
            coverPath: b.coverPath,
          ),
        );
      }
    case MediaLinkKind.videoEpisode:
      for (final VideoBookRow v in await db.allVideoBooks()) {
        out.add(
          MediaLinkEntry(
            endpoint: (kind: kind, key: v.bookUid),
            title: v.title,
            inLibrary: true,
            coverPath: rootRegistry.tryResolveNullable(v.coverPath),
          ),
        );
      }
    case MediaLinkKind.videoCollection:
      // 合集表不带种类列：按成员推导出的视频库域取（与「加入合集」同一判据）。
      final Map<int, List<MediaImageRow>> discCovers =
          <int, List<MediaImageRow>>{};
      for (final MediaImageRow row in await db.getMediaImagesOfKind(
        MediaImageKind.discCover,
      )) {
        if (row.collectionId case final int id) {
          (discCovers[id] ??= <MediaImageRow>[]).add(row);
        }
      }
      for (final MediaCollectionRow c
          in await db.getMediaCollectionsForEntryDomain(MediaKind.video, '')) {
        out.add(
          MediaLinkEntry(
            endpoint: (kind: kind, key: collectionTagEntryKey(c.id)),
            title: c.name,
            inLibrary: true,
            coverPath: await firstExistingCoverPath(
              collectionOwnCoverCandidates(c, discCovers[c.id]),
            ),
          ),
        );
      }
    case MediaLinkKind.game:
      final Map<String, List<GalgameSourceRow>> sources = await db
          .getAllGalgameSources();
      for (final GalgameRow g in await db.getAllGalgames()) {
        out.add(
          MediaLinkEntry(
            endpoint: (kind: kind, key: g.id),
            title: galgameEntryFromRow(
              g,
              sources: sources[g.id] ?? const <GalgameSourceRow>[],
            ).displayName,
            inLibrary: true,
            coverPath: rootRegistry.tryResolveNullable(g.coverPath),
          ),
        );
      }
    case MediaLinkKind.musicAlbum:
      for (final MusicAlbumRow a in await db.listMusicAlbums()) {
        out.add(
          MediaLinkEntry(
            endpoint: (kind: kind, key: a.albumUid),
            title: a.title,
            inLibrary: true,
            coverPath: rootRegistry.tryResolveNullable(a.coverPath),
          ),
        );
      }
    case MediaLinkKind.musicTrack:
      final Map<String, MusicAlbumRow> albums = <String, MusicAlbumRow>{
        for (final MusicAlbumRow a in await db.listMusicAlbums()) a.albumUid: a,
      };
      for (final MusicTrackRow tr in await db.listMusicTracks()) {
        if (tr.deletedAt != null) continue;
        final MusicAlbumRow? album = tr.albumUid == null
            ? null
            : albums[tr.albumUid];
        out.add(
          MediaLinkEntry(
            endpoint: (kind: kind, key: tr.trackUid),
            // 同名曲目（TV size / 完整版 / 伴奏）靠专辑名区分。
            title: album == null ? tr.title : '${tr.title} · ${album.title}',
            inLibrary: true,
            coverPath: rootRegistry.tryResolveNullable(album?.coverPath),
          ),
        );
      }
  }
  out.sort((MediaLinkEntry a, MediaLinkEntry b) => a.title.compareTo(b.title));
  return out;
}

/// 视频合集 [collectionId] 里本机没有视频行的成员（远端集）的 entryKey，按成员序、
/// 最多 [kMediaLinkRemoteMemberKeysMax] 个（见 [MediaLinkEntry.remoteMemberKeys]）。
/// 视频合集成员一趟扫描的结果：本机有行的成员封面候选（按成员序）+ 本机没有
/// 行的远端成员 entryKey（[MediaLinkEntry.remoteMemberKeys]）。
typedef _CollectionMembersScan = ({
  List<String> localCoverCandidates,
  List<String> remoteKeys,
});

Future<_CollectionMembersScan> _scanCollectionMembers(
  FushiDatabase db,
  int collectionId,
) async {
  final List<String> covers = <String>[];
  final List<String> remote = <String>[];
  final List<String> uids = <String>[
    for (final MediaCollectionItemRow item in await db.getCollectionItems(
      collectionId,
    ))
      if (item.mediaType == MediaKind.video.dbValue) item.entryKey,
  ];
  final Map<String, VideoBookRow> rows = await db.videoBooksByUids(uids);
  for (final String uid in uids) {
    final VideoBookRow? row = rows[uid];
    if (row == null) {
      if (remote.length < kMediaLinkRemoteMemberKeysMax) remote.add(uid);
      continue;
    }
    final String? cover = rootRegistry.tryResolveNullable(row.coverPath);
    if (cover != null && cover.isNotEmpty) covers.add(cover);
  }
  return (localCoverCandidates: covers, remoteKeys: remote);
}

/// 合集卡的本地竖版海报，顺序与视频库合集卡（`HomeVideoPage`
/// `_collectionPosterProvider`）一致：合集自有层（自有封面 → 原盘盘面图）→ 刮削
/// 作品海报（cover / poster 的本地文件）→ 成员本地封面借用（从媒体服务器加入的
/// 剧，各集共用落盘的作品海报）。都没有为 null——有远端成员时区块再按 id 问远端
/// 要剧海报（[MediaLinksSection.remoteVideoSources]），否则占位图。
Future<String?> _videoCollectionPosterPath(
  FushiDatabase db,
  MediaCollectionRow collection,
  _CollectionMembersScan members,
) async {
  final String? own = await firstExistingCoverPath(
    await loadCollectionOwnCoverCandidates(db, collection),
  );
  if (own != null) return own;
  final VideoMetadataWorkRow? work = await db
      .resolveVideoMetadataWorkForCollection(collection.id);
  if (work != null) {
    final List<VideoMetadataImageRow> images =
        (await db.getVideoMetadataImages(workId: work.id)).toList()..sort(
          (VideoMetadataImageRow a, VideoMetadataImageRow b) =>
              a.position.compareTo(b.position),
        );
    final String? scraped = await firstExistingCoverPath(<String>[
      for (final String kind in const <String>['cover', 'poster'])
        for (final VideoMetadataImageRow row in images)
          if (row.kind == kind &&
              (rootRegistry.tryResolveNullable(row.localPath)?.isNotEmpty ??
                  false))
            rootRegistry.localPathOrEmpty(row.localPath!),
    ]);
    if (scraped != null) return scraped;
  }
  return firstExistingCoverPath(members.localCoverCandidates);
}
