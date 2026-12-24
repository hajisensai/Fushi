/// 复习库安全重建的编排（拍板 pr5320-ask / pr5320-ask2）：建 → 传到每个启用的位置 → 从每个位置读回来核对 → 切换。
///
/// 内容怎么算、怎么建、怎么切换全在内核（native/fushi_fsrs/src/store/gen4/cmd/collection_rebuild.rs）；这里只管位置：
///
/// 1. **先看能不能做**：每个启用的位置都要打得开，互联主机要声明认得重建库（[SrsRebuildLocation.hostSupportsRebuild]），
///    加密过的位置要有密钥。有一个不行就停在 [SrsRebuildWaiting]，还什么都没写。加不加密以**此刻位置上的**为准
///    （[SrsLibraryRebuild._sealGate]：按平时那套握手读本机这份库在那里的目录，不能只信本机的记忆），读不出、对不上、说不清
///    的一律拦下；上传之前再看一次。
/// 2. **传**：暂存集合绑在自己的系统 uid 上，用平时同一套一轮同步（[srsSync2Round]）传到新命名空间里的新目录。
/// 3. **读回来**：在临时目录里开一份空库，只读那个位置、把整份库重新收一遍，内容摘要要与本机暂存集合相同；做媒体的位置
///    再逐个文件下载下来核对哈希。只相信真的从位置上读回来的字节，不相信「上传成功」。
/// 4. **切换**：全部位置核对过的都是同一份内容、且它还与原库此刻相同，内核才在一个事务里换绑；期间原库又变了就补上再来。
///
/// 切换之前原库照常读写、照常同步，任何一步断网 / 进程没了都只是没切换；再跑一次从已有的暂存集合接着来。切换之后旧库
/// 原样保留（[srsRevertRebuild] 换回）。旧的位置目录一个字节都不动。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart'
    show parseContract, scratchSessionDirectory;
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_media_sync.dart';
import 'package:fushi_engine/srs/srs_rebuild_manifest.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_engine/srs/sync2/srs_ingest_pace.dart';
import 'package:fushi_engine/srs/sync2/srs_kernel_reply.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart';
import 'package:fushi_engine/srs/sync2/srs_location_runner.dart';
import 'package:fushi_engine/srs/sync2/srs_location_siblings.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart';
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart';
import 'package:fushi_engine/sync/local_directory_asset_store.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_engine/srs/srs_kernel_op_policy.dart';
import 'package:fushi_srs/fushi_srs.dart'
    show SrsCore, SrsKernelOp, SrsSync2Result;
import 'package:path/path.dart' as p;

/// 一个启用着的同步位置，连同它的用途。
class SrsRebuildLocation {
  const SrsRebuildLocation({
    required this.id,
    required this.open,
    this.title = '',
    this.sync = true,
    this.media = true,
    this.archive = false,
    this.key,
    this.hostSupportsRebuild,
  });

  /// 用户加的本机文件夹。文件夹不在（U 盘没插）= 离线。
  factory SrsRebuildLocation.folder(
    SrsFolderLocation folder, {
    SrsLocationKey? key,
  }) => SrsRebuildLocation(
    id: folder.locationId,
    title: folder.path,
    sync: folder.sync,
    media: folder.media,
    archive: folder.archive,
    key: key,
    open: () async {
      final Directory d = Directory(folder.path);
      if (!d.existsSync()) {
        throw FileSystemException(
          'storage location not available',
          folder.path,
        );
      }
      return SrsLocationBackend(LocalDirectoryAssetStore(d));
    },
  );

  /// 位置的稳定身份（与平时同步记账用的同一个）。
  final String id;
  final String title;

  /// 打开位置；离线时抛。
  final Future<SrsLocationBackend> Function() open;

  /// 用途：收发操作 / 镜像媒体 / 归档（两样都收、什么都不删）。
  final bool sync;
  final bool media;
  final bool archive;
  final SrsLocationKey? key;

  /// 位置那头是一台互联主机时：它声明认不认得重建库（`/api/capabilities`）。null = 不是互联主机。
  final Future<bool> Function()? hostSupportsRebuild;

  bool get wantsOps => sync || archive;
  bool get wantsMedia => media || archive;
}

/// 一个位置为什么还不行。
enum SrsRebuildBlock {
  /// 打不开 / 传到一半断了：恢复之后接着来。
  offline,

  /// 互联主机的版本不认得重建库：先升级主机。
  hostTooOld,

  /// 位置加密过而本机没有可用的密钥。
  needsKey,

  /// 读回来的与本机的不一样，或位置拒绝了这一轮。
  notVerified,
}

/// 挡住切换的一个位置。
class SrsRebuildBlocked {
  const SrsRebuildBlocked(this.location, this.reason, [this.detail = '']);

  final SrsRebuildLocation location;
  final SrsRebuildBlock reason;

  /// 原始原因（日志与反馈用）。
  final String detail;

  @override
  String toString() => '${location.id}: ${reason.name} $detail';
}

/// 一次 [SrsLibraryRebuild.rebuild] / [SrsLibraryRebuild.receive] 的结果。除 [SrsRebuildSwitched] 外原库都还在用。
sealed class SrsRebuildOutcome {
  const SrsRebuildOutcome();
}

/// 切换完了。
final class SrsRebuildSwitched extends SrsRebuildOutcome {
  const SrsRebuildSwitched(
    this.manifest, {
    required this.retained,
    this.missingMedia = const <String>[],
  });

  final SrsRebuildManifest manifest;

  /// 有卡片引用、可是本机与那个位置的旧目录里都找不到原文，因而没有放进新目录的媒体（文件名，升序）。重建之前就缺；不挡切换，
  /// 但要告诉用户。
  final List<String> missingMedia;

  /// 保留下来的旧集合（[srsRevertRebuild] 用）。
  final String retained;
}

/// 还不能切换：[blocked] 里的位置好了再来一次。
final class SrsRebuildWaiting extends SrsRebuildOutcome {
  const SrsRebuildWaiting(this.blocked);

  final List<SrsRebuildBlocked> blocked;
}

/// 收别的设备重建的库要用户看过才能换：本机原库里有它没有（或不同）的内容，或里面有本机不信任的设备写的东西。确认后把 [code]
/// 带回来（[SrsLibraryRebuild.receive] 的 `reviewed`）；本机独有的内容留在保留的旧库里。
final class SrsRebuildReview extends SrsRebuildOutcome {
  const SrsRebuildReview({
    required this.manifest,
    required this.code,
    required this.missing,
    required this.untrusted,
  });

  /// 看的是哪一份（重建出来的集合）。
  final SrsRebuildManifest manifest;
  String get collection => manifest.collection;

  /// 用户看过的就是这些（内核对这一份、[missing] 的内容、[untrusted] 的摘要）：确认只对它算数，有一样变了就要重新看。
  final String code;

  /// 切换之后只留在旧库里的 `notes` / `edits` / `reviews` / `lookups` / `changed` 各多少条；另有 `returning`（这里拿掉过、
  /// 切换之后会回来的标签与查词）、`rewritten`（一边彻底清除后又写过、两边不同的：都换成清除那一边现在的）。
  final Map<String, int> missing;
  int get returning => missing['returning'] ?? 0;
  int get rewritten => missing['rewritten'] ?? 0;

