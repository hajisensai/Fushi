/// 清单类同步种类（架构重构 B2，manifest-kind-kernel）：一份能整份交换的规范化 JSON
/// 清单——合集、标签、作品图谱、在线源条目、书的读完标记、通知的已读 / 清除状态、视频的归档标记。
///
/// 「编解码、host 上存的形状、云盘上按设备分文件的命名、本机清单怎么读、LWW 种类怎么并」
/// **只在这里写一遍**：
///
/// - client 的同步内核（app 的 `sync_orchestrator/manifest_sync.part.dart`）对每个清单类
///   种类跑同一套「拉 → 锁内并入 → 判要不要推 → 推」，两条通道都是；
/// - host 的清单端点（`host_manifest_bodies.dart`、`fushi_sync_server/sync_state.part.dart`）
///   用同一个描述编解码、读本机清单、并入 LWW 清单。
///
/// 每个清单类种类挂在同步种类登记表（[SyncKind.manifest]）上；新增一个清单类种类 = 在这里
/// 写一个子类并登记进表，两端自动接上（`fushi/test/sync/manifest_sync_kernel_test.dart` 对表里
/// 每一项跑同一组契约用例）。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/video_archive_sync.dart';
import 'package:fushi_engine/sync/book_finish_mark_sync.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/collection_sync_engine.dart'
    show loadLocalCollectionManifest;
import 'package:fushi_engine/sync/kinds/sync_kind.dart';
import 'package:fushi_engine/sync/media_link_sync.dart';
import 'package:fushi_engine/sync/notice_state_sync.dart';
import 'package:fushi_engine/sync/online_library_sync.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_manifest_codec.dart';
import 'package:fushi_engine/sync/tag_sync.dart';

/// 互联 host 上存的是什么形状。
enum ManifestLiveShape {
  /// host 存一份并集（host 数据库就是那份清单）：GET 拿到并集，client 并入后判
  /// [HostedManifestKind.hostNeedsPush] 再 POST。
  union,

  /// host 按设备各存一份（含 host 自己的）：GET 拿到 `{"manifests": [...]}`，client 并入
  /// 别的设备的那几份，本机那份与 host 存着的不同才 PUT。
  perDevice,
}

/// [ManifestLiveShape.perDevice] 的 host GET 体里装各设备清单的键。
const String _kPerDeviceManifestsKey = 'manifests';

/// 一个清单类种类。
///
/// 解码不是虚方法：远端 JSON 只能交给声明处查过的解析回调（`@remoteJsonParser`，只能标在
/// 静态分派的声明上），所以按子类分派的解码写在扩展 [ManifestKindCodec] 里。
sealed class ManifestKind<M extends CanonicalJsonManifest> {
  const ManifestKind();

  /// 登记表里对应的种类。
  SyncKindId get id;

  /// 文件箱上本种类的文件名前缀：清单类种类同住一个命名空间（app 的
  /// `kSyncCollectionsNamespace`），各写各的 `<fileStem>-<deviceId>.json`，读时折叠全部设备的。
  String get fileStem;

  /// 设备 id 为空（未配置 / 测试）时本端写的单文件名；null = 没有设备 id 就不跑这个种类
  /// （按设备分份的种类认不出哪份是自己的）。合集的单文件名同时是 per-device 布局前所有
  /// 设备共写的旧文件：读到就并入、本端文件落地后删掉（[absorbsLegacySingleFile]）。
  String? get singleFileName => '$fileStem.json';

  /// 读到旧单文件（[singleFileName]，别的设备写的）后，本端 per-device 文件落地时删掉它。
  bool get absorbsLegacySingleFile => false;

  /// host 上存的形状，由类层级决定：[HostedManifestKind] 是并集，[PerDeviceManifestKind]
  /// 按设备各存一份（形状与「能不能整份读本机清单 / 一份属于哪台设备」在类型上绑在一起）。
  ManifestLiveShape get liveShape => switch (this) {
    HostedManifestKind<M>() => ManifestLiveShape.union,
    PerDeviceManifestKind<M>() => ManifestLiveShape.perDevice,
  };

  /// 同步报告里本种类互联阶段的维度名。
  String get liveStageLabel;

  /// 同步报告里本种类文件箱阶段的维度名。
  String get cloudStageLabel;

  /// 清单里没有任何内容（本端从没发布过时不为它建空文件）。
  bool isEmpty(M manifest);

  /// host 上的端点路径（登记表里的 live 端点）。
  String get liveEndpointPath => syncLiveEndpointPath(id);

  /// 推本机清单的 HTTP 方法（并集 POST 回并入结果；按设备分份 PUT 覆盖本机那份）。
  String get livePushMethod => switch (liveShape) {
    ManifestLiveShape.union => 'POST',
    ManifestLiveShape.perDevice => 'PUT',
  };

  /// 本端在文件箱上的文件名。设备 id 为空且没有 [singleFileName] 的种类不会调到这里。
  String fileNameFor(String deviceId) =>
      deviceId.isEmpty ? singleFileName! : '$fileStem-$deviceId.json';

  /// [name] 是不是本种类的一份清单文件（前缀互不相同，各种类的折叠不会误读别人的）。
  bool isFileName(String name) =>
      (singleFileName != null && name == singleFileName) ||
      (name.startsWith('$fileStem-') && name.endsWith('.json'));
}

/// host 持有、本机能整份读出的清单类种类（host 端点在后台现算报文体）。
sealed class HostedManifestKind<M extends CanonicalJsonManifest>
    extends ManifestKind<M> {
  const HostedManifestKind();

  /// 本机此刻的清单（host GET 与 client 推送用同一份）。
  Future<M> loadLocal(FushiDatabase db);

  /// host 回给 client 的那份（GET 与 POST 并入后的读回）。默认就是 [loadLocal]；
  /// 需要额外告诉 client「host 这边的事实」的种类覆写（读完标记带 host 库里有哪些书，
  /// [BookFinishMarksManifestKind]）。host 的对象接口与后台报文体两条路径都只从这里取。
  Future<M> loadHostView(FushiDatabase db) => loadLocal(db);

  /// [loadHostView] 除了库内容之外还读了什么，编成可比较的字符串：host 的报文体缓存
  /// 据此发现「库没变、清单却变了」（`hostManifestStamp`）。loader 开始读文件或时钟
  /// 就要在这里报出来。默认只读库。
  String ambientStamp(FushiDatabase db, {required int nowMs}) => '';

  /// 本种类的落地函数写的表（SQL 名）——同步内核的表。全仓只在这里写一次：备份合并的
  /// 门面（app 的 `BackupMergeTarget`）可直写的表与它们不相交（测试守），这些表只经落地
  /// 函数写。
  Set<String> get landingTables;

  /// 并集种类：client 并入 host 那份后，本机清单 [local] 还有没有 host [host] 没有的知识。
  bool hostNeedsPush(M host, M local);
}

/// host 按设备各存一份的清单类种类（[ManifestLiveShape.perDevice]）：清单自带设备 id，
/// 没有设备 id 就认不出哪份是自己的（没有单文件退路）。
sealed class PerDeviceManifestKind<M extends CanonicalJsonManifest>
    extends ManifestKind<M> {
  const PerDeviceManifestKind();

  /// 一份清单属于哪台设备。
  String deviceOf(M manifest);

  @override
  String? get singleFileName => null;

  /// host 的 GET 体：`{"manifests": [...]}`（解码见 [ManifestKindCodec.decodeLiveBody]）。
  Map<String, Object?> perDeviceLiveBody(Iterable<M> manifests) =>
      <String, Object?>{
        _kPerDeviceManifestsKey: <Map<String, dynamic>>[
          for (final M m in manifests) m.toJson(),
        ],
      };
}

/// LWW 清单：并入与应用顺序无关、重放幂等，不需要因果基线；中途失败下轮原样重来。
sealed class LwwManifestKind<M extends CanonicalJsonManifest>
    extends HostedManifestKind<M> {
  const LwwManifestKind();

  /// 把 [remote] 并入本机 DB，返回实际改动数。
  Future<int> apply(FushiDatabase db, M remote);

  /// 并入之后的本机收尾，返回改动数：把并进来的知识对着**本机文件**落到条目上。[apply] 可能
  /// 跑在没有存储根表的后台 isolate 里（host 收 POST，`host_manifest_bodies.dart`），要看文件
  /// 的一步放这里，由 client 与 host 在主进程的 isolate 里、**放开同步状态窄锁之后**调用：文件可能
  /// 在卡住的网络盘上，锁内等它会让 host 的其他同步端点一起排队。所以实现只许异步看文件，落库前
  /// 自己核对判定依据没变过；它不改清单内容（要发布的清单在锁内就定了）。每轮都跑、必须幂等。
  /// 默认没有这一步。
  Future<int> settle(FushiDatabase db) async => 0;

  /// [remote] 是否已包含 [local] 的全部知识。
  bool covers(M remote, M local);

  @override
  bool hostNeedsPush(M host, M local) => !covers(host, local);
}