  /// 签清单的、与里面写过东西的设备里，本机不信任的。
  final List<SrsRebuildAuthor> untrusted;

  /// 本机有没有它缺的（或不同的）。
  bool get losesContent => const <String>[
    'notes',
    'edits',
    'reviews',
    'lookups',
    'changed',
  ].any((String k) => (missing[k] ?? 0) > 0);

  /// 切换会动到内容（不只是作者没确认）。
  bool get changesContent => losesContent || returning > 0 || rewritten > 0;
}

/// 重建库里一个本机不信任的作者。
class SrsRebuildAuthor {
  const SrsRebuildAuthor({required this.name, required this.trust});

  /// 它自报的名字，不可信；没报为空。
  final String name;

  /// `pending` / `rejected` / `unknown`（本机现在的库里没见过这台设备）。
  final String trust;
}

/// 别的设备已经重建过这份库：不再另建一份，该收它的（[SrsLibraryRebuild.receive]）。
final class SrsRebuildFollow extends SrsRebuildOutcome {
  const SrsRebuildFollow(this.manifest);

  final SrsRebuildManifest manifest;
}

/// 原库一直在变，补了几轮都没追上；稍后再来。
final class SrsRebuildBusy extends SrsRebuildOutcome {
  const SrsRebuildBusy();
}

/// 对一个指定的集合（按系统 uid）跑同步命令的 [SrsSync2Host]。不经 [SrsDbStore]：打开一份 store 会往集合里补内置行。
class SrsCollectionHost implements SrsSync2Host {
  SrsCollectionHost({
    required this.core,
    required this.profileUid,
    required this.nowMs,
    this.exclusive,
  });

  final SrsCore core;

  @override
  final String profileUid;
  final int Function() nowMs;

  /// 与同一个库文件上的 [SrsDbStore] 排同一把写锁；null = 独占的临时库。
  final Future<SrsSync2Result> Function(Future<SrsSync2Result> Function() body)?
  exclusive;

  @override
  Future<SrsSync2Result> sync2Command(
    SrsKernelOp op, [
    Map<String, Object?> args = const <String, Object?>{},
    List<Uint8List> blobs = const <Uint8List>[],
  ]) {
    final Map<String, Object?> request = <String, Object?>{
      ...args,
      'profile': profileUid,
    };
    Future<SrsSync2Result> run() => srsCoreSync2(
      core.address,
      core.libraryPath,
      op,
      request,
      blobs,
      lane: op.policy.lane,
    );
    final Future<SrsSync2Result> Function(Future<SrsSync2Result> Function())?
    lock = exclusive;
    return lock == null || op.policy.lockFree ? run() : lock(run);
  }

  /// 收段每个写事务做多少：按实测速度走（跨批留着）。
  final SrsIngestPace _ingestPace = SrsIngestPace();

  Future<Map<String, Object?>> _step(
    SrsKernelOp op, [
    Map<String, Object?> args = const <String, Object?>{},
    List<Uint8List> segments = const <Uint8List>[],
  ]) async {
    // 连排队的时间一起量：有作答插队时下一片只会更小，之后再涨回来。
    final Stopwatch took = Stopwatch()..start();
    final Map<String, Object?> r = (await sync2Command(op, <String, Object?>{
      ...args,
      'now': nowMs(),
    }, segments)).map;
    if (op == SrsKernelOp.ingest) {
      _ingestPace.record(
        spent: srsReply<int?>('ingest.spent', r['spent']) ?? 0,
        took: took.elapsed,
      );
    }
    return r;
  }

  @override
  Future<void> sync2IngestBegin() => sync2Command(SrsKernelOp.ingestBegin);

  @override
  Future<Map<String, Object?>> sync2IngestBatch(
    List<Uint8List> segments, {
    String? keyHex,
    String? location,
  }) => SrsDbStore.srsIngestSliced(
    _step,
    segments,
    pace: _ingestPace,
    keyHex: keyHex,
    location: location,
  );

  @override
  Future<Map<String, Object?>> sync2IngestFinish() =>
      _step(SrsKernelOp.ingestFinish);

  @override
  Future<void> sync2IngestEnd() => sync2Command(SrsKernelOp.ingestEnd);
}

/// 一份保留着的旧集合。
class SrsRetainedLibrary {
  const SrsRetainedLibrary({
    required this.collection,
    required this.dir,
    required this.notes,
    required this.bytes,
    required this.revertable,
    this.pending = 0,
    this.shared = 0,
    this.review,
    this.at,
  });

  final String collection;
  final String dir;

  /// 没删的笔记数。
  final int notes;

  /// 在库文件里大约占多少（几份集合混在一个文件里，按操作数分摊的估算）。
  final int bytes;

  /// 等用户决定的几条：现在的库里已经彻底清除，这一份里却有那次清除没见过的新内容，没有替用户清。换回它之前
  /// 要先确认；换回只换不清，之后见 [SrsRebuildState.pending]。
  final int pending;

  /// [pending] 里已经和仍然有效的笔记认成同一条的几条：清掉也会改到那条笔记，确认之前要说明。
  final int shared;

  /// 给用户看过的就是这 [pending] 条的确认码；没有为 null。
  final String? review;

  /// 能不能换回去；它原来的 profile 已经并进这个 profile 的不行。
  final bool revertable;

  /// 被取代的时刻（毫秒）；没记着为 null。
  final int? at;
}

/// 本机现在的集合与它取代过的那些（发现与清单都从这里派生）。
class SrsRebuildState {
  const SrsRebuildState({
    required this.profile,
    required this.own,
    required this.replaced,
    required this.retained,
    this.stagingUid,
    this.receiving = false,
    this.offer,
    this.pending = 0,
    this.shared = 0,
    this.review,
    this.turnedAway = const <String>{},
    this.leftover = false,
  });

  /// 换过来的这份库里等用户决定的几条：在换下去的那份里彻底清除过，这里却有那次清除没见过的新内容，没有替用户清
  /// （[SrsLibraryRebuild.clearPending] / [srsKeepPending]）。
  final int pending;

  /// [pending] 里已经和仍然有效的笔记认成同一条的几条：清掉也会改到那条笔记，确认之前要说明。
  final int shared;

  /// 给用户看过的就是这 [pending] 条的确认码；没有为 null。
  final String? review;

  final String profile;

  /// 给用户看的就是这一份：写动作只对它做。
  SrsRebuildTarget get target => (profile: profile, collection: own.collection);

  /// 收到一半时在收的那份清单（内核验过签、记下来的）：照它接着收。
  final SrsRebuildManifest? offer;

  /// 用户换回旧库时放弃了的重建库：不再提、不再跟，除非用户自己换过去。
  final Set<String> turnedAway;

  /// 有删到一半的集合（[srsSweepRebuild]）。
  final bool leftover;

  final SrsCollectionRef own;

  /// 本机记着被取代的集合 → 取代它的集合（`collection`）与被取代的那个自己的目录名（`dir`）。
  final Map<String, SrsCollectionRef> replaced;

  /// 保留着的旧集合。
  final List<SrsRetainedLibrary> retained;

  /// 做到一半的暂存集合；[receiving] = 在收别的设备重建的那份。
  final String? stagingUid;
  final bool receiving;