/// 本机上锁的音乐插件（`MusicSyncScope` 读的锁文件目录，不在库里）。
String _musicPluginLockStamp(FushiDatabase db) =>
    (db.lockedMusicPluginIds().toList()..sort()).join('\n');

/// 标签（`tag_sync.dart`）：书 / 漫画 / 字幕书 / 视频 / 合集 / 游戏六类宿主的标签时钟，
/// 外加作品级私密 / NSFW / 上锁标记与解锁口令摘要。
final class TagsManifestKind extends LwwManifestKind<TagManifest> {
  const TagsManifestKind();

  @override
  SyncKindId get id => SyncKindId.tags;

  @override
  String get fileStem => 'tags';

  @override
  String get liveStageLabel => 'tags live sync';

  @override
  String get cloudStageLabel => 'tags cloud sync';

  @override
  bool isEmpty(TagManifest manifest) =>
      manifest.entries.isEmpty &&
      manifest.tags.isEmpty &&
      manifest.lockCredential == null;

  @override
  Future<TagManifest> loadLocal(FushiDatabase db) => loadLocalTagManifest(db);

  @override
  String ambientStamp(FushiDatabase db, {required int nowMs}) =>
      _musicPluginLockStamp(db);

  @override
  Set<String> get landingTables => const <String>{
    'book_tags',
    'tag_assignments',
    'book_tag_membership_tombstones',
    'media_privacy_flags',
    'media_nsfw_flags',
    'media_locked_flags',
    'media_lock_credentials',
  };

  @override
  Future<int> apply(FushiDatabase db, TagManifest remote) =>
      applyTagManifest(db, remote);

  @override
  bool covers(TagManifest remote, TagManifest local) =>
      tagManifestCovers(remote, local);
}

/// 作品图谱（`media_link_sync.dart`）：手动连接、推断建议、否决墓碑，整行 LWW。
final class MediaLinksManifestKind extends LwwManifestKind<MediaLinkManifest> {
  const MediaLinksManifestKind();

  @override
  SyncKindId get id => SyncKindId.mediaLinks;

  @override
  String get fileStem => 'media-links';

  @override
  String get liveStageLabel => 'media links live sync';

  @override
  String get cloudStageLabel => 'media links cloud sync';

  @override
  bool isEmpty(MediaLinkManifest manifest) => manifest.links.isEmpty;

  @override
  Future<MediaLinkManifest> loadLocal(FushiDatabase db) =>
      loadLocalMediaLinkManifest(db);

  @override
  String ambientStamp(FushiDatabase db, {required int nowMs}) =>
      _musicPluginLockStamp(db);

  @override
  Set<String> get landingTables => const <String>{'media_links'};

  @override
  Future<int> apply(FushiDatabase db, MediaLinkManifest remote) =>
      applyMediaLinkManifest(db, remote);

  @override
  bool covers(MediaLinkManifest remote, MediaLinkManifest local) =>
      mediaLinkManifestCovers(remote, local);
}

/// 书的读完标记（`book_finish_mark_sync.dart`，BUG-5948）：每本书一对（标记，戳），逐书
/// 「严格较新的戳胜」，取消同样收敛。漫画卷、PDF 是同一张表的行，一并覆盖。
final class BookFinishMarksManifestKind
    extends LwwManifestKind<BookFinishMarkManifest> {
  const BookFinishMarksManifestKind();

  @override
  SyncKindId get id => SyncKindId.bookFinishMarks;

  @override
  String get fileStem => 'book-finish-marks';

  @override
  String get liveStageLabel => 'book finish marks live sync';

  @override
  String get cloudStageLabel => 'book finish marks cloud sync';

  @override
  bool isEmpty(BookFinishMarkManifest manifest) => manifest.marks.isEmpty;

  @override
  Future<BookFinishMarkManifest> loadLocal(FushiDatabase db) =>
      loadLocalBookFinishMarkManifest(db);

  /// host 的回包另带库里全部书的 wire 书键（[BookFinishMarkManifest.heldKeys]）：client
  /// 只推 host 落得了地的标记（[bookFinishMarkManifestCovers]）。
  @override
  Future<BookFinishMarkManifest> loadHostView(FushiDatabase db) =>
      loadLocalBookFinishMarkManifest(db, withHeldBooks: true);

  /// 只写 `epub_books` 的读完标记那一对列（经 `landEpubBookCompleted`）。
  @override
  Set<String> get landingTables => const <String>{'epub_books'};

  @override
  Future<int> apply(FushiDatabase db, BookFinishMarkManifest remote) =>
      applyBookFinishMarkManifest(db, remote);

  @override
  bool covers(BookFinishMarkManifest remote, BookFinishMarkManifest local) =>
      bookFinishMarkManifestCovers(remote, local);
}