  /// 本机现在这个集合取代的那些；空 = 它不是重建来的。
  List<SrsCollectionRef> get supersedes => <SrsCollectionRef>[
    for (final MapEntry<String, SrsCollectionRef> e in replaced.entries)
      if (e.value.collection == own.collection)
        (collection: e.key, dir: e.value.dir),
  ];

  Map<String, String> get replacedBy => <String, String>{
    for (final MapEntry<String, SrsCollectionRef> e in replaced.entries)
      e.key: e.value.collection,
  };
}

/// 一个写动作（重建 / 跟随 / 换回 / 删除 / 丢掉）是对着哪份库确认的：用户点了之后可能要等同步锁，期间会换配置、换库。执行时与
/// 那一刻的库不是同一份就什么都不做（[SrsRebuildChanged]）。
typedef SrsRebuildTarget = ({String profile, String collection});

SrsRebuildTarget srsRebuildTargetOf(SrsDbStore store) =>
    (profile: store.profileUid, collection: store.sync2Collection ?? '');

/// 库里有 [pending] 条等用户决定的，没带确认码、或看过之后又变了：看过再带着 [review] 来。
class SrsRebuildPending extends SrsRebuildChanged {
  const SrsRebuildPending(this.pending, this.review, {this.shared = 0});

  final int pending;

  /// 见 [SrsRebuildState.shared]。
  final int shared;
  final String review;

  @override
  String toString() =>
      '$pending item(s) of this library were purged in another copy of it but '
      'have newer contents here; '
      '${shared == 0 ? '' : '$shared of them are now the same note as one that is still valid, so clearing changes that note too; '}'
      'show that to the user, then repeat with '
      'review=$review';
}

/// 清掉等用户决定的之前要先同步一轮，没同步成：什么都没清，照旧等着。
class SrsRebuildUnsynced implements Exception {
  const SrsRebuildUnsynced(this.blocked);

  /// 没同步成的位置；空 = 没有启用着的同步位置。
  final List<SrsRebuildBlocked> blocked;

  @override
  String toString() =>
      'nothing was cleared and the items stay pending: the library could not be '
      'synced first (${blocked.isEmpty ? 'no sync location is enabled' : blocked.join('; ')})';
}

/// 请求里点名的（或确认的）那一份不是现在这份：换了配置或库、发现的重建库换了，或看过之后内容 / 作者变了。要重新看过再来。
class SrsRebuildChanged implements Exception {
  const SrsRebuildChanged();

  @override
  String toString() =>
      'the review library is not the one that was reviewed; '
      'look at the status again';
}

/// 要收 / 要核对的清单没有签名（[SrsRebuildManifest.signature]）：不是从位置上读来的那种，证明不了是谁重建的，不收。
class SrsRebuildUnsigned implements Exception {
  const SrsRebuildUnsigned();

  @override
  String toString() => 'the rebuild manifest is not signed';
}

void _requireTarget(SrsDbStore store, SrsRebuildTarget at) {
  if (srsRebuildTargetOf(store) != at) throw const SrsRebuildChanged();
}

/// 读 [store] 的重建状态。
Future<SrsRebuildState> srsRebuildState(SrsDbStore store) async {
  final Map<String, Object?> id = (await store.sync2Command(
    SrsKernelOp.identity,
    <String, Object?>{'now': store.now().$1},
  )).map;
  final SrsCollectionRef own = (
    collection: srsReply<String>('identity.collection', id['collection']),
    dir: srsReply<String>('identity.dir', id['dir']),
  );
  final Map<String, Object?> state = (await store.sync2Command(
    SrsKernelOp.collectionRebuildState,
  )).map;
  return parseContract('collection_rebuild_state', state, (
    Map<String, Object?> s,
  ) {
    List<Map<String, Object?>> rows(String key) => <Map<String, Object?>>[
      for (final Object? r in s[key]! as List<Object?>)
        (r! as Map<Object?, Object?>).cast<String, Object?>(),
    ];
    final Map<Object?, Object?>? staging =
        s['staging'] as Map<Object?, Object?>?;
    final Object? offer = staging?['offer'];
    return SrsRebuildState(
      profile: store.profileUid,
      own: own,
      replaced: <String, SrsCollectionRef>{
        for (final Map<String, Object?> r in rows('superseded'))
          r['collection']! as String: (
            collection:
                (r['by']! as Map<Object?, Object?>)['collection']! as String,
            // 被取代的那个集合自己的目录名（清单要写）。
            dir: r['dir']! as String,
          ),
      },
      retained: <SrsRetainedLibrary>[
        for (final Map<String, Object?> r in rows('retained'))
          SrsRetainedLibrary(
            collection: r['collection']! as String,
            dir: r['dir']! as String,
            notes: r['notes']! as int,
            bytes: r['bytes']! as int,
            revertable: r['revertable']! as bool,
            pending: r['pending']! as int,
            shared: r['shared']! as int,
            review: r['review'] as String?,
            at: r['at'] as int?,
          ),
      ],
      stagingUid: staging?['uid'] as String?,
      receiving: staging?['mode'] == 'receive',
      offer: offer == null ? null : SrsRebuildManifest.fromSigned(offer),
      pending: s['pending']! as int,
      shared: s['shared']! as int,
      review: s['review'] as String?,
      turnedAway: (s['turnedAway']! as List<Object?>).cast<String>().toSet(),
      leftover: s['leftover']! as bool,
    );
  });
}

/// 这个位置上有没有别的设备重建好的、取代了本机现在这份库的（没有为 null）：有就问用户，确认后
/// [SrsLibraryRebuild.receive]。
Future<SrsRebuildManifest?> srsFindRebuild(
  SyncAssetStore location,
  SrsDbStore store,
  SrsRebuildState state,
) async => _pick(
  await srsVerifyRebuilds(store, await srsListRebuilds(location)),
  state,
);

/// 信任的设备签的优先：不信任的那些不能把它们顶掉。
SrsRebuildManifest? _pick(
  List<SrsRebuildManifest> found,
  SrsRebuildState state,
) {
  SrsRebuildManifest? among(Iterable<SrsRebuildManifest> list) =>
      srsPickRebuild(
        <SrsRebuildManifest>[
          for (final SrsRebuildManifest m in list)
            if (!state.turnedAway.contains(m.collection)) m,
        ],
        own: state.own,
        ownReplaced: state.replacedBy,
      );
  return among(found.where((SrsRebuildManifest m) => m.authorTrusted)) ??
      among(found);
}

/// [found] 里签名验得过的，各带上签它的设备本机信不信（内核判）。
Future<List<SrsRebuildManifest>> srsVerifyRebuilds(
  SrsDbStore store,
  List<SrsRebuildManifest> found,
) async {
  final List<SrsRebuildManifest> out = <SrsRebuildManifest>[];
  for (final SrsRebuildManifest m in found) {
    final Map<String, Object?> r = (await store.sync2Command(
      SrsKernelOp.collectionRebuildOffer,
      _signatureArgs(m),
    )).map;
    if (r['valid'] == true) out.add(m.withTrust(r['trust'] == 'trusted'));
  }
  return out;
}

Map<String, Object?> _signatureArgs(SrsRebuildManifest m) {
  final SrsRebuildSignature? s = m.signature;
  if (s == null) throw const SrsRebuildUnsigned();
  return <String, Object?>{'body': s.body, 'key': s.key, 'sig': s.sig};
}

/// 本机现在的库是重建来的就在这个位置上补清单（缺了才写）。每轮同步成功之后由 [SrsDbProfileLinker.publish] 调；不是重建来的
/// 只看一眼目录名、什么都不做。
Future<void> srsPublishOwnRebuild(
  SyncAssetStore location,
  SrsDbStore store, {
  String profileName = '',
}) async {
  if (!srsIsRebuiltDir(store.sync2Dir ?? '')) return;
  final SrsRebuildState state = await srsRebuildState(store);
  // 空的 = 本机是新装的、直接采用了重建库，不知道它取代了谁：清单由切换过去的设备写。
  final List<SrsCollectionRef> supersedes = state.supersedes;
  if (supersedes.isEmpty) return;
  await srsPublishRebuildManifest(
    location,
    state.own.dir,
    () async {
      final Object? device = (await store.sync2DeviceInfo())['name'];
      final Map<Object?, Object?> counts =
          (await _hostOf(
                store,
                store.profileUid,
              ).sync2Command(SrsKernelOp.collectionContent)).map['counts']!
              as Map<Object?, Object?>;
      final String body = jsonEncode(
        SrsRebuildManifest(
          collection: state.own.collection,
          dir: state.own.dir,
          supersedes: supersedes,
          profileName: profileName,
          deviceName: device is String ? device : '',
          notes: counts['notes']! as int,
          reviews: counts['reviews']! as int,
          at: store.now().$1,
        ).toJson(),
      );
      final Map<String, Object?> s = (await store.sync2Command(
        SrsKernelOp.collectionRebuildSign,
        <String, Object?>{'body': body},
      )).map;
      // 签的是内核补全过的正文（每份被取代的集合重建那一刻见过什么）。
      return (
        body: s['body']! as String,
        key: s['key']! as String,
        sig: s['sig']! as String,
      );
    },
    accept: (SrsRebuildManifest have) async {
      final List<SrsRebuildManifest> ok = await srsVerifyRebuilds(
        store,
        <SrsRebuildManifest>[have],
      );
      return ok.isNotEmpty && ok.single.authorTrusted;
    },
  );
}

/// 换回保留着的旧集合 [collection]。重建库随之留在本机（可以再换过去）；之后在重建库里的复习不在旧库里。
/// 放弃的那份重建库不会再被提起（[SrsRebuildState.turnedAway]）。它有等用户决定的（[SrsRetainedLibrary.pending]）时要带着他看过的
/// 那一份的 [reviewed]；没带或又变了 = [SrsRebuildPending]，什么都不改。只换不清（[SrsLibraryRebuild.clearPending]）。
Future<void> srsRevertRebuild(
  SrsDbStore store,
  SrsRebuildTarget at,
  String collection, {
  String? reviewed,
}) async {
  _requireTarget(store, at);
  _requireReviewed(
    (await store.sync2Command(
      SrsKernelOp.collectionRebuildRevert,
      <String, Object?>{
        'collection': collection,
        'reviewed': ?reviewed,
        'now': store.now().$1,
      },
    )).map,
  );
  await srsSweepRebuild(store);
}

/// 接着删丢掉的集合（分批，不挡作答）；没有就什么都不做。
Future<void> srsSweepRebuild(SrsDbStore store) =>
    store.sync2Command(SrsKernelOp.collectionRebuildSweep);

/// 丢掉做到一半的暂存集合。原库不受影响；已经传到位置上的半份没有清单，没有设备会用它。
Future<void> srsAbortRebuild(SrsDbStore store) =>
    store.sync2Command(SrsKernelOp.collectionRebuildAbort);

SrsCollectionHost _hostOf(SrsDbStore store, String uid) => SrsCollectionHost(
  core: store.core,
  profileUid: uid,
  nowMs: () => store.now().$1,
  exclusive: store.runExclusive,
);

/// 用户确认后删掉保留着的旧集合 [collections]（给他看过的那些；有一份已经不在保留里就报错、一份都不删）；返回删了几份。
/// 位置上旧集合的目录不动。
Future<int> srsDiscardRetained(
  SrsDbStore store,
  SrsRebuildTarget at,
  Iterable<String> collections,
) async {
  _requireTarget(store, at);
  final Map<String, Object?> r = (await store.sync2Command(
    SrsKernelOp.collectionRebuildDiscard,
    <String, Object?>{'collections': collections.toList()},
  )).map;
  return parseContract(
    'collection_rebuild_discard',
    r['discarded'],
    (Object? v) => (v! as List<Object?>).length,
  );
}

/// 用户看过（[reviewed] = [SrsRebuildState.review]）、决定留着现在这份库里等他决定的：什么都不清，也不再问；返回几条。
Future<int> srsKeepPending(
  SrsDbStore store,
  SrsRebuildTarget at, {
  required String reviewed,
}) async {
  _requireTarget(store, at);
  return _decidePending(store, 'kept', reviewed: reviewed, keep: true);
}

Future<int> _decidePending(
  SrsDbStore store,
  String answer, {
  String? reviewed,
  bool keep = false,
}) async {
  final Map<String, Object?> r = (await store.sync2Command(
    SrsKernelOp.collectionRebuildClear,
    <String, Object?>{
      'collection': store.sync2Collection,
      'reviewed': ?reviewed,
      if (keep) 'keep': true,
      'now': store.now().$1,
    },
  )).map;
  _requireReviewed(r);
  return r[answer]! as int;
}

/// 内核说要先给用户看：[SrsRebuildPending]。
void _requireReviewed(Map<String, Object?> r) {
  if (r['reason'] == 'review') {
    throw SrsRebuildPending(
      r['pending']! as int,
      r['review']! as String,
      shared: r['shared']! as int,
    );
  }
}

/// 一步进度。[done] / [total]：这一步里做了几个 / 共几个（核对时是段，媒体时是文件）；数不出来时都是 0。
class SrsRebuildProgress {
  const SrsRebuildProgress(
    this.step, {
    this.location,
    this.done = 0,
    this.total = 0,
  });

  final SrsRebuildStep step;
  final SrsRebuildLocation? location;
  final int done;
  final int total;
}

/// 重建的几步，按发生的顺序。
enum SrsRebuildStep { check, build, upload, verify, media, switching }

/// 见文件头。一个对象跑一次；[locations] = 此刻全部启用着的位置（关掉的不算）。
class SrsLibraryRebuild {
  SrsLibraryRebuild({
    required this.store,
    required this.locations,
    this.mediaRoot,
    this.profileName = '',
    this.shouldStop,
    this.onProgress,
    Directory? tempDir,
  }) : _temp = tempDir;

  final SrsDbStore store;
  final List<SrsRebuildLocation> locations;