/// 更新中心通知的已读 / 清除状态（`notice_state_sync.dart`，反馈 Zb7o3jYFLb）：每条通知按
/// 与设备无关的标识带两只只增不减的戳，各取较新的。
final class NoticeStatesManifestKind
    extends LwwManifestKind<NoticeStateManifest> {
  const NoticeStatesManifestKind();

  @override
  SyncKindId get id => SyncKindId.noticeStates;

  @override
  String get fileStem => 'notice-states';

  @override
  String get liveStageLabel => 'notice states live sync';

  @override
  String get cloudStageLabel => 'notice states cloud sync';

  @override
  bool isEmpty(NoticeStateManifest manifest) => manifest.states.isEmpty;

  @override
  Future<NoticeStateManifest> loadLocal(FushiDatabase db) =>
      loadLocalNoticeStateManifest(db);

  /// 过期（`kNoticeStateRetention`）与未来戳的剔除都随时钟变：最多一分钟重算一次。
  @override
  String ambientStamp(FushiDatabase db, {required int nowMs}) =>
      '${nowMs ~/ Duration.millisecondsPerMinute}';

  /// 账本（`notice.*` 维度）与它投影到的更新中心条目。
  @override
  Set<String> get landingTables => const <String>{
    'sync_baselines',
    'update_feed_entries',
  };

  @override
  Future<int> apply(FushiDatabase db, NoticeStateManifest remote) =>
      applyNoticeStateManifest(db, remote);

  @override
  bool covers(NoticeStateManifest remote, NoticeStateManifest local) =>
      noticeStateManifestCovers(remote, local);
}

/// 视频的归档标记（`media/video/video_archive_sync.dart`，拍板台
/// design-video-archive-sync-ask1）：只有用户选了「同步到其他设备」的归档 / 取消归档，逐条
/// 「严格较新的戳胜」。并入只记账；落不落到条目上看本机还有没有原件（[settle]），从不动文件。
final class VideoArchiveMarksManifestKind
    extends LwwManifestKind<VideoArchiveMarkManifest> {
  const VideoArchiveMarksManifestKind();

  @override
  SyncKindId get id => SyncKindId.videoArchiveMarks;

  @override
  String get fileStem => 'video-archive-marks';

  @override
  String get liveStageLabel => 'video archive marks live sync';

  @override
  String get cloudStageLabel => 'video archive marks cloud sync';

  @override
  bool isEmpty(VideoArchiveMarkManifest manifest) => manifest.marks.isEmpty;

  @override
  Future<VideoArchiveMarkManifest> loadLocal(FushiDatabase db) =>
      loadLocalVideoArchiveMarkManifest(db);

  /// 账本是一条设备本地偏好，落地只写 `video_books.archived_at`。
  @override
  Set<String> get landingTables => const <String>{'preferences', 'video_books'};

  @override
  Future<int> apply(FushiDatabase db, VideoArchiveMarkManifest remote) =>
      applyVideoArchiveMarkManifest(db, remote);

  @override
  Future<int> settle(FushiDatabase db) => settleVideoArchiveMarks(db);

  @override
  bool covers(
    VideoArchiveMarkManifest remote,
    VideoArchiveMarkManifest local,
  ) => videoArchiveMarkManifestCovers(remote, local);
}

/// 合集（`collection_sync_engine.dart`）：成员并集 + 移出 / 删除墓碑按因果基线裁决 + 手动序
/// 整合集 LWW。并入要基线，不是 LWW（client 的轮次与 host 的两步合并各自持基线）。
final class CollectionsManifestKind
    extends HostedManifestKind<CollectionManifest> {
  const CollectionsManifestKind();

  @override
  SyncKindId get id => SyncKindId.collections;

  @override
  String get fileStem => 'collections';

  @override
  String get liveStageLabel => 'collections live sync';

  @override
  String get cloudStageLabel => 'collections sync';

  @override
  bool get absorbsLegacySingleFile => true;

  @override
  bool isEmpty(CollectionManifest manifest) => manifest.collections.isEmpty;

  @override
  Future<CollectionManifest> loadLocal(FushiDatabase db) =>
      loadLocalCollectionManifest(db);

  @override
  Set<String> get landingTables => const <String>{
    'media_collections',
    'media_collection_items',
    'collection_member_tombstones',
  };

  /// 合并结果与 host 那份字节不同才推（确定性排序：内容相等 ⇒ 字节相等）。
  @override
  bool hostNeedsPush(CollectionManifest host, CollectionManifest local) =>
      local.canonicalJson() != host.canonicalJson();
}