  /// 清掉现在这份库里等用户决定的（[SrsRebuildState.pending]），返回几条。清掉会同步给别的设备、连它们后来写的一起带走，所以先和全部
  /// 位置同步一轮（没同步成抛 [SrsRebuildUnsynced]，什么都没清），再照同步之后的内容核对 [reviewed]：没带、或同步之后变了就抛
  /// [SrsRebuildPending]，给用户看过再来。
  Future<int> clearPending({String? reviewed}) async {
    final List<SrsRebuildBlocked> blocked = <SrsRebuildBlocked>[];
    bool any = false;
    for (final SrsRebuildLocation l in locations) {
      if (!l.wantsOps) continue;
      any = true;
      try {
        _check(
          await srsRunLocationRound(
            await l.open(),
            store,
            l.id,
            locationKey: l.key,
            archive: l.archive,
            shouldStop: shouldStop,
          ),
          'sync',
        );
      } on Exception catch (e) {
        blocked.add(_blocked(l, e));
      }
    }
    if (!any || blocked.isNotEmpty || (shouldStop?.call() ?? false)) {
      throw SrsRebuildUnsynced(blocked);
    }
    return _decidePending(store, 'cleared', reviewed: reviewed);
  }

  /// 本机媒体目录；null = 本机不管媒体，做媒体的位置只能从它自己的旧目录里搬。
  final Directory? mediaRoot;
  final String profileName;
  final bool Function()? shouldStop;

  /// 进度。
  final void Function(SrsRebuildProgress progress)? onProgress;
  final Directory? _temp;

  /// 原库边用边变时最多补几轮。
  static const int kMaxPasses = 5;

  /// 建的途中多久看一眼进度。
  static const Duration kPollEvery = Duration(milliseconds: 500);

  final Map<SrsRebuildLocation, SrsLocationBackend> _open =
      <SrsRebuildLocation, SrsLocationBackend>{};

  /// 已经从那个位置上读回来核对过的媒体内容。
  final Map<SrsRebuildLocation, Set<String>> _mediaOk =
      <SrsRebuildLocation, Set<String>>{};

  /// 找不到原文、没有放进新目录的媒体名（[SrsRebuildSwitched.missingMedia]），每个位置最近一次核对的结果。
  final Map<SrsRebuildLocation, Set<String>> _mediaMissing =
      <SrsRebuildLocation, Set<String>>{};

  void _report(
    SrsRebuildStep step, [
    SrsRebuildLocation? location,
    int done = 0,
    int total = 0,
  ]) => onProgress?.call(
    SrsRebuildProgress(step, location: location, done: done, total: total),
  );

  /// 建一份、核对、切换。做到一半的接着做；做到一半的是在收别的设备那份，就接着收它。
  Future<SrsRebuildOutcome> rebuild() async {
    final SrsRebuildState state = await srsRebuildState(store);
    if (state.offer case final SrsRebuildManifest m) return receive(m);
    final List<SrsRebuildBlocked> blocked = await _preflight(state);
    if (blocked.isNotEmpty) return SrsRebuildWaiting(blocked);
    final (SrsRebuildManifest?, List<SrsRebuildBlocked>) other =
        await _othersRebuild(state);
    if (other.$2.isNotEmpty) return SrsRebuildWaiting(other.$2);
    if (other.$1 != null) return SrsRebuildFollow(other.$1!);
    return _run(state, stage: _begin);
  }

  /// 建 / 补暂存集合；原库一直在变、几轮都没追上为 null。期间作答照常（内核不占着写锁）；第一次建要一会儿，建了多少从状态里读。
  Future<String?> _begin() async {
    bool done = false;
    Future<void> watch() async {
      while (!done) {
        await Future<void>.delayed(kPollEvery);
        if (done) return;
        final Object? staging = (await store.sync2Command(
          SrsKernelOp.collectionRebuildState,
        )).map['staging'];
        if (done || staging is! Map) continue;
        final (Object? n, Object? of) = (staging['done'], staging['total']);
        if (n is int && of is int && of > 0) {
          _report(SrsRebuildStep.build, null, min(n, of), of);
        }
      }
    }

    // 只是进度：读不到就不报。
    final Future<void> watching = onProgress == null
        ? Future<void>.value()
        : watch().catchError((Object _) {});
    try {
      return (await store.sync2Command(
            SrsKernelOp.collectionRebuildBegin,
            <String, Object?>{'now': store.now().$1},
          )).map['uid']
          as String?;
    } finally {
      done = true;
      await watching;
    }
  }

  /// 收 [manifest] 那一份、核对、切换。[reviewed] = 用户看过并确认了的 [SrsRebuildReview.code]；要看而没带、或对不上就停在
  /// [SrsRebuildReview]。
  Future<SrsRebuildOutcome> receive(
    SrsRebuildManifest manifest, {
    String? reviewed,
  }) async {
    final SrsRebuildState state = await srsRebuildState(store);
    final List<SrsRebuildBlocked> blocked = await _preflight(state);
    if (blocked.isNotEmpty) return SrsRebuildWaiting(blocked);
    return _run(
      state,
      receiving: manifest,
      reviewed: reviewed,
      stage: () async =>
          (await store.sync2Command(
                SrsKernelOp.collectionRebuildReceive,
                <String, Object?>{
                  'now': store.now().$1,
                  ..._signatureArgs(manifest),
                },
              )).map['uid']!
              as String,
    );
  }

  Future<List<SrsRebuildBlocked>> _preflight(SrsRebuildState state) async {
    final List<SrsRebuildBlocked> out = <SrsRebuildBlocked>[];
    for (final SrsRebuildLocation l in locations) {
      if (!l.wantsOps && !l.wantsMedia) continue;
      _report(SrsRebuildStep.check, l);
      try {
        _open[l] = await l.open();
        final Future<bool> Function()? host = l.hostSupportsRebuild;
        if (host != null && !await host()) {
          out.add(SrsRebuildBlocked(l, SrsRebuildBlock.hostTooOld));
          continue;
        }
        await _sealGate(l, state.own, probe: true);
      } on Exception catch (e) {
        out.add(_blocked(l, e));
      }
    }
    return out;
  }

  /// 往 [l] 的新目录写之前必须过的一关：新目录里还没有 `kdf`，照明文写就等于把加密位置上的内容明着再放一份，所以先弄清楚
  /// 这个位置**此刻**加不加密。过不了抛 [_NotVerified]，什么都没写。
  ///
  /// - 本机这份库（[own]）在位置上有目录：按平时一轮同步的握手读它（[srsSync4LocationRoot]，只读视图），钥匙不对 / 缺、
  ///   `kdf` 不见了、本机记得加密过、meta 读不出、要更新的版本……都不过。看到的加密事实由握手记进本机（[srsNoteLocationSealed]）。
  ///   只有旧根、还没有新根的也不过：先照常同步一次。没有密钥时再看各设备最新的一个段是不是密封的（`kdf` 可能被旧版本整份重写
  ///   丢了，[probe]）。
  /// - 没有目录（刚加的位置）：没有密钥就看本机记忆，再看这里别的集合有没有加密的——有就说明用户在这个位置上用着加密，
  ///   不能替他放一份明文。
  Future<void> _sealGate(
    SrsRebuildLocation l,
    SrsCollectionRef own, {
    bool probe = false,
  }) async {
    final SrsLocationBackend backend = _open[l]!;
    final String ns = await backend.store.ensureNamespace(
      srsNamespaceOfDir(own.dir),
    );
    bool present = false;
    for (final AssetEntry e in await backend.store.listChildren(ns)) {
      if (!e.isFolder || e.name != own.dir) continue;
      present = present || (await backend.store.listChildren(e.id)).isNotEmpty;
    }
    if (present) {
      final SrsLocationStore v4 = backend.location(own.dir, folder: kSrs4Root);
      if (await v4.get('meta.json') == null) {
        throw const _NotVerified(
          'the current library at this location cannot be read; '
          'sync it once first',
        );
      }
      final SrsSync2Report report = SrsSync2Report();
      final SrsLocationRoot? root = await _root(
        backend,
        own.dir,
        _hostOf(store, store.profileUid),
        l,
        l.key,
        report,
        wrap: _ReadOnlyLocation.new,
      );
      if (root == null) _check(report, 'handshake');
      if (root == null) throw const _NotVerified('handshake refused');
      if (root.keyHex != null || !probe) return;
      final ({SrsRootSeal seal, SrsKdf? kdf, String what}) r =
          await srsRootSeal(v4);
      switch (r.seal) {
        case SrsRootSeal.plain:
          return;
        case SrsRootSeal.unknown:
          throw _NotVerified('${r.what} cannot be read');
        case SrsRootSeal.sealed:
          // 记住：之后平时的同步也不当明文。
          await srsNoteLocationSealed(
            store,
            l.id,
            nowMs: store.now().$1,
            seen: true,
          );
          throw const _NotVerified(
            'sealed segments at this location',
            SrsRebuildBlock.needsKey,
          );
      }
    }
    if (l.key != null) return;
    if ((await srsLocationSealed(store, l.id)).sealed) {
      throw const _NotVerified('sealed', SrsRebuildBlock.needsKey);
    }
    final ({bool sealed, SrsKdf? kdf, String? unreadable}) others =
        await srsSiblingSeal(backend.store);
    if (others.sealed) {
      throw const _NotVerified(
        'another library at this location is encrypted',
        SrsRebuildBlock.needsKey,
      );
    }
    if (others.unreadable != null) {
      throw _NotVerified('${others.unreadable} is unreadable');
    }
  }

  /// 任何一个位置上有别的设备已经重建好的。
  Future<(SrsRebuildManifest?, List<SrsRebuildBlocked>)> _othersRebuild(
    SrsRebuildState state,
  ) async {
    final List<SrsRebuildManifest> found = <SrsRebuildManifest>[];
    final List<SrsRebuildBlocked> blocked = <SrsRebuildBlocked>[];
    for (final MapEntry<SrsRebuildLocation, SrsLocationBackend> e
        in _open.entries) {
      try {
        found.addAll(await srsListRebuilds(e.value.store));
      } on Exception catch (err) {
        blocked.add(_blocked(e.key, err));
      }
    }
    // 只认信任的设备签的：别的不能拦着本机重建自己的库。
    final SrsRebuildManifest? m = _pick(
      await srsVerifyRebuilds(store, found),
      state,
    );
    return (m != null && m.authorTrusted ? m : null, blocked);
  }

  Future<SrsRebuildOutcome> _run(
    SrsRebuildState before, {
    required Future<String?> Function() stage,
    SrsRebuildManifest? receiving,
    String? reviewed,
  }) async {
    // 位置 → 从它读回来核对过的内容摘要。
    final Map<SrsRebuildLocation, String> verified =
        <SrsRebuildLocation, String>{};
    for (int pass = 0; pass < kMaxPasses; pass++) {
      _report(SrsRebuildStep.build);
      final String? uid = await stage();
      if (uid == null) return const SrsRebuildBusy();
      final SrsCollectionHost staged = _hostOf(store, uid);
      final String want = await _digest(staged);
      final List<SrsRebuildLocation> todo = <SrsRebuildLocation>[
        for (final SrsRebuildLocation l in _open.keys)
          if (verified[l] != want) l,
      ];
      if (todo.isEmpty) {
        if (receiving != null &&
            receiving.notes > 0 &&
            (await _counts(staged))['notes'] == 0) {
          // 清单说里面有笔记、收下来却是空的：段还没在位置上露面（最终一致的网盘），不能拿空库换。
          return SrsRebuildWaiting(<SrsRebuildBlocked>[
            for (final SrsRebuildLocation l in _open.keys)
              SrsRebuildBlocked(
                l,
                SrsRebuildBlock.notVerified,
                'the rebuilt library has not arrived yet',
              ),
          ]);
        }
        final SrsRebuildOutcome? done = await _switch(
          want,
          before,
          receiving: receiving,
          reviewed: reviewed,
        );
        if (done != null) return done;
        continue;
      }
      final List<SrsRebuildBlocked> blocked = <SrsRebuildBlocked>[];
      for (final SrsRebuildLocation l in todo) {
        if (shouldStop?.call() ?? false) return const SrsRebuildBusy();
        try {
          verified[l] = await _publishAndVerify(
            l,
            staged,
            before.own,
            trustPresentMedia: receiving != null,
          );
        } on Exception catch (e) {
          blocked.add(_blocked(l, e));
        }
      }
      if (blocked.isNotEmpty) return SrsRebuildWaiting(blocked);
    }
    return const SrsRebuildBusy();
  }

  /// 换绑；内容又变了（要再补一轮）为 null。
  Future<SrsRebuildOutcome?> _switch(
    String digest,
    SrsRebuildState before, {
    required SrsRebuildManifest? receiving,
    required String? reviewed,
  }) async {
    if (receiving == null) {
      // 传与核对可能花了很久：换之前再看一眼有没有别的设备先换完了。
      final (SrsRebuildManifest?, List<SrsRebuildBlocked>) other =
          await _othersRebuild(before);
      if (other.$2.isNotEmpty) return SrsRebuildWaiting(other.$2);
      if (other.$1 != null) return SrsRebuildFollow(other.$1!);
    }
    _report(SrsRebuildStep.switching);
    // 核对在读快照上算（大库要十几秒，不挡作答），给的 token 只在两份库都没再变时有效；换绑本身是一瞬间。
    final Map<String, Object?> args = <String, Object?>{
      'verified': digest,
      'reviewed': ?reviewed,
    };
    Map<String, Object?> r = (await store.sync2Command(
      SrsKernelOp.collectionRebuildCheck,
      args,
    )).map;
    if (r['token'] case final String token) {
      r = (await store.sync2Command(
        SrsKernelOp.collectionRebuildSwitch,
        <String, Object?>{...args, 'token': token, 'now': store.now().$1},
      )).map;
    }
    if (r['switched'] != true) {
      if (r['reason'] != 'review') return null;
      return SrsRebuildReview(
        manifest: receiving!,
        code: r['review']! as String,
        missing: (r['missing']! as Map<Object?, Object?>).cast<String, int>(),
        untrusted: <SrsRebuildAuthor>[
          // 没有名字的也要列出来：这是「里面有不信任的设备写的内容」的提示，不能漏。
          for (final Object? a in r['untrusted']! as List<Object?>)
            if (a case {'trust': final String trust})
              SrsRebuildAuthor(name: srsRebuildText(a['name']), trust: trust),
        ],
      );
    }
    final SrsRebuildState now = await srsRebuildState(store);
    SrsRebuildManifest manifest = SrsRebuildManifest(
      collection: now.own.collection,
      dir: now.own.dir,
      supersedes: now.supersedes,
      profileName: profileName,
    );
    for (final SrsLocationBackend b in _open.values) {
      try {
        await srsPublishOwnRebuild(b.store, store, profileName: profileName);
      } on Exception {
        // 已经切换了；清单从持久状态派生，下一轮同步成功后补（文件头）。
      }
    }
    if (receiving != null) manifest = receiving;
    return SrsRebuildSwitched(
      manifest,
      retained: r['retained']! as String,
      missingMedia: <String>{
        for (final Set<String> names in _mediaMissing.values) ...names,
      }.toList()..sort(),
    );
  }