/// 在线源条目（`online_library_sync.dart`，拍板台 mY5VWg1nD-）：每台设备一份「我从在线源
/// 加进库的条目」，只传条目不传内容。并入要联网收尾（封面），由 app 的应用器做。
final class OnlineLibraryManifestKind
    extends PerDeviceManifestKind<OnlineLibraryManifest> {
  const OnlineLibraryManifestKind();

  @override
  SyncKindId get id => SyncKindId.onlineLibrary;

  @override
  String get fileStem => 'online-library';

  @override
  String get liveStageLabel => 'online library live sync';

  @override
  String get cloudStageLabel => 'online library cloud sync';

  @override
  String deviceOf(OnlineLibraryManifest manifest) => manifest.deviceId;

  @override
  bool isEmpty(OnlineLibraryManifest manifest) => manifest.items.isEmpty;
}

const TagsManifestKind kTagsManifestKind = TagsManifestKind();
const MediaLinksManifestKind kMediaLinksManifestKind = MediaLinksManifestKind();
const CollectionsManifestKind kCollectionsManifestKind =
    CollectionsManifestKind();
const OnlineLibraryManifestKind kOnlineLibraryManifestKind =
    OnlineLibraryManifestKind();
const BookFinishMarksManifestKind kBookFinishMarksManifestKind =
    BookFinishMarksManifestKind();
const NoticeStatesManifestKind kNoticeStatesManifestKind =
    NoticeStatesManifestKind();
const VideoArchiveMarksManifestKind kVideoArchiveMarksManifestKind =
    VideoArchiveMarksManifestKind();

/// 登记表里全部清单类种类（[SyncKind.manifest] 不为空的那些，按表序）。
List<ManifestKind<CanonicalJsonManifest>> get kManifestKinds =>
    <ManifestKind<CanonicalJsonManifest>>[
      for (final SyncKind kind in kSyncKinds)
        if (kind.manifest case final ManifestKind<CanonicalJsonManifest> m) m,
    ];

/// 清单类种类的远端 JSON 解码（形状边界里的解析回调，`parseRemoteJson`）。
extension ManifestKindCodec<M extends CanonicalJsonManifest>
    on ManifestKind<M> {
  /// 解码一份清单（文件箱上的一个文件、并集 host 的 GET 体、client 上报的 POST 体）。
  @remoteJsonParser
  M decode(Object? json) =>
      switch (this) {
            TagsManifestKind() => TagManifest.fromJson(json),
            MediaLinksManifestKind() => MediaLinkManifest.fromJson(json),
            CollectionsManifestKind() => CollectionManifest.fromJson(json),
            OnlineLibraryManifestKind() => OnlineLibraryManifest.fromJson(json),
            BookFinishMarksManifestKind() => BookFinishMarkManifest.fromJson(
              json,
            ),
            NoticeStatesManifestKind() => NoticeStateManifest.fromJson(json),
            VideoArchiveMarksManifestKind() =>
              VideoArchiveMarkManifest.fromJson(json),
          }
          as M;

  /// 解码 host 的 GET 体：并集种类是一份清单；按设备分份的种类是
  /// `{"manifests": [...]}`，单份坏清单只丢那一份（那台设备下次推送时覆盖），不让整轮作废。
  @remoteJsonParser
  List<M> decodeLiveBody(Object? json) {
    switch (liveShape) {
      case ManifestLiveShape.union:
        return <M>[decode(json)];
      case ManifestLiveShape.perDevice:
        final Object? list = json is Map ? json[_kPerDeviceManifestsKey] : null;
        if (list is! List) {
          throw FormatException('$fileStem manifests: bad body');
        }
        final List<M> out = <M>[];
        for (final Object? raw in list) {
          try {
            out.add(decode(raw));
          } on FormatException {
            continue;
          }
        }
        return out;
    }
  }
}