  Future<Map<String, Object?>> _counts(SrsSync2Host host) async =>
      srsReply<Map<Object?, Object?>>(
        'collection_content.counts',
        (await host.sync2Command(SrsKernelOp.collectionContent)).map['counts'],
      ).cast<String, Object?>();

  Future<String> _digest(SrsSync2Host host) async => srsReply<String>(
    'collection_content.digest',
    (await host.sync2Command(SrsKernelOp.collectionContent)).map['digest'],
  );

  /// 把暂存集合传到 [l] 并按它的用途读回来核对；返回核对过的内容摘要。
  Future<String> _publishAndVerify(
    SrsRebuildLocation l,
    SrsCollectionHost staged,
    SrsCollectionRef own, {
    required bool trustPresentMedia,
  }) async {
    final SrsLocationBackend backend = _open[l]!;
    final Map<String, Object?> identity = (await staged.sync2Command(
      SrsKernelOp.identity,
      <String, Object?>{'now': staged.nowMs()},
    )).map;
    final String dir = srsReply<String>('identity.dir', identity['dir']);
    // 上一个位置可能传了很久：这期间别的设备可能给这里开了加密。
    await _sealGate(l, own);
    final SrsLocationKey? given = l.key;
    // 新目录还没有 meta：开加密的参数照这个位置原来的写；已经有的只核对、不改。
    final bool fresh =
        given != null &&
        await backend.location(dir, folder: kSrs4Root).get('meta.json') == null;
    final SrsLocationKey? key = !fresh
        ? given
        : SrsLocationKey(
            keyHex: given.keyHex,
            kdf: given.kdf,
            pendingEnable: true,
          );
    _report(SrsRebuildStep.upload, l);
    final SrsSync2Report report;
    String? media;
    if (l.wantsOps) {
      report = await srsSync2Round(
        host: staged,
        location: backend.location(dir, folder: kSrs4Root),
        oldRoot: backend.location(dir),
        protocol1Root: backend.location(dir, folder: kSrsSync2V1Folder),
        locationId: l.id,
        nowMs: staged.nowMs,
        key: key,
        archive: l.archive,
        shouldStop: shouldStop,
      );
      media = report.mediaRoot;
      _check(report, 'upload');
    } else {
      report = SrsSync2Report();
      media = (await _root(backend, dir, staged, l, key, report))?.media;
      _check(report, 'handshake');
    }
    final Map<String, Object?> now = (await staged.sync2Command(
      SrsKernelOp.collectionContent,
      <String, Object?>{'media': true, 'trust': true},
    )).map;
    final String digest = srsReply<String>(
      'collection_content.digest',
      now['digest'],
    );
    if (l.wantsOps) {
      _report(SrsRebuildStep.verify, l);
      final String read = await _readBack(
        backend,
        dir,
        l,
        key,
        srsReply<String>('identity.collection', identity['collection']),
        srsReply<List<Object?>>('collection_content.trust', now['trust']),
      );
      if (read != digest) {
        throw const _NotVerified('what was read back is not the same library');
      }
    }
    if (l.wantsMedia) {
      _report(SrsRebuildStep.media, l);
      final String? keyHex = report.encrypted ? key!.keyHex : null;
      await _publishMedia(
        l,
        <(String, String)>[
          for (final Object? m in srsReply<List<Object?>>(
            'collection_content.media',
            now['media'],
          ))
            if (m case [final String name, final String sha]) (name, sha),
        ],
        to: backend.location(dir, folder: media ?? kSrs4Root),
        cipher: keyHex == null ? null : SrsMediaCipher(staged, keyHex),
        oldDir: own.dir,
        trustPresent: trustPresentMedia,
      );
    }
    return digest;
  }

  void _check(SrsSync2Report r, String what) {
    if (r.needsUpgrade) throw const _NotVerified(kSrsSyncNeedsUpgrade);
    if (r.error != null) {
      throw _NotVerified('$what: ${r.error}', switch (r.error) {
        kSrsSync2NeedsKey ||
        kSrsSync2WrongKey ||
        kSrsSync2EncryptionMissing ||
        kSrsSync2BadKdf => SrsRebuildBlock.needsKey,
        _ => SrsRebuildBlock.notVerified,
      });
    }
    if (r.missing > 0 || r.pending > 0 || r.errors.isNotEmpty) {
      throw _NotVerified(
        '$what: incomplete (${r.missing} missing, ${r.pending} waiting'
        '${r.errors.isEmpty ? '' : ', ${r.errors.first}'})',
      );
    }
  }

  Future<SrsLocationRoot?> _root(
    SrsLocationBackend backend,
    String dir,
    SrsSync2Host host,
    SrsRebuildLocation l,
    SrsLocationKey? key,
    SrsSync2Report report, {
    SrsLocationStore Function(SrsLocationStore)? wrap,
  }) async {
    final SrsLocationStore Function(SrsLocationStore) w =
        wrap ?? (SrsLocationStore s) => s;
    return srsSync4LocationRoot(
      host: host,
      location: w(backend.location(dir, folder: kSrs4Root)),
      oldRoot: w(backend.location(dir)),
      protocol1Root: w(backend.location(dir, folder: kSrsSync2V1Folder)),
      locationId: l.id,
      nowMs: () => store.now().$1,
      key: key,
      collection: (await host.sync2Command(
        SrsKernelOp.identity,
        <String, Object?>{'now': store.now().$1},
      )).map['collection'],
      report: report,
    );
  }

  /// 在一份空的临时库里把位置上的集合整份收一遍，返回它的内容摘要。什么都不写回位置（[_ReadOnlyLocation]）。
  Future<String> _readBack(
    SrsLocationBackend backend,
    String dir,
    SrsRebuildLocation l,
    SrsLocationKey? key,
    String collection,
    List<Object?> trust,
  ) async {
    const String uid = '00000000-0000-7000-8000-000000000001';
    return _scratch('fushi_srs_readback_', (Directory d) async {
      final SrsStorage storage = await SrsStorage.open(directory: d.path);
      try {
        final SrsCollectionHost host = SrsCollectionHost(
          core: storage.core,
          profileUid: uid,
          nowMs: () => store.now().$1,
        );
        // 信任照暂存集合的：不信任的设备的删除与清除扣着，读回来的才比得上。
        await host
            .sync2Command(SrsKernelOp.collectionRebuildProbe, <String, Object?>{
              'collection': collection,
              'dir': dir,
              'trust': trust,
              'now': store.now().$1,
            });
        final SrsSync2Report report = SrsSync2Report();
        final SrsLocationRoot? root = await _root(
          backend,
          dir,
          host,
          l,
          key,
          report,
          wrap: _ReadOnlyLocation.new,
        );
        if (root != null) {
          await srsSync2Pull(
            host: host,
            location: _ReadOnlyLocation(
              backend.location(dir, folder: kSrs4Root),
            ),
            progressId: l.id,
            keyHex: root.keyHex,
            report: report,
            nowMs: () => store.now().$1,
            loc: root.loc,
            shouldStop: shouldStop,
            onFetchProgress: (int done, int total) =>
                _report(SrsRebuildStep.verify, l, done, total),
          );
        }
        _check(report, 'read back');
        return await _digest(host);
      } finally {
        await storage.close();
      }
    });
  }

  Future<T> _scratch<T>(
    String prefix,
    Future<T> Function(Directory) body,
  ) async {
    final Directory d = await (_temp ?? scratchSessionDirectory()).createTemp(
      prefix,
    );
    try {
      return await body(d);
    } finally {
      try {
        await d.delete(recursive: true);
      } on FileSystemException {
        // 句柄晚释放（Windows）：会话临时目录，留给系统清理。
      }
    }
  }

  /// 把 [items] 逐个放到新目录 [to] 并下载回来核对哈希。[trustPresent]：已经在那里的只看在不在（收别人重建的库：放它的
  /// 那台设备切换之前已经逐个核对过）。原文哪里都没有的（重建之前就缺）跳过，不挡切换：原库同样缺它；
  /// 记进 [_mediaMissing]，切换之后报给用户。
  Future<void> _publishMedia(
    SrsRebuildLocation l,
    List<(String, String)> items, {
    required SrsLocationStore to,
    required SrsMediaCipher? cipher,
    required String oldDir,
    required bool trustPresent,
  }) async {
    final Set<String> ok = _mediaOk.putIfAbsent(l, () => <String>{});
    final Map<String, String> todo = <String, String>{
      for (final (String name, String sha) in items)
        if (!ok.contains(sha)) sha: name,
    };
    final Set<String> missing = _mediaMissing[l] = <String>{};
    if (todo.isEmpty) return;
    final String folder = cipher?.folder ?? kSrsMediaFolder;
    final Set<String> present = <String>{};
    for (final SrsLocationEntry d in await to.list(folder)) {
      if (!d.isFolder || d.name.length != 2) continue;
      for (final SrsLocationEntry f in await to.list('$folder/${d.name}')) {
        if (!f.isFolder) present.add(f.name);
      }
    }
    await _scratch('fushi_srs_rebuild_media_', (Directory tmp) async {
      int done = 0;
      for (final MapEntry<String, String> e in todo.entries) {
        _report(SrsRebuildStep.media, l, done++, todo.length);
        if (shouldStop?.call() ?? false) throw const _NotVerified('stopped');
        final String sha = e.key;
        final String path = srsMediaContentPath(folder, sha);
        if (present.contains(sha)) {
          if (trustPresent || await _mediaReads(to, path, sha, cipher, tmp)) {
            ok.add(sha);
            continue;
          }
        }
        final File? sealed = await _original(
          l,
          e.value,
          sha,
          path,
          cipher,
          oldDir,
          tmp,
        );
        if (sealed == null) {
          missing.add(e.value);
          continue;
        }
        await srsLocationPutFile(to, path, sealed);
        if (!await _mediaReads(to, path, sha, cipher, tmp)) {
          throw _NotVerified('media ${e.value} reads back differently');
        }
        ok.add(sha);
      }
    });
  }

  /// 位置上 [path] 的内容解开之后是不是 [sha]。
  Future<bool> _mediaReads(
    SrsLocationStore from,
    String path,
    String sha,
    SrsMediaCipher? cipher,
    Directory tmp,
  ) async {
    final File got = _file(tmp);
    if (!await srsLocationGetFile(from, path, got)) return false;
    if (cipher == null) return await srsMediaSha256File(got) == sha;
    return (await cipher.openFile(sha, got, _file(tmp))).sha256 == sha;
  }

  /// 内容 [sha] 的原文（已按 [cipher] 封好、可以直接传）：先看本机媒体目录，再看这个位置上原来那个集合的目录。
  Future<File?> _original(
    SrsRebuildLocation l,
    String name,
    String sha,
    String path,
    SrsMediaCipher? cipher,
    String oldDir,
    Directory tmp,
  ) async {
    final Directory? root = mediaRoot;
    if (root != null && srsIsBareMediaName(name)) {
      final File local = File(p.join(root.path, name));
      if (await local.exists()) {
        final File out = _file(tmp);
        final String got;
        if (cipher == null) {
          await local.copy(out.path);
          got = await srsMediaSha256File(out);
        } else {
          got = await cipher.sealFile(sha, local, out);
        }
        if (got == sha) return out;
      }
    }
    final SrsLocationBackend backend = _open[l]!;
    for (final String folder in <String>[kSrs4Root, kSrsSync2Folder]) {
      final SrsLocationStore old = backend.location(oldDir, folder: folder);
      final File out = _file(tmp);
      if (await _mediaReads(old, path, sha, cipher, tmp) &&
          await srsLocationGetFile(old, path, out)) {
        return out;
      }
    }
    return null;
  }

  final Random _rand = Random();
  File _file(Directory tmp) => File(
    p.join(
      tmp.path,
      '${DateTime.now().microsecondsSinceEpoch}_${_rand.nextInt(1 << 30)}',
    ),
  );
}

/// 位置上读回来的与本机的对不上 / 位置拒绝了 / 说不清加不加密：不是「离线」。
class _NotVerified implements Exception {
  const _NotVerified(this.message, [this.reason = SrsRebuildBlock.notVerified]);

  final String message;
  final SrsRebuildBlock reason;

  @override
  String toString() => message;
}

/// 位置 [l] 上做到一半抛出来的 [e] → 挡住切换的原因。位置上的东西读得到、内容却是坏的（[FormatException]）不是「离线」：等它自己
/// 恢复没有用，照「对不上」报出来。
SrsRebuildBlocked _blocked(SrsRebuildLocation l, Exception e) => switch (e) {
  _NotVerified() => SrsRebuildBlocked(l, e.reason, e.message),
  FormatException() => SrsRebuildBlocked(
    l,
    SrsRebuildBlock.notVerified,
    e.message,
  ),
  _ => SrsRebuildBlocked(l, SrsRebuildBlock.offline, '$e'),
};

/// 只读视图：写进来的留在内存里（握手要写的围栏 / loc 标记），一个字节都不落到位置上。
class _ReadOnlyLocation implements SrsLocationStore {
  _ReadOnlyLocation(this._inner);

  final SrsLocationStore _inner;
  final SrsMemoryLocationStore _written = SrsMemoryLocationStore();

  @override
  Future<List<SrsLocationEntry>> list(String dir) async {
    final List<SrsLocationEntry> real = await _inner.list(dir);
    final Set<String> names = <String>{
      for (final SrsLocationEntry e in real) e.name,
    };
    return <SrsLocationEntry>[
      ...real,
      for (final SrsLocationEntry e in await _written.list(dir))
        if (!names.contains(e.name)) e,
    ];
  }

  @override
  Future<Uint8List?> get(String path) async =>
      await _written.get(path) ?? await _inner.get(path);

  @override
  Future<bool> exists(String path) async =>
      await _written.exists(path) || await _inner.exists(path);

  @override
  Future<void> put(String path, Uint8List bytes) => _written.put(path, bytes);

  @override
  Future<void> putNew(String path, Uint8List bytes) =>
      _written.putNew(path, bytes);

  @override
  Future<void> delete(String path) => _written.delete(path);
}
