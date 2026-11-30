import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fushi_engine/media/manga/manga_chapter_storage.dart'
    show mangaChapterDigest;
import 'package:fushi_engine/media/collections/collection_season_groups.dart'
    show collectionGroupKeyForFilename, isValidCollectionSectionKey;
import 'package:fushi_engine/media/video/bluray/bluray_remote_title.dart';
import 'package:fushi_engine/media/video/dandanplay_file_key.dart'
    show DandanplayFileKey;
import 'package:fushi_engine/models/local_audio_content_id.dart';
import 'package:fushi_engine/media/video/stream_video_sync.dart';
import 'package:fushi_engine/media/video/video_sidecar.dart'
    show SidecarAudioTrackFile;
import 'package:fushi_engine/sync/aggregate_snapshot.dart';
import 'package:fushi_engine/sync/collection_manifest.dart';
import 'package:fushi_engine/sync/media_link_sync.dart';
import 'package:fushi_engine/sync/tag_sync.dart';
import 'package:fushi_engine/media/video/metadata/video_metadata_models.dart'
    show VideoMetadataWork;
import 'package:fushi_engine/media/video/metadata/video_metadata_provider.dart'
    show VideoMetadataLookup;
import 'package:fushi_engine/sync/video_metadata_manifest.dart';
import 'package:fushi_core/fushi_core.dart';
export 'package:fushi_core/fushi_core.dart'
    show
        PositionPrefKeys,
        audiobookPositionPrefKeys,
        videoRemotePositionPrefKeys;
import 'package:path/path.dart' as p;

// ── 术语约定（命名统一轮审计词表）────────────────────────────────────────────
//
// 本文件（及互联域）的角色词汇统一如下，doc 注释里的「host …」均按此读：
// * **peer / 对端**：已配对的另一台设备（对称概念，不指角色）。
// * **host**：一次交互里**提供库**的角色（开着内嵌 server、被拉取清单/内容的一侧）。
// * **client**：一次交互里消费库的角色（拉清单、下载、上报进度的一侧）。
// * **Remote\***：从消费端视角描述「对端数据」的 wire DTO——类名的 Remote 指
//   「对端（通常是 host 角色）的条目」，`RemoteBookInfo` = 对端 host 书库里的一本书。
//   host 端 materialize 自己的库为同一 DTO 下发，client 端 fromJson 消费。

// ── 书籍 push 的元数据 header（BUG-1503）────────────────────────────────────
//
// `PUT /api/library/books/<title>` 的 body 是**裸 .epub 字节流**（无 multipart、
// 无 sidecar、无 query），所以随行元数据只能走自定义 header——沿用视频推送
// [kVideoTitleHeader] 的既有先例。两侧共用这两个常量，避免字面量各写一份漂开。
//
// ⚠️ header 值只收 ASCII：写侧必须 `Uri.encodeComponent`，读侧 `Uri.decodeComponent`
// （日文书名直接塞进 header 会抛）。additive：没改过名就不发，旧 host 对未知 header
// 静默忽略，旧 client 不发 → 新 host 读到 null，两个方向都零破坏。

/// 本机用户给这本书改的显示名（`Uri.encodeComponent` 编码）。
const String kBookDisplayTitleHeader = 'X-Fushi-Book-Display-Title';

/// [kBookDisplayTitleHeader] 的 LWW 毫秒戳（十进制 ASCII）。缺失 = 0 =「时刻未知」，
/// 收下的一方按 LWW 平局处理（保留本机），见 `FushiDatabase.setPrefIfNewer`。
const String kBookDisplayTitleAtHeader = 'X-Fushi-Book-Display-Title-At';

// ── 推送方条目的存在起始时刻（反馈 Et3pmRzo0k）──────────────────────────────

/// 书 / 有声书 / 视频 push 时，推送方本机**开始拥有**这条的时刻（毫秒十进制 ASCII，
/// 取 `localAddedAt`）。host 拿它与自己的同步删除墓碑比（[PeerPushDeletionGate]）：
/// 晚于删除 = 删后重新加入，放行并清墓碑；早于或缺失 = 推送方手里是删除前的旧副本，
/// 409 拒收、墓碑保留。新 header，无改名前旧名；旧 client 不发 = 时刻未知 = 按「管得
/// 着」处理（与删除确认候选的 null 语义一致）。
const String kPeerPushPresentSinceHeader = 'X-Fushi-Present-Since';

// ── 视频 / 字幕 push 的元数据 header ─────────────────────────────────────────

/// `PUT /api/library/videos/<id>` 的视频标题（`Uri.encodeComponent` 编码）。
const String kVideoTitleHeader = 'X-Fushi-Video-Title';

/// `PUT /api/library/videos/<id>` 的原始文件名（`Uri.encodeComponent` 编码）。
const String kVideoFilenameHeader = 'X-Fushi-Video-Filename';

/// `PUT /api/library/videos/<id>/subtitle` 的字幕后缀（`.srt` / `.ja.srt` …）。
/// 同名也用作「设为默认字幕」上传的**响应头**：host 回报实际落盘后缀（BUG-2728）。
const String kSubtitleSuffixHeader = 'X-Fushi-Subtitle-Suffix';

/// `PUT /api/library/videos/<id>/subtitle` 带 `1` = 设为这一集的默认字幕（BUG-2728）。
const String kSubtitleDefaultHeader = 'X-Fushi-Subtitle-Default';

/// `GET /api/library/videos/<id>/subtitle?sidecar=<文件名>`：按文件名下载这一集的
/// 某一条外挂字幕（[RemoteVideoSidecarSubtitle.fileName]，反馈 -CaVsioFhG）。host 只
/// 在它自己枚举出的 sidecar 里按 basename **精确**匹配，绝不把参数拼成路径。老 host
/// 不认这个参数、会回默认字幕——所以 client 只对 `/streamurl` 下发了
/// `sidecarSubtitles` 的 host 发它。
const String kVideoSidecarSubtitleQueryParam = 'sidecar';

/// `/api/host/info` 的能力位：host 会在 `/streamurl` 列出这一集的全部外挂字幕、
/// 并接受 [kVideoSidecarSubtitleQueryParam]（[VideoSidecarSubtitleListHost]）。
const String kVideoSidecarSubtitlesCapability = 'videoSidecarSubtitles';

/// `GET /api/library/videos/<id>/sidecaraudio?token=<t>&n=<i>`：这一集第 i 条外挂
/// 音轨的音频流（M9OEh1PeYH）。与 `/stream` 同待遇——豁免 Basic（播放器 `audio-add`
/// 是裸 GET），门是 `/streamurl` 签的同一张短时 token（绑定视频与集）；`n` 只能落在
/// host 自己枚举出的音轨表里（[VideoSidecarAudioListHost]），URL 持有者拿不到别的文件。
const String kVideoSidecarAudioPathSuffix = 'sidecaraudio';

/// `/api/host/info` 的能力位：host 会在 `/streamurl` 的 `externalAudioTracks` 下发这
/// 一集的外挂音轨（[VideoSidecarAudioListHost]）。client 不靠它决定行为（老 host 不发
/// 列表即可），只供诊断 / 混版本排查。
const String kVideoSidecarAudioCapability = 'videoSidecarAudio';

/// `/api/library/videos/<id>/fingerprint`：host 有这个端点、却担保不了这份字节时的
/// 状态码（BUG-4782）。404 只留给「老 host 没有这个端点」，两者必须可区分。响应体
/// `{"reason": <下面两个之一>}`。
const int kVideoFingerprintUnavailableStatus = 409;

/// [kVideoFingerprintUnavailableStatus] 的 reason：条目或这一集的文件在 host 上找不到。
const String kVideoFingerprintReasonNotFound = 'not_found';

/// [kVideoFingerprintUnavailableStatus] 的 reason：文件读不了 / 算的期间被改写。
const String kVideoFingerprintReasonUnreadable = 'unreadable';

/// `/fingerprint` 的「不等」查询参数（拍板台 left3657）：带 `wait=0` 时 host 不当场
/// 整文件哈希——已算过（内存 / 落盘缓存，含后台预热的）回 200 + 指纹；还没算过回
/// [kVideoFingerprintPendingStatus] 并在后台开算。卡片回跳用它，不让用户干等几十秒。
/// 老 host 不认这个参数，照旧当场算完再答（与改动前一致）。
const String kVideoFingerprintWaitQueryParam = 'wait';

/// `/fingerprint?wait=0` 时「还没算好、已在后台开算」的状态码（拍板台 left3657）。
const int kVideoFingerprintPendingStatus = 202;

// ── 改名前的旧 header 名（Hibiki → Fushi，2026-10）─────────────────────────────
//
// 互联两端可能跑不同版本：改名前的 client / host 只认 `X-Hibiki-*`。旧名照样**发**
// 也照样**读**：
// * **发送**新旧两个名字都发（[setInterconnectHeader]）：改名前的 host 只读旧名，
//   只发新名会让字幕后缀读成空串、上传直接 400，视频标题 / 书名也静默丢失。
//   host 的「设为默认字幕」响应头同理新旧都回（见 video.part）。
// * **接收**先读新名、读不到再读旧名（[interconnectHeaderNameCandidates]）。
//
// 清理条件：确认不再有改名前（2026-10 之前）的 app / fushi_server 在用后，删掉
// 本表、[setInterconnectHeader] 的旧名双发、[interconnectHeaderNameCandidates] 的
// 旧名回退与那条双发响应头。

/// 新 header 名 → 改名前的旧名。
const Map<String, String> kLegacyInterconnectHeaderNames = <String, String>{
  kBookDisplayTitleHeader: 'X-Hibiki-Book-Display-Title',
  kBookDisplayTitleAtHeader: 'X-Hibiki-Book-Display-Title-At',
  kVideoTitleHeader: 'X-Hibiki-Video-Title',
  kVideoFilenameHeader: 'X-Hibiki-Video-Filename',
  kSubtitleSuffixHeader: 'X-Hibiki-Subtitle-Suffix',
  kSubtitleDefaultHeader: 'X-Hibiki-Subtitle-Default',
};

/// 发送一个互联自定义 header：新名与改名前的旧名（若有）各写一份同值。
/// 所有请求头发送点都必须走这里，不得直接 `headers.set(kXxxHeader, …)`。
void setInterconnectHeader(HttpHeaders headers, String name, String value) {
  headers.set(name, value);
  final String? legacy = kLegacyInterconnectHeaderNames[name];
  if (legacy != null) headers.set(legacy, value);
}

/// 接收 [name] 时按顺序尝试的 header 名：新名在前，改名前的旧名（若有）在后。
List<String> interconnectHeaderNameCandidates(String name) {
  final String? legacy = kLegacyInterconnectHeaderNames[name];
  return legacy == null ? <String>[name] : <String>[name, legacy];
}

// ── 键集 union diff（本地音频 / 有声书 / 词典共享）──────────────────────────

/// 按字符串键 union 的双向同步 diff 结果。
///
/// 本地音频（键 = displayName）、有声书（键 = bookKey）、词典（键 = 词典名）三条
/// 资产管道共用；删除不在此推断（交给各自的删除传播，见 BUG-086 A）。历史上
/// `LocalAudioSyncDiff` / `AudiobookSyncDiff` / `DictionarySyncDiff` 三个类字段
/// 完全相同、三个 compute 函数逐字相同，命名统一轮合并为单一类型。
class SyncKeyDiff {
  const SyncKeyDiff({required this.toPull, required this.toPush});

  /// 对端有 ∧ 本端无 → 需从对端拉取。
  final Set<String> toPull;

  /// 本端有 ∧ 对端无 → 需推送到对端。
  final Set<String> toPush;
}

/// 按键集 union 计算双向同步 diff（[SyncKeyDiff] 的唯一构造入口）。
///
/// [localKeys]  本端已有条目的键集合。
/// [remoteKeys] 对端已有条目的键集合。
SyncKeyDiff computeKeyUnionDiff({
  required Set<String> localKeys,
  required Set<String> remoteKeys,
}) {
  return SyncKeyDiff(
    toPull: remoteKeys.difference(localKeys),
    toPush: localKeys.difference(remoteKeys),
  );
}

// ── 本地音频 ──────────────────────────────────────────────────────────────────

/// host 实时本地音频来源的清单条目。
///
/// 跨设备身份是 [contentId]（库的内容指纹，拍板 pr3481）：同一份库在两端名字
/// 不同也认作同一份，名字相同而内容不同则是两份。[displayName] 只用于展示，以及
/// 对端是旧版本（清单里没有 `contentId`）时退回按名匹配。
///
/// 单项端点 `/api/library/localaudio/<key>` 的 key：新版本 host 先按 contentId
/// 认、再按 displayName 认，旧版本 host 只认 displayName。
class RemoteLocalAudioInfo {
  const RemoteLocalAudioInfo({required this.displayName, this.contentId});

  final String displayName;
  final String? contentId;

  /// 向这台 host 请求这份库时用的 key：清单里给了合格的 contentId 就用它（不受
  /// 撞名影响），否则（旧 host）只能用 displayName。
  String get key => isLocalAudioContentId(contentId) ? contentId! : displayName;

  Map<String, Object?> toJson() => <String, Object?>{
    'displayName': displayName,
    'contentId': ?contentId,
  };

  static RemoteLocalAudioInfo fromJson(Map<String, Object?> json) {
    final Object? id = json['contentId'];
    return RemoteLocalAudioInfo(
      displayName: json['displayName']?.toString() ?? '',
      contentId: id is String && isLocalAudioContentId(id) ? id : null,
    );
  }
}

/// `/api/capabilities` 的 `liveLibrary` 里声明「本地音频清单带内容身份、单项端点
/// 认 contentId」的能力位（拍板 pr3481）。老 host 无此位 → client 只能按显示名
/// 匹配，并在同步报告里提示升级对端。
///
/// 位名带版本：身份算法从 `la1-`（不读音频 BLOB，HBK-AUDIT-001）换成 `la2-` 后，
/// 只发 `la1-` 的 host 仍声明旧位 `localAudioContentId`，但它的身份本端不认——
/// 必须按「对端版本过旧」报出来，而不是当成已支持、静默退回按名匹配。
const String kLiveLibraryLocalAudioContentIdCapability =
    'localAudioContentIdV2';

/// [capabilities]（`GET /api/capabilities` 的解码结果，老 host 为 null）是否声明
/// [kLiveLibraryLocalAudioContentIdCapability]。
bool interconnectHostReportsLocalAudioContentId(Object? capabilities) {
  if (capabilities is! Map) return false;
  final Object? live = capabilities['liveLibrary'];
  if (live is! Map) return false;
  return live[kLiveLibraryLocalAudioContentIdCapability] == true;
}

/// `liveLibrary` 里声明「host 列得出删除墓碑」（`GET /api/tombstones`，
/// [DeletionTombstoneHost]）的能力位。没有这一位的 host 若对该端点回 404，就是
/// 版本过旧（拍板 other-sync-peer-version-errors）。
const String kLiveLibraryDeletionTombstonesCapability = 'deletionTombstones';

/// `liveLibrary` 里声明「host 能删视频」（`DELETE /api/library/videos/<id>`，
/// [VideoDeletionHost]）的能力位。语义同 [kLiveLibraryDeletionTombstonesCapability]。
const String kLiveLibraryVideoDeletionCapability = 'videoDeletion';

/// host 对 `liveLibrary` 里某一能力位的声明状态。
///
/// 同步维度在 host 上走不通（端点 404 / 能力位不是 true）时，靠它区分两种情形：
/// - [undeclared]：host 根本不认识这一位（或连 `/api/capabilities` 都没有）——它的
///   Fushi 比这个能力旧，升级对端就能同步；
/// - [declaredOff]：host 认识这一位但说不支持（例如无头服务端没有 PDF 引擎）——升级
///   解决不了，是那台设备的能力边界。
enum LiveLibraryCapabilityState { supported, declaredOff, undeclared }

/// 读 [capabilities]（`GET /api/capabilities` 的解码结果，老 host 为 null）里
/// `liveLibrary.<key>` 的声明状态：`true` → supported；键在但不是 `true` →
/// declaredOff；键 / `liveLibrary` 段 / 整个能力表缺失 → undeclared。
LiveLibraryCapabilityState liveLibraryCapabilityState(
  Object? capabilities,
  String key,
) {
  if (capabilities is! Map) return LiveLibraryCapabilityState.undeclared;
  final Object? live = capabilities['liveLibrary'];
  if (live is! Map || !live.containsKey(key)) {
    return LiveLibraryCapabilityState.undeclared;
  }
  return live[key] == true
      ? LiveLibraryCapabilityState.supported
      : LiveLibraryCapabilityState.declaredOff;
}

/// 旧名兼容：本地音频 diff 已并入 [SyncKeyDiff]。
@Deprecated('已并入 SyncKeyDiff（computeKeyUnionDiff），请改用新名')
typedef LocalAudioSyncDiff = SyncKeyDiff;

/// 旧名兼容：转发 [computeKeyUnionDiff]（键 = 本地音频 displayName）。
@Deprecated('已并入 computeKeyUnionDiff，请改用新名')
SyncKeyDiff computeLocalAudioSyncDiff({
  required Set<String> localNames,
  required Set<String> remoteNames,
}) => computeKeyUnionDiff(localKeys: localNames, remoteKeys: remoteNames);

// ── 有声书包 ──────────────────────────────────────────────────────────────────

/// host 实时有声书的清单条目。
///
/// 两类有声书统一走本 DTO：
/// - **srt-backed**（EPUB 配对）：[bookKey] 非空（= `sanitizeTtuFilename(title)`），
///   在 Audiobooks/SrtBooks/AudioCues 表中以 bookKey 为外键；[uid] 是其 SrtBook 的
///   uid（新增，供 client 落地时定位）。
/// - **纯 SRT（standalone）有声书**：无 EPUB、无 Audiobooks 行、[bookKey] 为空，
///   身份只能靠 SrtBook 的 [uid]（cue/进度/持久目录全在 uid 命名空间）。旧枚举完全
///   遗漏这类书，无法跨设备下载/同步。
///
/// [identity] 是传输/URL 身份键：srt-backed 取 bookKey（向后兼容旧 client/host），
/// 纯 SRT 取 uid。host 端按此键先查 Audiobooks(bookKey) 再查 SrtBooks(uid) 解析。
/// [title] 可选，供显示用（允许 null）。
class RemoteAudiobookInfo {
  const RemoteAudiobookInfo({
    required this.bookKey,
    this.uid,
    this.title,
    this.positionMs = 0,
    this.positionUpdatedAtMs = 0,
    this.delayMs = 0,
    this.delayUpdatedAtMs = 0,
    this.importedAt,
    this.hasAudio,
    this.contentRevision,
    this.locked = false,
  });

  /// host 上这部作品被用户「上锁」（拍板台 qiqSbvdxrk，v171）。上锁标记本身经
  /// 标签清单同步，但只落到本机已有的宿主上；对端还没下载的条目只能靠这一位知道
  /// ——client 本次会话没解锁时不给它出远端占位卡 / 「继续」/ 活动行。additive：
  /// 只在 true 时写键，旧 host 不带 = 未上锁，旧 client 忽略。
  final bool locked;

  final String bookKey;

  /// SrtBook uid。纯 SRT 有声书（[bookKey] 空）的唯一身份；srt-backed 也带上供
  /// client 落地定位。旧 host 不下发此字段 → fromJson 得 null（向后兼容）。
  final String? uid;

  final String? title;

  /// host 端听书断点（毫秒）+ 最后更新时刻（互联完整支持批次：清单内联，供
  /// sweep 免逐本 GET、以及下载回填/首页展示；旧 host 不带 → 0，消费方回退
  /// 逐本 `GET /position`）。
  final int positionMs;
  final int positionUpdatedAtMs;

  /// host 端调轴（`audiobook_delay_<identity>` prefs，毫秒可负）+ 最后更新时刻
  /// （LWW；与视频 BUG-1620 同范式。旧 host / 从未带戳调过 → 0）。
  final int delayMs;
  final int delayUpdatedAtMs;

  /// host 端 `SrtBooks.importedAt`（epoch 毫秒；null = 旧 host 不带该字段）。
  /// 与 [RemoteBookInfo.importedAt] 同范式：纯 SRT 远端占位卡据此排进「导入时间」
  /// 序，缺失时回落既有负数目录序。
  final int? importedAt;

  /// host 上这本有声书的音频**此刻真的在磁盘上**吗（BUG-2551）。
  ///
  /// 清单的其余字段全是 DB 行的投影，而「有 Audiobooks / SrtBooks 行」不等于
  /// 「有音频」：零音频行与断链行在表里长得和正常有声书一模一样。没有这个能力位，
  /// client 的 sweep 只能凭「清单里有这一项」认定对端已有音频，于是 host 上一本
  /// 坏书会把该 key 永久挡在 `toPush` 之外——再点多少次「立即同步」都不自愈。
  ///
  /// null = 旧 host 不下发此字段，**未知**（消费方必须按旧行为放行，不能当 false）。
  final bool? hasAudio;

  /// host 上这本有声书的**内容版本**（`audiobookContentState`）：音频或字幕一换就变，
  /// 断点 / 调轴 / 标题变了不变。不透明字符串，只比相等。
  ///
  /// client 在下载时记下它，之后清单里的值不同 = host 上内容换过，提示可以重新下载。
  /// null = 旧 host 不下发（未知，消费方不得据此提示更新）。
  final String? contentRevision;

  /// 传输/URL 身份键：srt-backed=bookKey；纯 SRT（bookKey 空）=uid。
  String get identity => bookKey.isNotEmpty ? bookKey : (uid ?? '');

  /// 纯 SRT（standalone）有声书：无 EPUB 配对、无 Audiobooks 行、bookKey 为空。
  bool get isStandaloneSrt => bookKey.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'bookKey': bookKey,
    if (uid != null && uid!.isNotEmpty) 'uid': uid,
    'title': title,
    if (positionMs > 0) 'positionMs': positionMs,
    if (positionUpdatedAtMs > 0) 'positionUpdatedAtMs': positionUpdatedAtMs,
    if (delayMs != 0) 'delayMs': delayMs,
    if (delayUpdatedAtMs > 0) 'delayUpdatedAtMs': delayUpdatedAtMs,
    if (importedAt != null) 'importedAt': importedAt,
    if (hasAudio != null) 'hasAudio': hasAudio,
    if (contentRevision != null) 'contentRevision': contentRevision,
    if (locked) 'locked': true,
  };

  static RemoteAudiobookInfo fromJson(Map<String, Object?> json) =>
      RemoteAudiobookInfo(
        bookKey: json['bookKey']?.toString() ?? '',
        uid: (json['uid']?.toString().isNotEmpty ?? false)
            ? json['uid']!.toString()
            : null,
        title: json['title']?.toString(),
        positionMs: (json['positionMs'] as num?)?.toInt() ?? 0,
        positionUpdatedAtMs:
            (json['positionUpdatedAtMs'] as num?)?.toInt() ?? 0,
        delayMs: (json['delayMs'] as num?)?.toInt() ?? 0,
        delayUpdatedAtMs: (json['delayUpdatedAtMs'] as num?)?.toInt() ?? 0,
        importedAt: (json['importedAt'] as num?)?.toInt(),
        // 缺键 / 非 bool → null（未知），**不是** false：旧 host 的清单一律放行。
        hasAudio: json['hasAudio'] is bool ? json['hasAudio']! as bool : null,
        contentRevision:
            (json['contentRevision'] is String &&
                (json['contentRevision']! as String).isNotEmpty)
            ? json['contentRevision']! as String
            : null,
        locked: json['locked'] == true,
      );
}

/// host 端「有声书调轴跨设备同步」的**可选**能力（互联完整支持批次；与视频
/// [VideoDelayHost] 同范式——不并进主接口，避免十余个测试 fake 全量补桩）。
/// 装没装看 [LibraryHostModules] 的槽位，没装 → `/delay` 落 404，client best-effort 降级。
abstract interface class AudiobookDelayHost {
  /// 读 host 端有声书 [identity] 的调轴。返回 (毫秒（可负）, 更新时刻毫秒)；
  /// 无带戳记录时值取既有 `audiobook_delay_` pref（时间戳 0），未知 identity
  /// 返回 (0, 0)。
  Future<({int delayMs, int updatedAtMs})> getAudiobookDelay(String identity);

  /// 把 client 上报的调轴写入 host。「严格较新时间戳者胜」（[resolveDelayLww]）；
  /// clamp ±[kVideoSubtitleDelayLimitMs]；host 无该有声书时 no-op。
  Future<void> putAudiobookDelay(String identity, int delayMs, int updatedAtMs);
}

/// host 端「只导出有声书字幕侧」的**可选**能力（`GET /api/library/audiobooks/
/// <identity>/subtitles`）：对齐文件 + 字幕 + token sidecar + cue，不含音频
/// （`SyncAssetPackageService.exportAudioSubtitlePackage`）。client 的「只更新字幕」
/// 靠它免于把整本音频重下一遍。与 [AudiobookDelayHost] 同范式：不并进主接口；
/// host 不实现 → 404，client 提示用户改走「重新下载有声书」。
abstract interface class AudiobookSubtitleHost {
  /// 把身份键为 [identity] 的有声书字幕侧打成临时包，返回该文件（调用方负责删除
  /// 它及其父临时目录）。查无此书抛 [StateError]，含路径穿越字符抛 [ArgumentError]。
  Future<File> exportAudiobookSubtitles(String identity);
}

/// host 端「有声书内容版本」的**可选**能力（与 [AudiobookDelayHost] 同范式，不并进
/// 主接口）。包端点拿它给导出缓存定版本：缓存的包只在版本相同时命中，内容换过的书
/// 下一次普通下载就重新打包。host 不实现 → 缓存只按 TTL 换代（旧行为）。
abstract interface class AudiobookContentRevisionHost {
  /// 身份键为 [identity] 的有声书此刻的内容版本（与清单的
  /// [RemoteAudiobookInfo.contentRevision] 同值）；查无此书返回 null。
  Future<String?> audiobookContentRevision(String identity);
}

/// host 端「client 导入的字幕设为该视频默认字幕」的**可选**能力（远端视频导入 /
/// 重定时字幕自动上传）。与 [AudiobookDelayHost] 同范式：不并进主接口，免得十余个
/// 测试 fake 全量补桩；装没装看 [LibraryHostModules] 的槽位，装了才在 `/api/capabilities` 声明
/// `liveLibrary.videoSubtitleDefault`；不实现时带 [kSubtitleDefaultHeader] 的 PUT
/// 回 409、不落盘——**不能**退回 [FushiLibraryHostService.importVideoSubtitle]，那条
/// 按 client 报的后缀覆盖同名旧字幕且不留备份（BUG-2728）。
///
/// 和 `importVideoSubtitle` 的区别在**谁定后缀**：那条是 live push 把 client 本地
/// sidecar 原名镜像过去；这条是用户在远端播放时明确选了一份字幕，意图是「这一集
/// 以后就用它」。所以后缀由 host 按**自己的**学习语言定成 [pickSidecar] 优先级最高的
/// 一组，排在它前面（或同名）的旧 sidecar 改名成 `<原名>.fushi-bak` 让位——不删，
/// 用户随时能在 host 上改回来。
abstract interface class VideoSubtitleDefaultHost {
  /// 把 [subtitleFile]（格式 [format]：srt / ass / ssa / vtt）落成视频 [id] 的默认
  /// sidecar 并重解析 cue，返回实际落盘的后缀。未知视频 / 视频无本地文件抛
  /// [StateError]；[format] 不是字幕格式抛 [ArgumentError]。
  ///
  /// [episodeIndex]（播放列表下标，与 `?episode=` 同口径）> 0 时落到那一集文件旁
  /// （capabilities 的 `liveLibrary.videoSubtitleDefaultEpisode`）；那一集不存在 /
  /// 没有本地文件同样抛 [StateError]。
  Future<String> importDefaultVideoSubtitle(
    File subtitleFile, {
    required String id,
    required String format,
    int episodeIndex = 0,
  });
}

/// host 端「列出某一集**全部**外挂字幕」的**可选**能力（反馈 -CaVsioFhG；与
/// [VideoSubtitleDefaultHost] 同范式，不扩大主接口）。
///
/// 此前协议只有单值 `subtitleFileName` / `subtitleUrl`：host 在视频旁放了日 / 中 /
/// 英多条字幕，client 只看得到 [FushiLibraryHostService.resolveVideoSubtitle] 挑中的
/// 那一条。实现了本接口的 host 在 `/streamurl` 额外下发 `sidecarSubtitles`，并接受
/// `GET .../subtitle?sidecar=<文件名>` 按名下载其中任意一条。不实现 → 不下发列表、
/// `?sidecar=` 落 404，client 退回只有默认那条的旧行为。
abstract interface class VideoSidecarSubtitleListHost {
  /// 视频 [id] 第 [episodeIndex] 集**同目录**的全部 sidecar 字幕文件（判据同
  /// `listSidecarSubtitles`：`<视频 stem>[.lang].srt|ass|ssa|vtt`），只含真实存在的
  /// 普通文件，按文件名排序。未知视频 / 网络流 / 目录读不了时返回空表。
  ///
  /// 不必包含 host 用户另行选定、住在别处的默认字幕——服务端会把
  /// [FushiLibraryHostService.resolveVideoSubtitle] 的结果并进列表并标默认。
  Future<List<File>> listVideoSidecarSubtitles(
    String id, {
    int episodeIndex = 0,
  });
}

/// host 端「列出某一集**全部**外挂音轨」的**可选**能力（M9OEh1PeYH；与
/// [VideoSidecarSubtitleListHost] 同范式，不扩大主接口）。
///
/// 本机播放器起播时会挂上视频旁的外挂音轨（`ep01.jpn.mka`、`Audio 5.1/…`，BUG-5475），
/// 远端经互联播放同一个视频却一条都拿不到：`/streamurl` 只下发字幕。实现了本接口的
/// host 在 `/streamurl` 额外下发 `externalAudioTracks[]`（每条一个
/// [kVideoSidecarAudioPathSuffix] 的 token URL），client 按在线源外挂音轨同一条路
/// `audio-add … auto` 挂上。不实现 → 不下发，client 行为与从前一致。
abstract interface class VideoSidecarAudioListHost {
  /// 视频 [id] 第 [episodeIndex] 集旁的全部外挂音轨（判据与本机播放器同一份
  /// `discoverSidecarAudioTrackFiles`：同目录 + 直接子目录），按发现顺序。未知视频 /
  /// 网络流 / 光盘标题 / 目录读不了时返回空表。
  Future<List<SidecarAudioTrackFile>> listVideoSidecarAudioTracks(
    String id, {
    int episodeIndex = 0,
  });
}

/// `DELETE /api/library/videos/<id>/subtitle?which=` 清哪一路字幕。
enum VideoSubtitleClearScope {
  primary,
  secondary,
  all;

  bool get clearsPrimary => this != secondary;
  bool get clearsSecondary => this != primary;
}

/// [VideoSubtitleClearHost.clearVideoSubtitle] 做了什么。
class VideoSubtitleClearResult {
  const VideoSubtitleClearResult({
    required this.clearedSources,
    required this.backedUpFiles,
    required this.remainingSidecars,
  });

  /// 被清掉的 DB 字幕源：`primary` / `secondary` → 清之前的值（null = 本来就空）。
  final Map<String, String?> clearedSources;

  /// 被挪走的 sidecar：原路径 → 改名后的备份路径（`<原名>.fushi-bak`）。
  final Map<String, String> backedUpFiles;

  /// 视频旁仍在的 sidecar 字幕（文件名）。非空时播放页仍会发现它们，
  /// 自动补字幕也会当「已有字幕」跳过。
  final List<String> remainingSidecars;

  Map<String, Object?> toJson() => <String, Object?>{
    'clearedSources': clearedSources,
    'backedUpFiles': backedUpFiles,
    'remainingSidecars': remainingSidecars,
  };
}

/// 清字幕时某个 sidecar 改名备份失败（Windows 上被播放器 / 编辑器占用、无权限…）。
///
/// 抛出时**什么都没变**：已挪走的文件已改回原名、DB 字幕源未动（[notRestored]
/// 非空是回滚本身也失败的极端情况，列出仍停在备份名上的原路径）。端点映射成
/// 409 `{error: subtitle_sidecar_busy, path, reason}`，客户端可提示用户关掉占用
/// 再试，而不是一个说不清的 500。
class VideoSubtitleSidecarBusy implements Exception {
  const VideoSubtitleSidecarBusy({
    required this.path,
    required this.reason,
    this.notRestored = const <String>[],
  });

  /// wire 错误码。
  static const String errorCode = 'subtitle_sidecar_busy';

  /// 改名失败的 sidecar（原路径）。
  final String path;

  /// 操作系统给的原因。
  final String reason;
  final List<String> notRestored;

  Map<String, Object?> toJson() => <String, Object?>{
    'error': errorCode,
    'path': path,
    'reason': reason,
    if (notRestored.isNotEmpty) 'notRestored': notRestored,
  };

  @override
  String toString() =>
      'VideoSubtitleSidecarBusy: cannot back up $path ($reason)';
}

/// host 端「清掉某个视频的字幕」的**可选**能力（与 [VideoSubtitleDefaultHost] 同范式，
/// 不扩大主接口）。不实现时 `DELETE /api/library/videos/<id>/subtitle` 落 404。
abstract interface class VideoSubtitleClearHost {
  /// 清 [id] 的字幕源（[which]），连同主字幕解析出的 cue。
  ///
  /// 文件侧只碰**这个视频自己的 sidecar**：与视频同目录、名为
  /// `<视频 stem><字幕后缀>` 的文件，而且是**改名备份**（`<原名>.fushi-bak`）
  /// 而不是删除——字幕可能是用户手放的，误清了还能改回来。指向别处的路径、
  /// `embedded:<n>` 之类的非文件源只清 DB。视频本体永远不碰。
  ///
  /// [allSidecars] = true 时把视频旁全部 sidecar 字幕都备份挪走（不只 DB 指向的
  /// 那份），让自动补字幕不再把它们当「已有字幕」。
  ///
  /// 未知视频抛 [StateError]；id 含路径穿越字符抛 [ArgumentError]；sidecar 改名
  /// 失败抛 [VideoSubtitleSidecarBusy]（此时文件与 DB 都保持原样）。
  Future<VideoSubtitleClearResult> clearVideoSubtitle(
    String id, {
    VideoSubtitleClearScope which = VideoSubtitleClearScope.primary,
    bool allSidecars = false,
  });
}

/// `POST /api/library/videos/<id>/subtitle/backfill` 的结果。
class VideoSubtitleBackfillReport {
  const VideoSubtitleBackfillReport({
    required this.outcome,
    this.installedPath,
    this.language,
    this.detail,
  });

  /// `installed` / `alreadyHasSubtitle` / `noCandidate` / `allCandidatesRejected` /
  /// `failed` / `noIdentity` / `unavailable`。
  final String outcome;
  final String? installedPath;
  final String? language;
  final String? detail;

  bool get installed => outcome == 'installed';

  Map<String, Object?> toJson() => <String, Object?>{
    'outcome': outcome,
    'installed': installed,
    if (installedPath != null) 'installedPath': installedPath,
    if (language != null) 'language': language,
    if (detail != null) 'detail': detail,
  };
}

/// host 的「立即给这一个视频补字幕」：[videoId] 未知返回 null（路由 404）。
typedef VideoSubtitleBackfillRunner =
    Future<VideoSubtitleBackfillReport?> Function(
      String videoId, {
      String? language,
    });

/// 旧名兼容：有声书 diff 已并入 [SyncKeyDiff]。
@Deprecated('已并入 SyncKeyDiff（computeKeyUnionDiff），请改用新名')
typedef AudiobookSyncDiff = SyncKeyDiff;

/// 旧名兼容：转发 [computeKeyUnionDiff]（键 = 有声书 bookKey）。
@Deprecated('已并入 computeKeyUnionDiff，请改用新名')
SyncKeyDiff computeAudiobookSyncDiff({
  required Set<String> localKeys,
  required Set<String> remoteKeys,
}) => computeKeyUnionDiff(localKeys: localKeys, remoteKeys: remoteKeys);

// ── 词典 ──────────────────────────────────────────────────────────────────────

/// host 实时词典的清单条目（不含 contentHash：Phase 1 按名 union，与现有暂存
/// 路径同语义，避免引入跨设备哈希一致性的新风险；overwrite-by-hash 列为 follow-up）。
///
/// [name] 是真名（`dictionary_metadata` 主键，冻结标识）。其余目录字段给客户端的
/// 「服务端词典」目录用，全部可空：老 host 不发、值缺省时 [toJson] 不写该键，
/// [fromJson] 对缺键 / 非字符串 / 空串一律当 null（旧客户端只读 name / type，不受影响）。
class RemoteDictionaryInfo {
  const RemoteDictionaryInfo({
    required this.name,
    required this.type,
    this.formatKey,
    this.revision,
    this.displayName,
    this.sourceLanguage,
    this.defaultEnabled,
  });
  final String name;
  final String type;

  /// 导入格式（`dictionary_metadata.formatKey`，如 `yomichan`）。
  final String? formatKey;

  /// 词典包版本（Yomitan `index.json` 的 `revision`，落在 metadataJson 里）。
  final String? revision;

  /// host 上用户起的显示名（`dictionary_metadata.displayName`）；没改过为 null。
  final String? displayName;

  /// 词头语言：host 上的 `languageOverride` 优先，其次 index.json 的 `sourceLanguage`
  /// （与 `Dictionary.effectiveSourceLanguage` 同判据）；都没有为 null。
  final String? sourceLanguage;

  /// host 自己的默认开关（[isDictionaryHiddenByDefault] 取反）：客户端第一次见到这本
  /// 词典时据此初始化配置的 `hidden`。老 host 不发 = null（客户端按启用处理）。
  final bool? defaultEnabled;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'type': type,
    if (formatKey != null) 'formatKey': formatKey,
    if (revision != null) 'revision': revision,
    if (displayName != null) 'displayName': displayName,
    if (sourceLanguage != null) 'sourceLanguage': sourceLanguage,
    if (defaultEnabled != null) 'defaultEnabled': defaultEnabled,
  };

  static RemoteDictionaryInfo fromJson(Map<String, Object?> json) =>
      RemoteDictionaryInfo(
        name: json['name']?.toString() ?? '',
        type: json['type']?.toString() ?? '',
        formatKey: _optionalString(json['formatKey']),
        revision: _optionalString(json['revision']),
        displayName: _optionalString(json['displayName']),
        sourceLanguage: _optionalString(json['sourceLanguage']),
        defaultEnabled: json['defaultEnabled'] is bool
            ? json['defaultEnabled']! as bool
            : null,
      );

  /// 由一条 `dictionary_metadata` 行生成清单条目（app 当 host 与无头服务端同一份）：
  /// `revision` / `sourceLanguage` 取 metadataJson（导入时由 index.json 落进去），
  /// 词头语言 `languageOverride` 优先（`Dictionary.effectiveSourceLanguage` 同判据），
  /// 显示名取 `displayName` 列；空串 / 纯空白当没有。metadataJson 畸形时这两项为 null。
  /// `defaultEnabled` 按 [isDictionaryHiddenByDefault] 取反（host 一定发）。
  factory RemoteDictionaryInfo.fromMetadataRow(DictionaryMetaRow row) {
    Map<Object?, Object?> metadata = const <Object?, Object?>{};
    try {
      final Object? decoded = jsonDecode(row.metadataJson);
      if (decoded is Map) metadata = decoded;
    } on FormatException {
      // 畸形 metadataJson：目录字段缺省，name / type 照发。
    }
    return RemoteDictionaryInfo(
      name: row.name,
      type: row.type,
      formatKey: _optionalString(row.formatKey),
      revision: _optionalString(metadata['revision']),
      displayName: _optionalString(row.displayName),
      sourceLanguage:
          _optionalString(row.languageOverride) ??
          _optionalString(metadata['sourceLanguage']),
      defaultEnabled: !isDictionaryHiddenByDefault(row),
    );
  }

  /// host 的「默认关掉」判据（app 当 host 与无头服务端同一份）：`hiddenLanguagesJson`
  /// 含 `ja`（app 推送时写入的形状、服务端 admin API 的 `defaultEnabled` 写入同一口径）。
  /// JSON 畸形 / 不是数组当没关。
  static bool isDictionaryHiddenByDefault(DictionaryMetaRow row) {
    try {
      final Object? decoded = jsonDecode(row.hiddenLanguagesJson);
      return decoded is List && decoded.any((Object? e) => '$e' == 'ja');
    } on FormatException {
      return false;
    }
  }

  /// 把 [hiddenLanguagesJson] 改成「默认关 = [hidden]」：只增删 `ja` 这一项，其余语言
  /// 原样保留（原顺序）。JSON 畸形 / 不是数组时按空表起算。
  static String withHiddenByDefault(String hiddenLanguagesJson, bool hidden) {
    List<String> languages = <String>[];
    try {
      final Object? decoded = jsonDecode(hiddenLanguagesJson);
      if (decoded is List) {
        languages = <String>[for (final Object? e in decoded) '$e'];
      }
    } on FormatException {
      // 畸形：按空表起算。
    }
    languages.removeWhere((String e) => e == 'ja');
    if (hidden) languages.add('ja');
    return jsonEncode(languages);
  }

  static String? _optionalString(Object? raw) {
    if (raw is! String) return null;
    final String trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }
}

/// 旧名兼容：词典 diff 已并入 [SyncKeyDiff]。
@Deprecated('已并入 SyncKeyDiff（computeKeyUnionDiff），请改用新名')
typedef DictionarySyncDiff = SyncKeyDiff;

/// 旧名兼容：转发 [computeKeyUnionDiff]（键 = 词典名）。
@Deprecated('已并入 computeKeyUnionDiff，请改用新名')
SyncKeyDiff computeDictionarySyncDiff({
  required Set<String> localNames,
  required Set<String> remoteNames,
}) => computeKeyUnionDiff(localKeys: localNames, remoteKeys: remoteNames);

// ── 合集归属（多端库联合视图 §2.3 任务5.1）────────────────────────────────────

/// 一条目在 host 端的**主合集归属**（跟随 [FushiDatabase.getPrimaryCollectionIdByEntry]
/// 的「最小 collectionId」折叠语义：一条目可属多合集，只带它折进的那一张）。
///
/// 远端占位卡据此归进对应合集行（UI 批任务 8-10 消费）：[collectionName] +
/// [collectionType] 是合集自然键（与合集清单 / 备份合并的 (name, collection_type) 对齐），
/// [sortIndex] 是该条目在该合集里的组内序（= `MediaCollectionItems.sortIndex`，与本地卡
/// `groupByCollections` 的 memberSortIndex 同源）。[RemoteBookInfo.collection] /
/// [RemoteVideoInfo.collection] 缺省 null = 该条目不属任何合集（散卡）。
class RemoteCollectionMembership {
  const RemoteCollectionMembership({
    required this.collectionName,
    required this.collectionType,
    required this.sortIndex,
  });

  /// 合集自然键：合集名。
  final String collectionName;

  /// 合集自然键：'collection' | 'playlist'。
  final String collectionType;

  /// 条目在该合集内的组内序（`MediaCollectionItems.sortIndex`）。
  final int sortIndex;

  Map<String, Object?> toJson() => <String, Object?>{
    'name': collectionName,
    'collectionType': collectionType,
    'sortIndex': sortIndex,
  };

  /// 解析归属条目。非对象 / 缺自然键（旧 host 不带该字段）返回 null（向后兼容：
  /// 无归属 = 散卡，不破坏既有调用方）。
  static RemoteCollectionMembership? fromJson(Object? json) {
    if (json is! Map) return null;
    final Map<String, Object?> map = json.cast<String, Object?>();
    final String name = map['name']?.toString() ?? '';
    final String type = map['collectionType']?.toString() ?? '';
    if (name.isEmpty || type.isEmpty) return null;
    return RemoteCollectionMembership(
      collectionName: name,
      collectionType: type,
      sortIndex: _jsonInt(map['sortIndex']) ?? 0,
    );
  }
}

// ── Books ──────────────────────────────────────────────────────────────────

/// host 实时书籍的清单条目。
///
/// [title]      书名（与 DB `epub_books.title` 列一致）。**身份用**：`downloadId`
///              / `bookKey` 派生 / 去重全走它，永远是 raw 列值。
/// [displayTitle] 用户在 host 上改过的显示名（BUG-1488）。**只给人看**，绝不参与
///              任何键派生。null = host 没改过名 / 旧 host 不带该字段。
/// [hasContent] 存在可导出的 EPUB 根目录时为 true——表示该书可被导出。
///              无内容的书（extractDir 丢失或空）不应被 pull（与 orchestrator
///              `importRemoteBooks` 的跳过语义一致）。
class RemoteBookInfo {
  const RemoteBookInfo({
    required this.title,
    required this.hasContent,
    this.displayTitle,
    this.displayTitleAt = 0,
    this.bookKey,
    this.hasEmbeddedCover = false,
    this.coverUrl,
    this.coverPath,
    this.hasAudiobook = false,
    this.isSubtitleBookBody = false,
    this.tags = const <String>[],
    this.tagsAddedAt = const <String, int>{},
    this.tagTombstones = const <String, int>{},
    this.collection,
    this.progressPercent = 0,
    this.progressUpdatedAtMs = 0,
    this.importedAt,
    this.kind = MediaKind.epub,
    this.format = 'epub',
    this.hasMangaContent = false,
    this.hasMangaChapters = false,
    this.hasPdfContent = false,
    this.mangaReadingMode,
    this.mangaReaderOverrides = const <String, Object?>{},
    this.mangaReaderOverrideUpdatedAt = 0,
    this.mangaReaderOverrideDeleted = false,
    this.locked = false,
  });

  /// host 上这部作品被用户「上锁」（拍板台 qiqSbvdxrk，v171）。上锁标记本身经
  /// 标签清单同步，但只落到本机已有的宿主上；对端还没下载的条目只能靠这一位知道
  /// ——client 本次会话没解锁时不给它出远端占位卡 / 「继续」/ 活动行。additive：
  /// 只在 true 时写键，旧 host 不带 = 未上锁，旧 client 忽略。
  final bool locked;

  /// 书身份格式（`EpubBooks.format` 值域：'epub'/'pdf'/'manga'，见 [BookFormat]）。
  /// additive wire 字段 `'format'`：epub 缺省不写键（旧清单 wire 字节不变），缺失
  /// /未知回落 'epub'。与 [kind]（MediaKind 轴）正交——manga 行 kind 仍是 epub
  /// （EpubBooks 表身份），格式轴才区分漫画。
  final String format;

  /// 漫画内容可下载（format=='manga' 且 host 书目录根有 manga.json）。与
  /// [hasContent]（EPUB 内容树）**分键**是向后兼容的关键：旧 client 只认
  /// hasContent，漫画对它保持 false（完全无感知，行为与从前一致）；新 client 用
  /// 本字段在漫画架渲染远端占位卡 + 走同一 books 端点下载漫画包。
  final bool hasMangaContent;

  /// host 端这本在线漫画（Mihon / Aidoku 书架条目）有**已下载的章**可以经互联漫画源
  /// 逐章翻页（BUG-2474）。与 [hasMangaContent] 互斥的另一半：在线条目的书目录根
  /// 只有占位 `manga.json`（pages 为空），按 hasMangaContent 判永远是 false——修复前
  /// 它们因此从对端的漫画架整体消失。additive 键 `hasMangaChapters`：旧 client 不认
  /// 识就当 false（行为与从前一致），新 client 据此把它当多章在线作品加进本机书架，
  /// 章节表走 `/api/library/manga/<bookKey>/manifest` 的 `chapters`。
  final bool hasMangaChapters;

  /// PDF 原件可下载（format=='pdf' 且 host 书目录里的 PDF 文件在盘上，判据
  /// `hasExportablePdfContent`，见 pdf_sync_package.dart；反馈 Jq1_ujHa4t）。与 [hasContent] **分键**的理由同
  /// [hasMangaContent]：旧 client 只认 hasContent、会拿 EpubImporter 吃下载到的
  /// 字节，所以 PDF 对它保持 false（看不到即不出错）；新 client 据此在书架渲染远端
  /// 占位卡，走同一 books 端点下载 PDF 原件、按内容嗅探交 PDF 导入器落库。
  /// additive 键 `hasPdfContent`：旧 host 不发 → false（行为与从前一致）。
  final bool hasPdfContent;

  /// 书架（非漫画架）上能以占位卡出现并下载落地的书：EPUB 内容树或 PDF 原件。
  /// 书架远端列表、首页「继续」、同步对比弹窗共用这一条判据（一处漏判 = 死路卡）。
  bool get hasBookShelfContent => hasContent || hasPdfContent;

  /// host 端该漫画的按本阅读模式（`EpubBooks.mangaReadingMode`；null = 跟随自动
  /// 判定）。additive；下载落地时作为初始值带过来（无持续 LWW——列无时间戳，
  /// 后续调整各端各自记忆）。
  final String? mangaReadingMode;
  final Map<String, Object?> mangaReaderOverrides;
  final int mangaReaderOverrideUpdatedAt;
  final bool mangaReaderOverrideDeleted;

  /// 该书的媒体种类（BUG-1119）。additive wire 字段 `'kind'`：epub 缺省**不写键**
  /// （旧书清单 wire 字节完全不变），缺失/未知一律回落 [MediaKind.epub]（旧 host
  /// 兼容）。视频走独立 `/api/library/videos` 清单，天然 video，无此字段。
  final MediaKind kind;

  /// host 端阅读进度百分比（0..100，来自 host `MediaItems.position/duration`，
  /// 与本地首页「继续」条目同源同算）；0 = 未读/旧 host 未带。additive 字段：
  /// 旧 client 忽略、旧 host 不发——供新首页仪表盘把 host 在读书并进「继续」。
  final int progressPercent;

  /// host 端该书最近阅读时刻（epoch 毫秒，来自 host `reader_positions.updatedAt`）；
  /// 0 = 无记录/旧 host。仪表盘「继续」混排排序用。
  final int progressUpdatedAtMs;

  /// host 端 `EpubBooks.importedAt`（epoch 毫秒；null = 旧 host 不带该字段）。
  ///
  /// 与 [RemoteVideoInfo.importedAt] 同范式、同理由：缺了它，client 书架的远端
  /// 占位卡没有入库时刻，「导入时间」排序只能给它们造一个负数假戳去占位——于是
  /// 无论选哪种排序，远端书恒堆在本地书之后（用户实报「合集外排序不对」）。
  ///
  /// 旧 host 不带 → null → 与改动前逐字节同行为（排序回落假值）。
  final int? importedAt;

  final String title;

  /// host 端用户自定义的显示名（BUG-1488；host `preferences` 表的
  /// `override_title://` 覆盖层，写入方 `MediaSource.setOverrideTitleFromMediaItem`）。
  ///
  /// additive wire 字段 `'displayTitle'`：**只在与 [title] 不同时才写键**，所以
  /// 「没改过名」的书清单 wire 字节完全不变、旧 client 忽略、旧 host 不发。
  /// 消费恒走 [displayName]——直接读本字段的调用点在旧 host 上会拿到 null。
  ///
  /// ⚠️ 身份红线：[downloadId] / `bookKey` / 去重键一律用 [title]，本字段永不参与。
  final String? displayTitle;

  /// [displayTitle] 的最后修改毫秒戳（BUG-1502，host `preferences.updated_at`）。
  ///
  /// additive wire 字段 `'displayTitleAt'`：只在 `> 0` 且真发了 [displayTitle]
  /// 时写键。**0 = 「时刻未知」**，涵盖两种对端：不带该键的旧 host（BUG-1488 那
  /// 一代只发名字不发时刻），以及 host 上 v84 迁移前就改好、之后没再动过的存量行。
  ///
  /// 收下 0 的一方按 LWW 平局处理 → 保留本机（见 `setPrefIfNewer`），所以旧对端
  /// 永远不会覆盖本机用户刚改的名字；本机没有 override 时仍照常采纳。
  final int displayTitleAt;

  final bool hasContent;
  final String? bookKey;

  /// host 端存在**书内封面文件**（EPUB 内嵌封面解析到磁盘存在的绝对路径，见
  /// [resolveEpubCoverFilePath]）。注意与 wire key `'hasCover'` 同名不同义：wire
  /// 上写的是 [hasDisplayCover]（内嵌封面 ∨ coverUrl ∨ coverPath 任一可用），
  /// 本字段只是其中「内嵌封面」一支——故 Dart 侧改名消歧，wire key 不动。
  final bool hasEmbeddedCover;
  final String? coverUrl;
  final String? coverPath;

  /// 该书在 host 端是否已配有有声书（bookKey 出现在 Audiobooks 表）。远端书卡据此
  /// 渲染类型徽章（耳机 / 书本），与本地书卡 `_getAudiobookInfo` 同源（TODO-655a）。
  final bool hasAudiobook;

  /// 这本 EPUB 是 host 上某本独立字幕书由 cue 生成的正文（BUG-4197），不是一本
  /// 单独的书。那本字幕书经有声书清单按 uid 下发，收端按同一份 cue 再生成正文，所以
  /// 书架 / 首页不该再把它当一本普通书展示（否则同一本书出两张卡，还能被当成没有
  /// 音频的普通书下载）。同步对账（推送 / 比对）仍要看到它：清单里没有它时，本机
  /// 那份生成的正文会被当成「host 缺这本」推回去。旧 host 不下发 → false。
  final bool isSubtitleBookBody;

  /// 该书在 host 端的标签名列表（TODO-1165）。标签是每设备本地数据，只传
  /// 名不传本地 id；client 下载后 getOrCreateTagByName + addTagToBook 重建映射。
  final List<String> tags;

  /// tags 稳健档 LWW：标签「名→加入戳」（client mergeRemoteBookTags 用）。空 = 旧 host
  /// 未带（退化为按 [tags] 名单只增 + 尊重本地移除墓碑）。
  final Map<String, int> tagsAddedAt;

  /// tags 稳健档 LWW：标签移除墓碑「名→移除戳」（host 移除标签跨端传播、防复活）。
  final Map<String, int> tagTombstones;

  /// 该书在 host 端的主合集归属（多端库联合视图 §2.3 任务5.1；null = 散卡）。
  /// 远端占位卡据此归进对应合集行（UI 批任务 10）。
  final RemoteCollectionMembership? collection;

  String get downloadId => _isNonEmpty(bookKey) ? bookKey! : title;

  /// 该书**给人看**的名字：host 改过名用改后的，否则回落 raw [title]。
  /// 一切 UI 上屏点必须走这里（与本地书的 `displayTitleForBook` 门面对称）。
  String get displayName => _isNonEmpty(displayTitle) ? displayTitle! : title;

  bool get hasDisplayCover =>
      hasEmbeddedCover || _isNonEmpty(coverUrl) || _isNonEmpty(coverPath);

  Map<String, Object?> toJson() => <String, Object?>{
    'title': title,
    if (_isNonEmpty(displayTitle) && displayTitle != title)
      'displayTitle': displayTitle,
    if (_isNonEmpty(displayTitle) &&
        displayTitle != title &&
        displayTitleAt > 0)
      'displayTitleAt': displayTitleAt,
    if (_isNonEmpty(bookKey)) 'bookKey': bookKey,
    'hasContent': hasContent,
    if (hasDisplayCover) 'hasCover': true,
    if (_isNonEmpty(coverUrl)) 'coverUrl': coverUrl,
    if (hasAudiobook) 'hasAudiobook': true,
    if (isSubtitleBookBody) 'subtitleBookBody': true,
    if (tags.isNotEmpty) 'tags': tags,
    if (tagsAddedAt.isNotEmpty) 'tagsAddedAt': tagsAddedAt,
    if (tagTombstones.isNotEmpty) 'tagTombstones': tagTombstones,
    if (collection != null) 'collection': collection!.toJson(),
    if (progressPercent > 0) 'progressPercent': progressPercent,
    if (progressUpdatedAtMs > 0) 'progressUpdatedAtMs': progressUpdatedAtMs,
    if (importedAt != null) 'importedAt': importedAt,
    if (kind != MediaKind.epub) 'kind': kind.dbValue,
    if (format != 'epub') 'format': format,
    if (hasMangaContent) 'hasMangaContent': true,
    if (hasMangaChapters) 'hasMangaChapters': true,
    if (hasPdfContent) 'hasPdfContent': true,
    if (_isNonEmpty(mangaReadingMode)) 'mangaReadingMode': mangaReadingMode,
    if (mangaReaderOverrides.isNotEmpty || mangaReaderOverrideDeleted)
      'mangaReaderOverrides': mangaReaderOverrides,
    if (mangaReaderOverrideUpdatedAt > 0)
      'mangaReaderOverrideUpdatedAt': mangaReaderOverrideUpdatedAt,
    if (mangaReaderOverrideDeleted) 'mangaReaderOverrideDeleted': true,
    if (locked) 'locked': true,
  };

  RemoteBookInfo copyWith({
    String? displayTitle,
    int? displayTitleAt,
    String? bookKey,
    bool? hasEmbeddedCover,
    String? coverUrl,
    String? coverPath,
    bool? hasAudiobook,
    bool? isSubtitleBookBody,
    List<String>? tags,
    Map<String, int>? tagsAddedAt,
    Map<String, int>? tagTombstones,
    RemoteCollectionMembership? collection,
    int? progressPercent,
    int? progressUpdatedAtMs,
    int? importedAt,
    MediaKind? kind,
    String? format,
    bool? hasMangaContent,
    bool? hasMangaChapters,
    bool? hasPdfContent,
    String? mangaReadingMode,
    Map<String, Object?>? mangaReaderOverrides,
    int? mangaReaderOverrideUpdatedAt,
    bool? mangaReaderOverrideDeleted,
    bool? locked,
  }) => RemoteBookInfo(
    title: title,
    hasContent: hasContent,
    displayTitle: displayTitle ?? this.displayTitle,
    displayTitleAt: displayTitleAt ?? this.displayTitleAt,
    bookKey: bookKey ?? this.bookKey,
    hasEmbeddedCover: hasEmbeddedCover ?? this.hasEmbeddedCover,
    coverUrl: coverUrl ?? this.coverUrl,
    coverPath: coverPath ?? this.coverPath,
    hasAudiobook: hasAudiobook ?? this.hasAudiobook,
    isSubtitleBookBody: isSubtitleBookBody ?? this.isSubtitleBookBody,
    tags: tags ?? this.tags,
    tagsAddedAt: tagsAddedAt ?? this.tagsAddedAt,
    tagTombstones: tagTombstones ?? this.tagTombstones,
    collection: collection ?? this.collection,
    progressPercent: progressPercent ?? this.progressPercent,
    progressUpdatedAtMs: progressUpdatedAtMs ?? this.progressUpdatedAtMs,
    importedAt: importedAt ?? this.importedAt,
    kind: kind ?? this.kind,
    format: format ?? this.format,
    hasMangaContent: hasMangaContent ?? this.hasMangaContent,
    hasMangaChapters: hasMangaChapters ?? this.hasMangaChapters,
    hasPdfContent: hasPdfContent ?? this.hasPdfContent,
    mangaReadingMode: mangaReadingMode ?? this.mangaReadingMode,
    mangaReaderOverrides: mangaReaderOverrides ?? this.mangaReaderOverrides,
    mangaReaderOverrideUpdatedAt:
        mangaReaderOverrideUpdatedAt ?? this.mangaReaderOverrideUpdatedAt,
    mangaReaderOverrideDeleted:
        mangaReaderOverrideDeleted ?? this.mangaReaderOverrideDeleted,
    locked: locked ?? this.locked,
  );

  static RemoteBookInfo fromJson(Map<String, Object?> json) {
    final String? coverUrl = _jsonString(json['coverUrl']);
    final String? coverPath = _jsonString(json['coverPath']);
    return RemoteBookInfo(
      title: json['title']?.toString() ?? '',
      hasContent: json['hasContent'] == true,
      // 旧 host 无该键 → null → [displayName] 回落 raw title（向后兼容）。
      displayTitle: _jsonString(json['displayTitle']),
      // 旧 host 无该键 → 0 =「时刻未知」→ LWW 平局 → 保留本机（BUG-1502）。
      displayTitleAt: _jsonNonNegativeInt(json['displayTitleAt']),
      bookKey: _jsonString(json['bookKey']),
      // wire `hasCover` 是对端的 hasDisplayCover；解码侧无从区分「内嵌」与「其它
      // 来源」，与 coverUrl/coverPath 一并折进本字段（客户端只消费 hasDisplayCover）。
      hasEmbeddedCover:
          json['hasCover'] == true ||
          _isNonEmpty(coverUrl) ||
          _isNonEmpty(coverPath),
      coverUrl: coverUrl,
      coverPath: coverPath,
      hasAudiobook: json['hasAudiobook'] == true,
      isSubtitleBookBody: json['subtitleBookBody'] == true,
      tags: _jsonStringList(json['tags']),
      tagsAddedAt: _jsonNameIntMap(json['tagsAddedAt']),
      tagTombstones: _jsonNameIntMap(json['tagTombstones']),
      collection: RemoteCollectionMembership.fromJson(json['collection']),
      progressPercent: _jsonNonNegativeInt(
        json['progressPercent'],
      ).clamp(0, 100),
      progressUpdatedAtMs: _jsonNonNegativeInt(json['progressUpdatedAtMs']),
      // 旧 host 无该键 → null → 书架排序回落既有负数目录序（向后兼容）。
      importedAt: _jsonInt(json['importedAt']),
      // 缺失（旧 host）/未知（对端未来新增）一律回落 epub，绝不抛异常。
      kind: MediaKind.tryParse(_jsonString(json['kind'])) ?? MediaKind.epub,
      // 互联完整支持批次（漫画）：缺失（旧 host）回落 'epub' / false / null。
      format: _jsonString(json['format']) ?? 'epub',
      hasMangaContent: json['hasMangaContent'] == true,
      hasMangaChapters: json['hasMangaChapters'] == true,
      hasPdfContent: json['hasPdfContent'] == true,
      mangaReadingMode: _jsonString(json['mangaReadingMode']),
      mangaReaderOverrides: _jsonObjectMap(json['mangaReaderOverrides']),
      mangaReaderOverrideUpdatedAt: _jsonNonNegativeInt(
        json['mangaReaderOverrideUpdatedAt'],
      ),
      mangaReaderOverrideDeleted: json['mangaReaderOverrideDeleted'] == true,
      locked: json['locked'] == true,
    );
  }
}

/// 互联 host 活动事件（新首页 Activity 面板的远端数据源；host `activity_events`
/// 表最近 N 条的 wire DTO）。display-only：client 只用于与本地事件混排展示，
/// **不落库**（追加式本地表无跨端去重键，落库会在每次浏览时重复导入）。
class RemoteActivityEvent {
  const RemoteActivityEvent({
    required this.eventType,
    required this.mediaType,
    required this.title,
    required this.dateKey,
    required this.timestampMs,
    this.mediaKey,
    this.durationMs,
    this.charsDelta,
    this.locked = false,
  });

  /// host 上这部作品被用户「上锁」（拍板台 qiqSbvdxrk，v171）。上锁标记本身经
  /// 标签清单同步，但只落到本机已有的宿主上；对端还没下载的条目只能靠这一位知道
  /// ——client 本次会话没解锁时不给它出远端占位卡 / 「继续」/ 活动行。additive：
  /// 只在 true 时写键，旧 host 不带 = 未上锁，旧 client 忽略。
  final bool locked;

  /// 'read' / 'watch' / 'added' / 'game'（同 ActivityEvents.eventType 值域）。
  final String eventType;

  /// 'book' / 'video' / 'game'。
  final String mediaType;

  final String title;

  /// 'YYYY-MM-DD'（host 本地时区的按天分组键）。
  final String dateKey;

  /// 精确发生时刻（epoch 毫秒）。
  final int timestampMs;

  final String? mediaKey;
  final int? durationMs;
  final int? charsDelta;

  Map<String, Object?> toJson() => <String, Object?>{
    'eventType': eventType,
    'mediaType': mediaType,
    'title': title,
    'dateKey': dateKey,
    'timestampMs': timestampMs,
    if (mediaKey != null) 'mediaKey': mediaKey,
    if (durationMs != null) 'durationMs': durationMs,
    if (charsDelta != null) 'charsDelta': charsDelta,
    if (locked) 'locked': true,
  };

  /// 宽容解码：字段缺失/类型错给安全默认（坏一条不拖垮整个列表由调用方 skip）。
  static RemoteActivityEvent fromJson(Map<String, Object?> json) {
    return RemoteActivityEvent(
      eventType: json['eventType']?.toString() ?? '',
      mediaType: json['mediaType']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      dateKey: json['dateKey']?.toString() ?? '',
      timestampMs: _jsonNonNegativeInt(json['timestampMs']),
      mediaKey: _jsonString(json['mediaKey']),
      durationMs: json['durationMs'] is int ? json['durationMs'] as int : null,
      charsDelta: json['charsDelta'] is int ? json['charsDelta'] as int : null,
      locked: json['locked'] == true,
    );
  }
}

/// 解析非负 int（非 int / 负值 → 0）。additive 数值字段的宽容解码。
int _jsonNonNegativeInt(Object? raw) {
  if (raw is int && raw >= 0) return raw;
  return 0;
}

Map<String, Object?> _jsonObjectMap(Object? raw) {
  if (raw is! Map) return const <String, Object?>{};
  return <String, Object?>{
    for (final MapEntry<Object?, Object?> e in raw.entries)
      e.key.toString(): e.value,
  };
}

/// 按 `sanitizeTtuFilename(title)` union 的书籍同步 diff 结果。
///
/// 删除由删除传播处理，不在此推断。
class BookSyncDiff {
  const BookSyncDiff({required this.toPull, required this.toPush});

  /// 远端有内容（hasContent==true）∧ 本端无 → 需从远端 pull。
  final Set<String> toPull;

  /// 本端有 ∧ 远端无 → 需推送到远端。
  final Set<String> toPush;
}

/// 按 `sanitizeTtuFilename(title)` union 计算书籍同步 diff。
///
/// [localKeys]          本端书籍的 sanitizeTtuFilename(title) 集合。
/// [remoteKeyHasContent] 远端书籍的 key → hasContent 映射；
///                       只有 hasContent==true 的远端书才进入 [BookSyncDiff.toPull]
///                       （无内容的书跳过，与 orchestrator importRemoteBooks 语义一致）。
BookSyncDiff computeBookSyncDiff({
  required Set<String> localKeys,
  required Map<String, bool> remoteKeyHasContent,
}) {
  final Set<String> toPull = <String>{};
  final Set<String> toPush = <String>{};

  for (final MapEntry<String, bool> entry in remoteKeyHasContent.entries) {
    if (entry.value && !localKeys.contains(entry.key)) {
      toPull.add(entry.key);
    }
  }
  for (final String key in localKeys) {
    if (!remoteKeyHasContent.containsKey(key)) {
      toPush.add(key);
    }
  }

  return BookSyncDiff(toPull: toPull, toPush: toPush);
}

/// 把 EPUB 行里持久化的封面 [coverPath]（通常是 **EPUB 内部相对 href**，如
/// `OEBPS/images/cover.jpg`）解析成磁盘上**存在的绝对文件路径**；没有可用封面
/// 时返回 null。
///
/// 纯函数（除文件存在性探测外无副作用）。host 的 `listBooks` 用它把相对 href 拼到
/// [extractDir] 再判存在——否则相对 href 被当绝对路径 `File(href).existsSync()` 恒
/// false，远端书卡永远只有占位图（TODO-033 #4：远端书籍没封面的根因，
/// TODO-007 只修对了绝对路径的视频侧）。
///
/// 探测顺序与 reader_fushi_source 的封面解析一致：先 [extractDir] + 声明的相对
/// href（去掉前导 `/`），再回退到约定名 `cover.jpg/jpeg/png`，取首个存在者。
/// [coverPath] 本身已是存在的绝对路径时（视频侧 / 旧数据）原样返回。
String? resolveEpubCoverFilePath({
  required String extractDir,
  required String? coverPath,
}) {
  for (final String candidate in _epubCoverCandidates(extractDir, coverPath)) {
    try {
      if (File(candidate).existsSync()) return candidate;
    } catch (_) {
      // 探测失败按不存在处理（与旧实现同口径）。
    }
  }
  return null;
}

/// [resolveEpubCoverFilePath] 的异步形态（同一候选序）：互联 host 的单书封面端点
/// 跑在 host 所在 isolate 上（app 里即 UI isolate），不做同步 stat。
Future<String?> resolveEpubCoverFilePathAsync({
  required String extractDir,
  required String? coverPath,
}) async {
  for (final String candidate in _epubCoverCandidates(extractDir, coverPath)) {
    try {
      if (await File(candidate).exists()) return candidate;
    } catch (_) {
      // 探测失败按不存在处理（与同步形态同口径）。
    }
  }
  return null;
}

/// 封面探测候选（按序取首个存在者）：已是绝对路径的 [coverPath] 原样（视频封面就是
/// 绝对路径），再 [extractDir] + 声明的相对 href（去掉前导 `/`），再约定名
/// `cover.jpg/jpeg/png`。
List<String> _epubCoverCandidates(String extractDir, String? coverPath) {
  final List<String> candidates = <String>[
    if (coverPath != null && coverPath.isNotEmpty) coverPath,
  ];
  if (extractDir.isEmpty) return candidates;
  if (coverPath != null && coverPath.isNotEmpty) {
    String rel = coverPath;
    if (rel.startsWith('/')) rel = rel.substring(1);
    candidates.add(p.join(extractDir, rel));
  }
  for (final String name in const <String>[
    'cover.jpg',
    'cover.jpeg',
    'cover.png',
  ]) {
    candidates.add(p.join(extractDir, name));
  }
  return candidates;
}

/// host 端某本书的阅读进度（TODO-767 跨设备书籍进度同步）。
///
/// 字段照 `reader_positions` 列：[sectionIndex]/[normCharOffset]/[charOffset] 是
/// 阅读器恢复锚（[charOffset] = -1 表示无精确偏移，回退 [normCharOffset] 分数），
/// [updatedAtMs] 是该行 `updatedAt`（epoch 毫秒），跨设备冲突解决「取较新时间戳」用它
/// （见 [resolveBookProgressSync]）。[updatedAtMs] = 0 表示 host 无记录（该书从未读过）。
class RemoteBookProgress {
  const RemoteBookProgress({
    required this.sectionIndex,
    required this.normCharOffset,
    required this.charOffset,
    required this.updatedAtMs,
  });

  final int sectionIndex;
  final int normCharOffset;
  final int charOffset;
  final int updatedAtMs;

  /// host 无该书 `reader_positions` 行时的「空」进度（updatedAtMs=0）。
  static const RemoteBookProgress empty = RemoteBookProgress(
    sectionIndex: 0,
    normCharOffset: 0,
    charOffset: -1,
    updatedAtMs: 0,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'sectionIndex': sectionIndex,
    'normCharOffset': normCharOffset,
    'charOffset': charOffset,
    'updatedAtMs': updatedAtMs,
  };

  static RemoteBookProgress fromJson(Map<String, Object?> json) =>
      RemoteBookProgress(
        sectionIndex: _jsonInt(json['sectionIndex']) ?? 0,
        normCharOffset: _jsonInt(json['normCharOffset']) ?? 0,
        charOffset: _jsonInt(json['charOffset']) ?? -1,
        updatedAtMs: _jsonInt(json['updatedAtMs']) ?? 0,
      );
}

/// 互联漫画源：对端一卷漫画的**页表**（`GET /api/library/manga/<bookKey>/manifest`）。
///
/// 漫画在本仓是 `EpubBooks` 里 `format=='manga'` 的一行，磁盘布局
/// `<extractDir>/{manga.json, images/…}`，**一本 = 一卷**、卷内无章节。所以互联漫画源
/// 把「一本」映射成「一部作品的唯一一章」，页表就是 `manga.json` 的 `pages` 顺序。
///
/// 刻意**不带 OCR 文本框**：mokuro 的 blocks 一卷可达数 MB，而在线漫画阅读器
/// （`MangaFushiPage` 的 onlineChapter 路径）本来就走它自己的在线 OCR 链路。复用对端
/// 已有的 blocks 是独立议题（要动共享阅读器的 OCR 入口），不在本端点契约里。
class RemoteMangaManifest {
  const RemoteMangaManifest({
    required this.bookKey,
    required this.title,
    required this.pages,
    this.readingMode,
    this.chapters = const <RemoteMangaChapterInfo>[],
  });

  /// 对端 `epub_books.bookKey`：既是清单里的身份，也是页图端点的路径段。
  final String bookKey;
  final String title;

  /// 对端该书的按本阅读模式（`'spread'|'webtoon'`；null = 跟随自动判定）。
  final String? readingMode;

  final List<RemoteMangaPageInfo> pages;

  /// 章节式在线漫画（host 的 Mihon / Aidoku 书架条目，BUG-2474）在 host 上**已完整
  /// 下载**的章。非空时 [pages] 为空——页表按章取，走
  /// `/api/library/manga/<bookKey>/chapters/<digest>/manifest`。单卷本地漫画恒为空
  /// （wire 不写键，旧 client 字节不变）。只列已下载的章是刻意的：host 自己也是
  /// 「先下载再读」，没下的章在 host 上同样翻不开，端给对端只会得到一张必然失败的卡。
  final List<RemoteMangaChapterInfo> chapters;

  bool get hasChapters => chapters.isNotEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
    'bookKey': bookKey,
    'title': title,
    if (readingMode != null) 'readingMode': readingMode,
    'pages': <Map<String, Object?>>[
      for (final RemoteMangaPageInfo page in pages) page.toJson(),
    ],
    if (chapters.isNotEmpty)
      'chapters': <Map<String, Object?>>[
        for (final RemoteMangaChapterInfo chapter in chapters) chapter.toJson(),
      ],
  };

  static RemoteMangaManifest fromJson(Map<String, Object?> json) {
    final Object? rawPages = json['pages'];
    final Object? rawChapters = json['chapters'];
    return RemoteMangaManifest(
      bookKey: json['bookKey']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      readingMode: json['readingMode']?.toString(),
      pages: <RemoteMangaPageInfo>[
        if (rawPages is List<Object?>)
          for (final Object? page in rawPages)
            if (page is Map<Object?, Object?>)
              RemoteMangaPageInfo.fromJson(page.cast<String, Object?>()),
      ],
      chapters: <RemoteMangaChapterInfo>[
        if (rawChapters is List<Object?>)
          for (final Object? chapter in rawChapters)
            if (chapter is Map<Object?, Object?>)
              if (RemoteMangaChapterInfo.fromJson(
                    chapter.cast<String, Object?>(),
                  )
                  case final RemoteMangaChapterInfo parsed)
                parsed,
      ],
    );
  }
}

/// [RemoteMangaManifest.chapters] 里的一章：host 书架条目 `chaptersJson` 里的那一条
/// （key / name / number / scanlator / uploadedAt 逐字透传），外加 host 上该章的页数。
///
/// **不带目录摘要**：章目录名 = `sha256(key)[:24]`（`mangaChapterDigest`，引擎与 app
/// 同一份实现），client 拿 [key] 自己算，两端目录名天然一致；wire 上再传一份只是
/// 第二真相源。
class RemoteMangaChapterInfo {
  const RemoteMangaChapterInfo({
    required this.key,
    required this.name,
    required this.pageCount,
    this.number,
    this.scanlator,
    this.uploadedAt,
  });

  /// 源内章节身份（Mihon = url；Aidoku = chapter key）。
  final String key;
  final String name;
  final int pageCount;
  final double? number;
  final String? scanlator;

  /// 上传时刻（毫秒）；未知为 null。
  final int? uploadedAt;

  Map<String, Object?> toJson() => <String, Object?>{
    'key': key,
    'name': name,
    'pageCount': pageCount,
    if (number != null) 'number': number,
    if (_isNonEmpty(scanlator)) 'scanlator': scanlator,
    if (uploadedAt != null && uploadedAt! > 0) 'uploadedAt': uploadedAt,
  };

  /// 缺 key 的条目返回 null（调用方丢弃：没有 key 就没有目录、没有进度锚）。
  static RemoteMangaChapterInfo? fromJson(Map<String, Object?> json) {
    final String key = json['key']?.toString() ?? '';
    if (key.isEmpty) return null;
    final int? uploadedAt = _jsonInt(json['uploadedAt']);
    return RemoteMangaChapterInfo(
      key: key,
      name: json['name']?.toString() ?? '',
      pageCount: _jsonInt(json['pageCount']) ?? 0,
      number: (json['number'] as num?)?.toDouble(),
      scanlator: _jsonString(json['scanlator']),
      uploadedAt: uploadedAt == null || uploadedAt <= 0 ? null : uploadedAt,
    );
  }
}

/// [RemoteMangaManifest] 里的一页。
///
/// [width]/[height] 是 `manga.json` 里 OCR 生产者报告的像素尺寸（**不是**解码图片得
/// 到的），可能缺失（0）——阅读器对在线章节本来就先用中性尺寸 bootstrap、再按真实
/// 字节纠正，所以缺失不影响正确性，只是少一次几何预热。
class RemoteMangaPageInfo {
  const RemoteMangaPageInfo({
    required this.index,
    required this.name,
    this.width = 0,
    this.height = 0,
    this.key,
  });

  /// 0 基页序，同时是页图端点的路径段。
  final int index;

  /// 页图在对端 `images/` 下的正斜杠相对路径。**仅供展示与缓存身份**，client 绝不
  /// 拿它拼路径读盘——取图恒走 [index] 端点，路径解析留在 host 侧那一道穿越守卫里。
  final String name;

  final int width;
  final int height;

  /// 这一页的稳定身份（audit-035）：同一个值 = 同一张页图。对端下载这一章、暂停后
  /// 续跑时按它认已落地的页还算不算数——[index] 只是页序，host 那边源端换了页、
  /// 重排了页，页序照旧。host 现取的在线章报源端页身份（扩展原始图片地址等），已下载
  /// 的章 / 本地卷报页图文件身份；认不出就不报（null），对端续跑不复用这页。旧 host
  /// 不写这个键，旧 client 不读它，wire 双向兼容。
  final String? key;

  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    'name': name,
    if (width > 0) 'width': width,
    if (height > 0) 'height': height,
    if (key != null) 'key': key,
  };

  static RemoteMangaPageInfo fromJson(Map<String, Object?> json) =>
      RemoteMangaPageInfo(
        index: _jsonInt(json['index']) ?? 0,
        name: json['name']?.toString() ?? '',
        width: _jsonInt(json['width']) ?? 0,
        height: _jsonInt(json['height']) ?? 0,
        key: switch (json['key']) {
          final String key when key.isNotEmpty => key,
          _ => null,
        },
      );
}

/// 取页请求里「客户端以为这一页是谁」的查询参数名（HBK-AUDIT-205）：值是
/// [remoteMangaPageKeyDigest]（页表里 [RemoteMangaPageInfo.key] 的摘要）。
///
/// host 在**同一份**页表上核对第 index 页的身份与它相同才回页图，否则回 409
/// （[MangaPageChanged]）。只按页序取图时，host 重启 / 页表缓存被淘汰后重新解析出
/// 一份换了页的表，同一个页序会端出另一页，客户端还按旧身份记账。旧 host 不认这个
/// 参数（照旧按页序回图），旧 client 不带它（host 不核对），wire 双向兼容。
const String kMangaPageKeyQuery = 'pageKey';

/// 页身份 [key] 在取页请求里的形态：sha256 十六进制前 24 位（与章目录摘要同一算法）。
/// 源端页身份多是长 URL、还带 `\u0000` 分隔符，不直接进查询串。
String remoteMangaPageKeyDigest(String key) => mangaChapterDigest(key);

/// 取页请求带的页身份与 host 此刻页表里这一页的身份对不上（HBK-AUDIT-205）：
/// host 那边源端换了页 / 重排了页，客户端手上的页表已过期。端点回 409；客户端
/// 应重取页表再判（换了页就按新页表重开，不能拿这一页当旧表的那一页）。
class MangaPageChanged implements Exception {
  const MangaPageChanged(this.message);

  final String message;

  @override
  String toString() => 'MangaPageChanged: $message';
}

/// 对端不提供互联漫画源（老版本 Fushi，或库服务关着）。
///
/// 与「这本书读不出来」严格分开：前者是**对端能力**问题，出路是让对端升级 / 打开
/// 库服务；后者是这一本的问题，出路是换一本。混成一句「加载失败 + 重试」会让用户对着
/// 一个永远不会成功的按钮反复重试（`OnlineMangaUnavailableReason` 分类的同一教训）。
class MangaInterconnectUnsupported implements Exception {
  const MangaInterconnectUnsupported();

  @override
  String toString() =>
      'MangaInterconnectUnsupported: the paired peer does not serve manga pages';
}

/// 整库书籍进度一次取齐的端点路径（反馈 kM-Gb_Xnu-）。
///
/// 刻意不挂在 `/api/library/books/` 下：老 host 会把 `books/<x>` 当书名去导出 EPUB，
/// 恰好有一本叫这个名字的书时会回一整本书。挂在新路径上，老 host 落进 WebDAV 文件
/// 分支、回 404，client 据此回落逐本 `GET /books/<bookKey>/progress`。
const String kBookProgressBatchPath = '/api/library/book-progress';

/// 「一次交出 host 上全部书的阅读进度」的 host 能力（**可选**，[MangaLibraryHost]
/// 同一范式：装没装看 [LibraryHostModules] 的槽位，没装的 host 让 [kBookProgressBatchPath] 落 404）。
///
/// 反馈 kM-Gb_Xnu-：互联 sweep 的书进度阶段原本每本书一次 `GET /progress`，100 本书
/// 就是 100 次往返，绝大多数书两端早已一致、只是来问一句。这里把读一侧压成一次；
/// 写一侧照旧逐本 `PUT`，只发给真的需要推送的书。
abstract interface class BookProgressBatchHost {
  /// host 书库里**每一本有阅读进度**的书：wire `bookKey` → 进度。
  ///
  /// 与逐本 [FushiLibraryHostService.getBookProgress] 逐字同口径：书不在库、或没有
  /// `reader_positions` 行的书不出现在结果里（逐本端点对它们回
  /// [RemoteBookProgress.empty]），所以 client 把「不在表里」读成 empty 不改变任何判定。
  Future<Map<String, RemoteBookProgress>> getAllBookProgress();
}

/// 互联漫画源的 host 能力（**可选**，与 [FushiLibraryHostService] 分开声明）。
///
/// 分开是本仓对可选能力的既定范式（`AudiobookDelayHost` / `InterconnectServiceConfigHost`
/// / `VideoDeletionHost` 同款）：server 用 `is MangaLibraryHost` 协商，没实现的 host
/// 一律 404 且 `/api/capabilities` 不报 `manga` 位。塞进主接口会把它变成必需能力——
/// 十几个只关心自己那一域的实现（含测试替身）会被迫实现两个与它们无关的方法，而
/// 「这台 host 不供漫画页」本来就是一种合法状态，不该用抛异常的桩来表达。
abstract interface class MangaLibraryHost {
  /// host 端漫画 [bookKey] 的页表（互联漫画源按页在线阅读，不必先下整卷）。
  ///
  /// 该书不存在、不是漫画、或没有可读内容（占位合集 / 缺 `manga.json` / 空页表）时抛
  /// [StateError] → 端点 404。[bookKey] 含路径穿越字符时抛 [ArgumentError]。
  Future<RemoteMangaManifest> mangaManifest(String bookKey);

  /// host 端漫画 [bookKey] 第 [index] 页（0 基）的页图文件。
  ///
  /// 越界、缺文件、或解析出的路径逃出该书 `images/` 目录时抛 [StateError] → 端点 404
  /// （穿越只在 host 侧这一道守卫上判，client 永远不参与路径解析）。
  ///
  /// [expectedKeyDigest] 非 null 时（[kMangaPageKeyQuery]）：第 [index] 页此刻的
  /// 身份（[RemoteMangaPageInfo.key]）的 [remoteMangaPageKeyDigest] 必须等于它，
  /// 认不出身份或不相等都抛 [MangaPageChanged] → 端点 409。
  Future<File> mangaPageFile(
    String bookKey,
    int index, {
    String? expectedKeyDigest,
  });

  /// 章节式在线漫画 [bookKey] 中目录摘要为 [chapterDigest] 的那一章的页表
  /// （BUG-2474）。该章不存在 / 未完整下载 / 该书不是章节式漫画时抛 [StateError] →
  /// 404；[chapterDigest] 不是 24 位十六进制时抛 [ArgumentError]（digest 是路径段，
  /// 判形即穿越守卫）。
  Future<RemoteMangaManifest> mangaChapterManifest(
    String bookKey,
    String chapterDigest,
  );

  /// [mangaChapterManifest] 页表里第 [index] 页的页图文件；判据（含
  /// [expectedKeyDigest]）同 [mangaPageFile]。
  Future<File> mangaChapterPageFile(
    String bookKey,
    String chapterDigest,
    int index, {
    String? expectedKeyDigest,
  });
}

/// 书籍阅读进度跨设备冲突解决（TODO-767）——「取较新时间戳」last-write-wins，
/// 与视频/有声书统一的单维 LWW [resolvePositionLww] 同范式（取较新者；时间戳相等时
/// 取「读得更远」者）。本函数是其双维（sectionIndex + normCharOffset）变体，且胜者
/// 是整条 [RemoteBookProgress] 而非 (位置, 时间戳) 二元组——语义差异故未并入
/// [resolvePositionLww]，合并需单独评审。
///
/// host 收到 client 上报时用它决定是否覆盖已存进度，client 全量 sweep 时用它在 host
/// 真相与本地 `reader_positions` 之间选较新者再 upsert 回本地。纯函数。
///
/// [local]/[remote] 两侧进度。返回胜出的整条进度。两侧时间戳均为 0（都无记录）时
/// 取阅读位置更靠后者（先比 [RemoteBookProgress.sectionIndex] 再比 normCharOffset），
/// 保留 0 时间戳。
RemoteBookProgress resolveBookProgressSync({
  required RemoteBookProgress local,
  required RemoteBookProgress remote,
}) {
  if (remote.updatedAtMs > local.updatedAtMs) return remote;
  if (local.updatedAtMs > remote.updatedAtMs) return local;
  // 时间戳相等（含都为 0）：取阅读位置更靠后者（读得更远者胜），保留该时间戳。
  final bool remoteFurther =
      remote.sectionIndex > local.sectionIndex ||
      (remote.sectionIndex == local.sectionIndex &&
          remote.normCharOffset > local.normCharOffset);
  return remoteFurther ? remote : local;
}

/// 互联书籍进度三方判定的结论（BUG-2506）。
///
/// 互联 live 路径此前是纯「取较新时间戳」LWW（[resolveBookProgressSync]），没有
/// 冲突概念：host 上哪怕只是重开一次书、位置没动，`reader_positions.updatedAt`
/// 也会刷新（它同时是书架「最近阅读」排序键，不能改成位置不变就不刷新），下一轮
/// sweep 就把 client 读到的位置静默盖掉。三方判定用**位置基线**而不是时间戳：
/// 只有两端都偏离上次达成一致的位置、且互不相同，才算真分叉。
enum BookProgressSyncAction {
  /// 两端位置一致（时间戳可不同）：只需把时间戳对齐到较新者并记基线。
  synced,

  /// 只有本端偏离基线：把本端进度推给 host。
  pushLocal,

  /// 只有 host 偏离基线：把 host 进度落回本端。
  applyRemote,

  /// 两端都偏离基线且互不相同：真分叉，谁都不覆盖，交冲突弹窗让用户选。
  conflict,
}

/// 上次两端达成一致的**位置**基线（BUG-2506）：sectionIndex + normCharOffset。
///
/// 落库形态是 `sync_baselines` 表里一个 int（`baseVersion` 列，与云通道的进度
/// 时间戳基线同表不同 dimension），[encode] / [decode] 把两个非负整数打包进 63 位：
/// 高位 sectionIndex、低 32 位 normCharOffset（后者是本 section 内的字符计数，
/// 永远远小于 2^32）。不存时间戳：判定不看它。
class BookProgressBaseline {
  const BookProgressBaseline({
    required this.sectionIndex,
    required this.normCharOffset,
  });

  final int sectionIndex;
  final int normCharOffset;

  static const int _offsetSpan = 1 << 32;

  /// 从一条进度取它的位置基线。
  factory BookProgressBaseline.of(RemoteBookProgress progress) =>
      BookProgressBaseline(
        sectionIndex: progress.sectionIndex < 0 ? 0 : progress.sectionIndex,
        normCharOffset: progress.normCharOffset < 0
            ? 0
            : progress.normCharOffset,
      );

  /// 打包成一个非负 int（供 `sync_baselines.baseVersion`）。
  int encode() => sectionIndex * _offsetSpan + (normCharOffset % _offsetSpan);

  /// [encode] 的逆；负数 / 非法值返回 null（当作没有基线）。
  static BookProgressBaseline? decode(int? raw) {
    if (raw == null || raw < 0) return null;
    return BookProgressBaseline(
      sectionIndex: raw ~/ _offsetSpan,
      normCharOffset: raw % _offsetSpan,
    );
  }

  /// [progress] 是否仍停在这个基线位置。
  bool matches(RemoteBookProgress progress) =>
      progress.sectionIndex == sectionIndex &&
      progress.normCharOffset == normCharOffset;
}

/// 两条进度是否指向同一阅读位置（只比 section + normCharOffset；charOffset 是
/// 同一位置的精确锚坐标，两端测得与否不构成分歧）。
bool sameBookPosition(RemoteBookProgress a, RemoteBookProgress b) =>
    a.sectionIndex == b.sectionIndex && a.normCharOffset == b.normCharOffset;

/// 互联书籍进度的三方判定（BUG-2506）。纯函数。
///
/// - 一端「无记录」（updatedAtMs<=0）→ 另一端直接胜出（不是分叉）；
/// - 两端位置相同 → [BookProgressSyncAction.synced]（调用方只对齐时间戳）；
/// - 没有基线（第一次经三方路径）且两端位置不同 → 无法知道谁动了，按
///   [BookProgressSyncAction.conflict] 交用户（与云通道 SyncManager「无 base 且
///   双边不等 → 冲突」同口径，只发生一次，之后基线就有了）；
/// - 有基线：只一端偏离 → 那端胜出；两端都偏离 → 冲突。
BookProgressSyncAction resolveBookProgressThreeWay({
  required RemoteBookProgress local,
  required RemoteBookProgress remote,
  required BookProgressBaseline? base,
}) {
  final bool localEmpty = local.updatedAtMs <= 0;
  final bool remoteEmpty = remote.updatedAtMs <= 0;
  if (localEmpty && remoteEmpty) return BookProgressSyncAction.synced;
  if (remoteEmpty) return BookProgressSyncAction.pushLocal;
  if (localEmpty) return BookProgressSyncAction.applyRemote;
  if (sameBookPosition(local, remote)) return BookProgressSyncAction.synced;
  if (base == null) return BookProgressSyncAction.conflict;
  final bool localMoved = !base.matches(local);
  final bool remoteMoved = !base.matches(remote);
  if (localMoved && remoteMoved) return BookProgressSyncAction.conflict;
  if (localMoved) return BookProgressSyncAction.pushLocal;
  if (remoteMoved) return BookProgressSyncAction.applyRemote;
  // 两端都「没动」却不相等——基线与两端都不符，理论上不可达；退回取较新者，
  // 不让一条坏基线把这本书永远卡住。
  final RemoteBookProgress winner = resolveBookProgressSync(
    local: local,
    remote: remote,
  );
  return identical(winner, remote)
      ? BookProgressSyncAction.applyRemote
      : BookProgressSyncAction.pushLocal;
}

/// 从远端书清单 [remote] 里剔除本端已存在的书（按 [localBookKeys] 去重）。
///
/// 纯函数。远端书的去重键 = `sanitizeTtuFilename(title)`（与 `EpubBooks.bookKey`
/// 派生一致，由调用方算好后传入 [keyOf]）。本端已有同 key 的书就不再在「配对设备」
/// 区重复展示（TODO-033 #6：远端与本地重复同一本书）。
///
/// host 显式下发的 bookKey（[RemoteBookInfo.bookKey]）也算命中（BUG-3452）：
/// 从对端下载、本机落地键与对端键不同的书（对端书名带 `(2)` 后缀、EPUB 无
/// dc:title…）只在别名表里记着对端键——调用方把别名并进 [localBookKeys]，但只按
/// 书名派生键比对的话，host bookKey 与书名不同源时永远对不上，下载完那张「未下载」
/// 占位卡就一直留在书架上。没带 bookKey（旧 host / 云盘）时不拿原始书名当键比：
/// 书名与 bookKey 不是同一个值域（BUG-2274）。
List<RemoteBookInfo> dedupeRemoteBooks({
  required List<RemoteBookInfo> remote,
  required Set<String> localBookKeys,
  required String Function(String title) keyOf,
}) {
  bool hostKeyIsLocal(RemoteBookInfo book) {
    final String? hostKey = book.bookKey;
    return hostKey != null &&
        hostKey.isNotEmpty &&
        localBookKeys.contains(hostKey);
  }

  return <RemoteBookInfo>[
    for (final RemoteBookInfo book in remote)
      if (!localBookKeys.contains(keyOf(book.title)) && !hostKeyIsLocal(book))
        book,
  ];
}

/// 本端删除墓碑里，对某个远端来源**仍然有效**的键（纯函数）。
///
/// 判据只比**同一台设备的时钟**，不拿对端时间戳和本端时间戳比（两台设备的墙钟可以
/// 差任意多，「host importedAt 晚于本端 deletedAt 就当新书」在 host 时钟超前时会让
/// 刚删的书立刻复活，落后时会把真正重新导入的书永久藏掉）：
///
/// - [sourceAppliesDeletions] = false（媒体服务器等）：这些来源从不执行 Fushi 的删除
///   墓碑，清单里那份只可能是被删的那本的残留——墓碑在就一直藏，本机重新导入时墓碑
///   随之清除。（云盘书库的**书**不走这里：发布墓碑时云通道会把书文件夹一起删掉，
///   只藏未发布的，见 app 侧 `loadPendingRemoteDeletionKeys`。）
/// - [sourceAppliesDeletions] = true（互联 host）：墓碑推给 host 后 host 会真删并写
///   它自己的墓碑，host 之后重新导入同一本时会清掉它的墓碑。所以只藏**还没送达**的
///   墓碑：`deletedAt > deliveredThroughMs`，[deliveredThroughMs] = 本端互联推送基线
///   （`SyncRepository.getDeletionTombstonesPushBaselineMs`，本端时钟、整批推送成功
///   才推进）。送达之后 host 清单里还有这个键，就是 host 删后又重新导入的新书。
///
///   送达瞬间之前取的清单可能还带着它：调用方必须**先**读推送基线、**再**取清单，
///   并且 host 删除成功时要作废远端清单缓存（`InterconnectSyncBackend
///   .remoteLibraryMutationRevision` → `remoteLibraryCacheProvider`），这样「基线已
///   推进」时拿到的清单一定是删除之后取的。
Set<String> pendingRemoteDeletionKeys({
  required Map<String, int> deletedAtByKey,
  required bool sourceAppliesDeletions,
  required int deliveredThroughMs,
}) {
  if (!sourceAppliesDeletions) return deletedAtByKey.keys.toSet();
  return <String>{
    for (final MapEntry<String, int> e in deletedAtByKey.entries)
      if (e.value > deliveredThroughMs) e.key,
  };
}

/// 从远端书清单 [remote] 里剔除本端已「从所有设备删除」且对该来源仍有效的书。
///
/// 纯函数。[deletedKeys] 由 [pendingRemoteDeletionKeys] 给出。墓碑键是本机 bookKey
/// 或别名表里的对端键（`syncDeletionBookKeyOf`），所以 host bookKey 与标题派生键都要
/// 比（同 [dedupeRemoteBooks] 的两路）。
List<RemoteBookInfo> filterOutLocallyDeletedRemoteBooks({
  required List<RemoteBookInfo> remote,
  required Set<String> deletedKeys,
  required String Function(String title) keyOf,
}) {
  if (deletedKeys.isEmpty) return remote;
  bool deletedLocally(RemoteBookInfo book) {
    final String? hostKey = book.bookKey;
    if (hostKey != null &&
        hostKey.isNotEmpty &&
        deletedKeys.contains(hostKey)) {
      return true;
    }
    return deletedKeys.contains(keyOf(book.title));
  }

  return <RemoteBookInfo>[
    for (final RemoteBookInfo book in remote)
      if (!deletedLocally(book)) book,
  ];
}

/// [filterOutLocallyDeletedRemoteBooks] 的视频版：视频墓碑键 = bookUid，远端视频的
/// 稳定身份 [RemoteVideoInfo.id] 就是落地后的 bookUid（与 [dedupeRemoteVideos] 同键）。
List<RemoteVideoInfo> filterOutLocallyDeletedRemoteVideos({
  required List<RemoteVideoInfo> remote,
  required Set<String> deletedKeys,
}) {
  if (deletedKeys.isEmpty) return remote;
  return <RemoteVideoInfo>[
    for (final RemoteVideoInfo video in remote)
      if (!deletedKeys.contains(video.id)) video,
  ];
}

/// 远端视频清单里对端真能经 host 播放的条目（[RemoteVideoInfo.peerPlayable]）。
///
/// 展示 / 播放层专用：远端占位卡、继续观看、合集详情成员、卡片来源跳转都只认它。
/// 同步层（进度 / 播放偏好 sweep、合集收养）读的是未过滤的整份清单（BUG-3875）。
List<RemoteVideoInfo> peerPlayableRemoteVideos(List<RemoteVideoInfo> remote) {
  if (remote.every((RemoteVideoInfo video) => video.peerPlayable)) {
    return remote;
  }
  return <RemoteVideoInfo>[
    for (final RemoteVideoInfo video in remote)
      if (video.peerPlayable) video,
  ];
}

/// 从远端书清单 [remote] 里挑出「本端已有这本书**和它的有声书**，对端也有配套有声书」
/// 的条目，按本端 bookKey 索引——书卡菜单「从对端更新字幕 / 重新下载有声书」的候选。
///
/// 纯函数，与 [remoteAudiobookOnlyCandidates] 互补（同一本书只会落进两者之一）：
/// 那边是本端缺有声书、要补拉；这边是本端已有、host 那份可能更新了（重新转录 /
/// 重新对齐 / 换字幕）要重拉。同 key 多条远端书只取首条（与去重同口径）。
Map<String, RemoteBookInfo> remoteAudiobookRefetchCandidates({
  required List<RemoteBookInfo> remote,
  required Set<String> localBookKeys,
  required Set<String> localAudiobookKeys,
  required String Function(String title) keyOf,
}) {
  final Map<String, RemoteBookInfo> out = <String, RemoteBookInfo>{};
  for (final RemoteBookInfo book in remote) {
    if (!book.hasAudiobook) continue;
    final String key = keyOf(book.title);
    if (!localBookKeys.contains(key)) continue;
    if (!localAudiobookKeys.contains(key)) continue;
    out.putIfAbsent(key, () => book);
  }
  return out;
}

/// 纯 SRT（standalone，无 EPUB 配对）有声书的「从对端更新字幕 / 重新下载」候选：
/// 对端有声书清单 [remote] 里 standalone 且本端已有同 uid SrtBook 的条目，按 uid 索引。
///
/// 纯函数，与 [remoteAudiobookRefetchCandidates] 同义、只是身份换成 uid（standalone
/// 书没有 bookKey）。[excludeUids] 是已经以「下载占位卡」重新挂出的 uid（BUG-2551：
/// 本地音频断链、对端有音频）——那边整本重下即可，这里不再重复给入口，与书卡的
/// 补拉 / 重拉互斥同口径。同 uid 多条只取首条。
Map<String, RemoteAudiobookInfo> remoteStandaloneSrtRefetchCandidates({
  required List<RemoteAudiobookInfo> remote,
  required Set<String> localSrtUids,
  Set<String> excludeUids = const <String>{},
}) {
  final Map<String, RemoteAudiobookInfo> out = <String, RemoteAudiobookInfo>{};
  for (final RemoteAudiobookInfo book in remote) {
    if (!book.isStandaloneSrt || book.identity.isEmpty) continue;
    if (!localSrtUids.contains(book.identity)) continue;
    if (excludeUids.contains(book.identity)) continue;
    out.putIfAbsent(book.identity, () => book);
  }
  return out;
}

/// 从远端书清单 [remote] 里挑出「本端已有这本书、却还没有它的有声书，而对端有配套
/// 有声书」的条目，按本端 bookKey 索引（BUG-2505）。
///
/// 纯函数。这些书被 [dedupeRemoteBooks] 按「本端已有」整条藏掉，远端卡上的下载动作
/// 随之消失；与书配对的 host 有声书 `bookKey` 非空、不满足 standalone 判据，也不会
/// 以独立占位卡出现——「只下到书、没下到有声书」（有声书包拉取失败 / host 后来才配
/// 音）之后书架上就没有任何补拉入口。本函数把这批条目单独挑出来，喂给本地书卡菜单
/// 的「从对端下载有声书」动作。同 key 多条远端书只取首条（与去重同口径）。
Map<String, RemoteBookInfo> remoteAudiobookOnlyCandidates({
  required List<RemoteBookInfo> remote,
  required Set<String> localBookKeys,
  required Set<String> localAudiobookKeys,
  required String Function(String title) keyOf,
}) {
  final Map<String, RemoteBookInfo> out = <String, RemoteBookInfo>{};
  for (final RemoteBookInfo book in remote) {
    if (!book.hasAudiobook) continue;
    final String key = keyOf(book.title);
    if (!localBookKeys.contains(key)) continue;
    if (localAudiobookKeys.contains(key)) continue;
    out.putIfAbsent(key, () => book);
  }
  return out;
}

// ── 视频 ──────────────────────────────────────────────────────────────────────

// [PositionPrefKeys] / [videoRemotePositionPrefKeys] / [audiobookPositionPrefKeys] 住在
// fushi_core（`position_pref_keys.dart`）：host 的进度入库收养（progress-only 记录搬进位置
// 偏好）在 fushi_core 的入库单点里做，要同一份键公式。本库照旧导出它们。

/// 视频远端断点位置 prefs key（TODO-559/653）——单一真相源，host service 与
/// video_fushi_page `_remotePositionPrefKey` 共用同一公式。
///
/// 在线远端视频在 client/host 本地都按稳定 bookUid（= `RemoteVideoInfo.id`）落
/// Drift `preferences` 表。host 自己播放该视频时也用同一 key，故 host 上的这条 prefs
/// 即跨设备进度的真相源。
String videoRemotePositionPrefKey(String bookUid) =>
    videoRemotePositionPrefKeys.positionKey(bookUid);

/// [videoRemotePositionPrefKey] 对应的「最后更新时间」prefs key（epoch 毫秒）。
/// 冲突解决「取较新时间戳」需要它（见 [resolvePositionLww]）。
String videoRemotePositionAtPrefKey(String bookUid) =>
    videoRemotePositionPrefKeys.atKey(bookUid);

/// 远端**播放列表按集**断点位置 prefs key（TODO-885）——单一真相源，host service 与
/// video_fushi_page 共用同一公式。
///
/// 设计：[episodeIndex] == 0 时回退到整书 [videoRemotePositionPrefKey]（与单视频 /
/// 旧 TODO-559 prefs 完全同键，无迁移、向后兼容）；index>0 才用带 `#ep<index>` 后缀的
/// 按集键，各集进度互不干扰。client 恢复某集、host 反查某集进度都用它。
String videoRemotePositionEpisodePrefKey(String bookUid, int episodeIndex) =>
    episodeIndex <= 0
    ? videoRemotePositionPrefKey(bookUid)
    : 'video_remote_position_$bookUid#ep$episodeIndex';

/// [videoRemotePositionEpisodePrefKey] 对应的「最后更新时间」prefs key（epoch 毫秒）。
String videoRemotePositionEpisodeAtPrefKey(String bookUid, int episodeIndex) =>
    episodeIndex <= 0
    ? videoRemotePositionAtPrefKey(bookUid)
    : 'video_remote_position_at_$bookUid#ep$episodeIndex';

/// [videoRemotePositionPrefKey] 的逆：从位置 prefs key 反解出 bookUid，非该 key 返回
/// null。用于全量同步枚举「本地看过的流式视频 uid」（无 VideoBooks 行也有此 prefs，
/// TODO-816 断点①）。时间戳键的排除见 [PositionPrefKeys.idFromPositionKey]。
String? videoUidFromRemotePositionPrefKey(String key) =>
    videoRemotePositionPrefKeys.idFromPositionKey(key);

/// 视频字幕调轴（delayMs）跨设备三件套——键结构与断点三件套同构（复用
/// [PositionPrefKeys]，值语义不同：断点是位置毫秒，这里是可负的调轴毫秒）。
/// 前缀冻结：`video_remote_delay_`。
///
/// 为什么需要（互联远端调轴不持久化 bug）：断点有「本地 prefs + LWW + 上报 host」
/// 三件套，而调轴此前只有 host→client 单向下发（BUG-996）——client 远端播放里调轴
/// 写的是 `VideoBooks.delayMs` 的 UPDATE，但远端视频在 client 无行，静默 0 行写入；
/// 重进又被 host 清单值覆盖归 0。本三件套补上 client 侧持久化与双向 LWW。
const PositionPrefKeys videoRemoteDelayPrefKeys = PositionPrefKeys(
  'video_remote_delay_',
);

/// 视频 [bookUid] 的字幕调轴 prefs key（值 = 调轴毫秒，可负）。client 远端播放与
/// host 本机播放共用同一公式（与断点键空间同范式，TODO-816）。
String videoRemoteDelayPrefKey(String bookUid) =>
    videoRemoteDelayPrefKeys.positionKey(bookUid);

/// [videoRemoteDelayPrefKey] 对应的「最后更新时间」prefs key（epoch 毫秒）。
/// LWW 冲突解决用（见 [resolveDelayLww]）。
String videoRemoteDelayAtPrefKey(String bookUid) =>
    videoRemoteDelayPrefKeys.atKey(bookUid);

/// 字幕调轴统一 clamp 界（±10 分钟，毫秒）。页面滑条 / host 端 PUT 收口共用，
/// 防越界值经互联写进 DB/prefs。
const int kVideoSubtitleDelayLimitMs = 600000;

/// 视频「音轨选择」跨设备三件套（播放偏好同步泛化批）。值 = 轨 id 字符串（同一
/// 文件的轨 id 跨设备同义）；空串 = 未选/已清除（跟随 libmpv 默认）。
const PositionPrefKeys videoRemoteAudioTrackPrefKeys = PositionPrefKeys(
  'video_remote_audio_track_',
);

String videoRemoteAudioTrackPrefKey(String bookUid) =>
    videoRemoteAudioTrackPrefKeys.positionKey(bookUid);

String videoRemoteAudioTrackAtPrefKey(String bookUid) =>
    videoRemoteAudioTrackPrefKeys.atKey(bookUid);

/// 视频「副字幕来源」跨设备三件套（TODO-2837 / 播放偏好同步泛化批）。值 = 四态
/// 编码（本地字幕文件绝对路径 / `embedded:<n>` / `off:` 哨兵）；空串 = 未选。
/// 本地绝对路径在对端解析不到文件时由恢复侧自然跳过（无特例分支）。
const PositionPrefKeys videoRemoteSecondarySubtitlePrefKeys = PositionPrefKeys(
  'video_remote_secondary_subtitle_',
);

String videoRemoteSecondarySubtitlePrefKey(String bookUid) =>
    videoRemoteSecondarySubtitlePrefKeys.positionKey(bookUid);

String videoRemoteSecondarySubtitleAtPrefKey(String bookUid) =>
    videoRemoteSecondarySubtitlePrefKeys.atKey(bookUid);

/// 视频「副字幕独立调轴」跨设备三件套（播放偏好同步泛化批）。值 = 毫秒（可负）；
/// 空串 = 跟随主字幕（null）。「清除回跟随」也是一次带戳写（at 键存活），因此
/// 清除同样跨设备收敛。
const PositionPrefKeys videoRemoteSecondaryDelayPrefKeys = PositionPrefKeys(
  'video_remote_secondary_delay_',
);

String videoRemoteSecondaryDelayPrefKey(String bookUid) =>
    videoRemoteSecondaryDelayPrefKeys.positionKey(bookUid);

String videoRemoteSecondaryDelayAtPrefKey(String bookUid) =>
    videoRemoteSecondaryDelayPrefKeys.atKey(bookUid);

/// 视频「看完标记」跨设备三件套（手动标记已看 / 未看）。值 = 看完时刻 epoch
/// 毫秒；0 = 未看完（带戳 0 = 显式取消过已看）。行上的真相是
/// `VideoBooks.completedAt`，这对键只是它的 LWW 镜像：写入点（
/// `VideoBookRepository.setWatched` / `clearWatchProgress` / 撤销）与行同一事务盖戳，
/// 互联按「严格较新者胜」两端收敛，标记不会被一次同步回退。
const PositionPrefKeys videoRemoteCompletedPrefKeys = PositionPrefKeys(
  'video_remote_completed_',
);

String videoRemoteCompletedPrefKey(String bookUid) =>
    videoRemoteCompletedPrefKeys.positionKey(bookUid);

String videoRemoteCompletedAtPrefKey(String bookUid) =>
    videoRemoteCompletedPrefKeys.atKey(bookUid);

/// 每视频「播放偏好」带戳状态（播放偏好同步泛化批）——互联同步的统一载体。
///
/// 设计准则（用户拍板：**不应该让同步这件事变得困难**）：每个偏好 = (值, 时间戳)
/// 一对，合并 = 逐字段「严格较新时间戳者胜」（[merge]）；两端存储 = 同一
/// `video_remote_*_` prefs 键对；wire = 单一 `/playback` 端点 + 清单内联。新增
/// 一个偏好字段只需：加一对键 + 本类加一对字段 + 写入点盖戳——不再每个偏好开
/// 一条通道。
///
/// 值语义：`null` 值 + `at>0` = 「已显式清除」（如副字幕调轴回跟随），与「从未
/// 设过」（at==0）可区分——清除因此也能跨设备收敛。
class VideoPlaybackSyncState {
  const VideoPlaybackSyncState({
    this.delayMs = 0,
    this.delayAt = 0,
    this.audioTrackId,
    this.audioTrackAt = 0,
    this.secondarySubtitleSource,
    this.secondarySubtitleAt = 0,
    this.secondaryDelayMs,
    this.secondaryDelayAt = 0,
    this.completedAt,
    this.completedMarkedAt = 0,
  });

  /// 主字幕调轴（毫秒，可负；无「清除」语义，0 即中性）。
  final int delayMs;
  final int delayAt;

  /// 音轨 id（null = 未选/清除 → 跟随 libmpv 默认）。
  final String? audioTrackId;
  final int audioTrackAt;

  /// 副字幕来源四态编码（null = 未选；`off:` = 显式关）。
  final String? secondarySubtitleSource;
  final int secondarySubtitleAt;

  /// 副字幕独立调轴（毫秒；null = 跟随主字幕）。
  final int? secondaryDelayMs;
  final int secondaryDelayAt;

  /// 看完标记（epoch 毫秒；null = 未看完；带戳 null = 显式取消过已看）与它的
  /// 标记时刻。值镜像 `VideoBooks.completedAt`，见 [videoRemoteCompletedPrefKeys]。
  final int? completedAt;
  final int completedMarkedAt;

  /// 是否没有任何带戳字段（PUT 空状态没有意义，端点可直接 no-op）。
  bool get isEmpty =>
      delayAt == 0 &&
      audioTrackAt == 0 &&
      secondarySubtitleAt == 0 &&
      secondaryDelayAt == 0 &&
      completedMarkedAt == 0;

  Map<String, Object?> toJson() => <String, Object?>{
    if (delayAt > 0) ...<String, Object?>{
      'delayMs': delayMs,
      'delayAt': delayAt,
    },
    if (audioTrackAt > 0) ...<String, Object?>{
      if (audioTrackId != null) 'audioTrackId': audioTrackId,
      'audioTrackAt': audioTrackAt,
    },
    if (secondarySubtitleAt > 0) ...<String, Object?>{
      if (secondarySubtitleSource != null)
        'secondarySubtitleSource': secondarySubtitleSource,
      'secondarySubtitleAt': secondarySubtitleAt,
    },
    if (secondaryDelayAt > 0) ...<String, Object?>{
      if (secondaryDelayMs != null) 'secondaryDelayMs': secondaryDelayMs,
      'secondaryDelayAt': secondaryDelayAt,
    },
    if (completedMarkedAt > 0) ...<String, Object?>{
      if (completedAt != null) 'completedAt': completedAt,
      'completedMarkedAt': completedMarkedAt,
    },
  };

  static VideoPlaybackSyncState fromJson(Map<String, Object?> json) =>
      VideoPlaybackSyncState(
        delayMs: _jsonInt(json['delayMs']) ?? 0,
        delayAt: _jsonInt(json['delayAt']) ?? 0,
        audioTrackId: _jsonString(json['audioTrackId']),
        audioTrackAt: _jsonInt(json['audioTrackAt']) ?? 0,
        secondarySubtitleSource: _jsonString(json['secondarySubtitleSource']),
        secondarySubtitleAt: _jsonInt(json['secondarySubtitleAt']) ?? 0,
        secondaryDelayMs: _jsonInt(json['secondaryDelayMs']),
        secondaryDelayAt: _jsonInt(json['secondaryDelayAt']) ?? 0,
        completedAt: _jsonInt(json['completedAt']),
        completedMarkedAt: _jsonInt(json['completedMarkedAt']) ?? 0,
      );

  /// 逐字段「严格较新时间戳者胜」合并：[incoming] 某字段 at 严格大于 [held] 才
  /// 覆盖该字段（平局保守持有侧——host 收 PUT 时 held=已存，client 起播决议时
  /// held=host 下发值，与 [resolveDelayLww] 同一平局哲学）。纯函数。
  static VideoPlaybackSyncState merge(
    VideoPlaybackSyncState held,
    VideoPlaybackSyncState incoming,
  ) => VideoPlaybackSyncState(
    delayMs: incoming.delayAt > held.delayAt ? incoming.delayMs : held.delayMs,
    delayAt: incoming.delayAt > held.delayAt ? incoming.delayAt : held.delayAt,
    audioTrackId: incoming.audioTrackAt > held.audioTrackAt
        ? incoming.audioTrackId
        : held.audioTrackId,
    audioTrackAt: incoming.audioTrackAt > held.audioTrackAt
        ? incoming.audioTrackAt
        : held.audioTrackAt,
    secondarySubtitleSource:
        incoming.secondarySubtitleAt > held.secondarySubtitleAt
        ? incoming.secondarySubtitleSource
        : held.secondarySubtitleSource,
    secondarySubtitleAt: incoming.secondarySubtitleAt > held.secondarySubtitleAt
        ? incoming.secondarySubtitleAt
        : held.secondarySubtitleAt,
    secondaryDelayMs: incoming.secondaryDelayAt > held.secondaryDelayAt
        ? incoming.secondaryDelayMs
        : held.secondaryDelayMs,
    secondaryDelayAt: incoming.secondaryDelayAt > held.secondaryDelayAt
        ? incoming.secondaryDelayAt
        : held.secondaryDelayAt,
    completedAt: incoming.completedMarkedAt > held.completedMarkedAt
        ? incoming.completedAt
        : held.completedAt,
    completedMarkedAt: incoming.completedMarkedAt > held.completedMarkedAt
        ? incoming.completedMarkedAt
        : held.completedMarkedAt,
  );

  @override
  bool operator ==(Object other) =>
      other is VideoPlaybackSyncState &&
      other.delayMs == delayMs &&
      other.delayAt == delayAt &&
      other.audioTrackId == audioTrackId &&
      other.audioTrackAt == audioTrackAt &&
      other.secondarySubtitleSource == secondarySubtitleSource &&
      other.secondarySubtitleAt == secondarySubtitleAt &&
      other.secondaryDelayMs == secondaryDelayMs &&
      other.secondaryDelayAt == secondaryDelayAt &&
      other.completedAt == completedAt &&
      other.completedMarkedAt == completedMarkedAt;

  @override
  int get hashCode => Object.hash(
    delayMs,
    delayAt,
    audioTrackId,
    audioTrackAt,
    secondarySubtitleSource,
    secondarySubtitleAt,
    secondaryDelayMs,
    secondaryDelayAt,
    completedAt,
    completedMarkedAt,
  );
}

/// 字幕调轴跨设备冲突解决——「严格较新时间戳者胜」。纯函数。
///
/// 与 [resolvePositionLww] 分开的理由：位置的平局规则「取较大位置（看得更远者胜）」
/// 对调轴没有意义（调轴可负、大小不代表新旧）。调轴的平局（含两侧都无时间戳的旧
/// 数据）保守取 [aDelayMs] 侧——调用方把「平局时应保留的一侧」放 a：host 收 PUT 时
/// a=已存值（仅严格更新才覆盖）；client 起播决议时 a=host 下发值（两侧都无戳 =
/// 本机从未调过，跟随 host，保留 BUG-996 行为）。
({int delayMs, int updatedAtMs}) resolveDelayLww({
  required int aDelayMs,
  required int aUpdatedAtMs,
  required int bDelayMs,
  required int bUpdatedAtMs,
}) => bUpdatedAtMs > aUpdatedAtMs
    ? (delayMs: bDelayMs, updatedAtMs: bUpdatedAtMs)
    : (delayMs: aDelayMs, updatedAtMs: aUpdatedAtMs);

/// 播放位置跨设备冲突解决——「取较新时间戳」last-write-wins（LWW）。
///
/// 视频（TODO-653）与有声书（BUG-471）共用同一实现：历史上
/// `resolveVideoPositionSync` 与 `resolveAudiobookPositionSync` 除注释外逐字节
/// 相同，命名统一轮合并为本函数。纯函数。
///
/// host 收到 client 上报时用它决定是否覆盖已存进度，client 恢复 / 全量 sweep 时
/// 用它在 host 真相与本地 prefs 之间选较新者。旧数据无独立时间戳记 0，被任何带
/// 时间戳的对端进度盖过（向后兼容降级）。
///
/// [localPositionMs]/[localUpdatedAtMs] 一侧；[remotePositionMs]/[remoteUpdatedAtMs]
/// 另一侧。返回胜出的 (位置, 更新时间)。两侧时间戳均为 0（都无记录）时返回较大位置
/// （看/听得更远者胜），保留该时间戳。
///
/// 关系脚注（本轮未并入，合并需单独评审）：书籍进度 [resolveBookProgressSync] 是
/// 同范式的双维（sectionIndex + normCharOffset）变体；云通道
/// `SyncManager._determineSyncDirection` 是同范式的方向枚举变体（返回同步方向而非
/// 胜者值，且带存储网格量化 tie-break）。
({int positionMs, int updatedAtMs}) resolvePositionLww({
  required int localPositionMs,
  required int localUpdatedAtMs,
  required int remotePositionMs,
  required int remoteUpdatedAtMs,
}) {
  if (remoteUpdatedAtMs > localUpdatedAtMs) {
    return (positionMs: remotePositionMs, updatedAtMs: remoteUpdatedAtMs);
  }
  if (localUpdatedAtMs > remoteUpdatedAtMs) {
    return (positionMs: localPositionMs, updatedAtMs: localUpdatedAtMs);
  }
  // 时间戳相等（含都为 0）：取较大位置（看/听得更远者胜），保留该时间戳。
  final int winnerPos = localPositionMs >= remotePositionMs
      ? localPositionMs
      : remotePositionMs;
  return (positionMs: winnerPos, updatedAtMs: localUpdatedAtMs);
}

/// 旧名兼容：视频进度 LWW 已并入 [resolvePositionLww]。
@Deprecated(
  '已并入 resolvePositionLww（与 resolveAudiobookPositionSync 逐字节相同），请改用新名',
)
({int positionMs, int updatedAtMs}) resolveVideoPositionSync({
  required int localPositionMs,
  required int localUpdatedAtMs,
  required int remotePositionMs,
  required int remoteUpdatedAtMs,
}) => resolvePositionLww(
  localPositionMs: localPositionMs,
  localUpdatedAtMs: localUpdatedAtMs,
  remotePositionMs: remotePositionMs,
  remoteUpdatedAtMs: remoteUpdatedAtMs,
);

/// host 接收对端时间戳时允许的「未来」余量：超过 host 当前时刻 + 本值的时间戳视为
/// 设备时钟错误。不截断的话，一台时钟走快的设备写下的戳会在所有 LWW 比较里永远
/// 胜出，之后任何端的正常写入都盖不过它（BUG-3367）。
const int kSyncFutureStampToleranceMs = 5 * 60 * 1000;

/// 把对端上报的时间戳 [atMs] 截到 `nowMs + kSyncFutureStampToleranceMs`。纯函数。
int capFutureSyncStamp(int atMs, {required int nowMs}) {
  final int cap = nowMs + kSyncFutureStampToleranceMs;
  return atMs > cap ? cap : atMs;
}

/// host 已存时间戳 [storedAtMs] 在比较时的有效值：超出未来余量的旧毒戳（截断规则
/// 上线前写入的）不可信，按 0（「无时间戳」）参与比较，让下一次正常上报直接覆盖、
/// 自愈；正常戳原样返回。纯函数。
int trustedStoredSyncStamp(int storedAtMs, {required int nowMs}) =>
    storedAtMs > nowMs + kSyncFutureStampToleranceMs ? 0 : storedAtMs;

/// [capFutureSyncStamp] 的 SQLite 表达式版：[expr] 是一个非 NULL 整数列 / 表达式，
/// 结果与 Dart 版逐值相同（同一个 [kSyncFutureStampToleranceMs]）。给只能写成
/// SQL 的 LWW 合并用（备份合并，BUG-5612），口径不另定义。
String capFutureSyncStampSql(String expr, {required int nowMs}) =>
    'MIN($expr, ${nowMs + kSyncFutureStampToleranceMs})';

/// [trustedStoredSyncStamp] 的 SQLite 表达式版：超出未来余量的毒戳按 0，其余原样。
/// [expr] 是一个非 NULL 整数列 / 表达式。
String trustedStoredSyncStampSql(String expr, {required int nowMs}) =>
    '(CASE WHEN $expr > ${nowMs + kSyncFutureStampToleranceMs} '
    'THEN 0 ELSE $expr END)';

/// 书进度的「可信戳」视图：只把 [RemoteBookProgress.updatedAtMs] 换成
/// [trustedStoredSyncStamp]（超限毒戳按 0），其余字段原样。戳本来可信时原样返回
/// 同一个对象。比较前用它，书籍通道才与视频 / 有声书同样能自愈毒戳（BUG-3367 的
/// 书籍版）。纯函数。
RemoteBookProgress withTrustedStoredStamp(
  RemoteBookProgress p, {
  required int nowMs,
}) {
  final int trusted = trustedStoredSyncStamp(p.updatedAtMs, nowMs: nowMs);
  if (trusted == p.updatedAtMs) return p;
  return RemoteBookProgress(
    sectionIndex: p.sectionIndex,
    normCharOffset: p.normCharOffset,
    charOffset: p.charOffset,
    updatedAtMs: trusted,
  );
}

/// 书进度的上报戳截到 `nowMs + kSyncFutureStampToleranceMs`（[capFutureSyncStamp]），
/// 其余字段原样；未超限时原样返回同一个对象。纯函数。
RemoteBookProgress withCappedStamp(RemoteBookProgress p, {required int nowMs}) {
  final int capped = capFutureSyncStamp(p.updatedAtMs, nowMs: nowMs);
  if (capped == p.updatedAtMs) return p;
  return RemoteBookProgress(
    sectionIndex: p.sectionIndex,
    normCharOffset: p.normCharOffset,
    charOffset: p.charOffset,
    updatedAtMs: capped,
  );
}

/// 互联 live 写入（书进度 / 视频位置 / 有声书位置 `PUT`）的结果（BUG-4431）。
/// wire 值即枚举名。
enum LiveWriteResult {
  /// host 已按上报值落库。
  applied,

  /// 上报值与 host 已存值相同，没有可写的（host 值即为两端一致的值）。
  unchanged,

  /// 无前置条件的旧口径 LWW 下，上报值被 host 已存的较新值胜过，未写。
  stale,

  /// host 没有该条目（书 / 有声书 / 视频不在库，也没有它的 progress-only 记录），未写。
  /// 回执带 [kLiveProgressOnlyLimitReachedKey] = 是 client 要求建记录、但 host 记录数已到
  /// [kProgressOnlyRecordLimit]。
  missing,

  /// 上报带的前置条件与 host 此刻的值不符（判定后对端又改过），未写；端点回 409。
  preconditionFailed,
}

/// 新 host 在 live 位置端点（三个位置 `GET` / `PUT` 与批量书进度 `GET`）的响应上
/// 宣告新写入契约的头（BUG-4431）。值恒为 `1`；旧 host 不发此头，client 据此走兼容层。
const String kLiveWriteHeader = 'X-Fushi-Live-Write';

/// 视频 / 有声书位置 `PUT` 请求体里的可选前置条件键：host 当前位置必须是其中之一。
const String kLiveExpectedPositionsKey = 'expectedPositionsMs';

/// 书进度 `PUT` 请求体里的可选前置条件键：`[{sectionIndex, normCharOffset}, ...]`。
const String kLiveExpectedBookProgressKey = 'expected';

/// 书进度 / 有声书位置 / 视频位置 `PUT` 请求体里的可选键（bool）：host 库里没有这个条目时，
/// 替 client 建一条 progress-only 记录（[ProgressOnlyHost]）。只有跑过合格判定的新 client
/// 才发；旧 host 不认、照旧回 missing / 404。
const String kLiveCreateProgressOnlyKey = 'createProgressOnly';

/// live 写入回执里的可选键（bool，只在 true 时出现）：result 是 missing 是因为 host 的
/// progress-only 记录已到 [kProgressOnlyRecordLimit]，不是 host 没这个条目。旧 client 不认，
/// 照旧按 missing 处理。
const String kLiveProgressOnlyLimitReachedKey = 'progressOnlyLimitReached';

/// 解析 `PUT` 体里的 [kLiveCreateProgressOnlyKey]：缺省 / null → false；不是 bool → 抛
/// [FormatException]（端点回 400）。
bool parseLiveCreateProgressOnly(Object? raw) => switch (raw) {
  null => false,
  final bool v => v,
  _ => throw const FormatException('createProgressOnly must be a bool'),
};

bool _limitReachedOf(Map<Object?, Object?> json) =>
    json[kLiveProgressOnlyLimitReachedKey] == true;

LiveWriteResult? _liveWriteResultOf(Object? raw) {
  if (raw is! String) return null;
  for (final LiveWriteResult r in LiveWriteResult.values) {
    if (r.name == raw) return r;
  }
  return null;
}

/// 视频 / 有声书位置 live 写入的回执：结果 + host 写后的当前值（BUG-4431）。
class LivePositionWriteOutcome {
  const LivePositionWriteOutcome({
    required this.result,
    required this.positionMs,
    required this.updatedAtMs,
    this.progressOnlyLimitReached = false,
  });

  final LiveWriteResult result;
  final int positionMs;
  final int updatedAtMs;

  /// 见 [kLiveProgressOnlyLimitReachedKey]。
  final bool progressOnlyLimitReached;

  Map<String, Object?> toJson() => <String, Object?>{
    'result': result.name,
    'positionMs': positionMs,
    'positionUpdatedAtMs': updatedAtMs,
    if (progressOnlyLimitReached) kLiveProgressOnlyLimitReachedKey: true,
  };

  /// 解析失败（非 Map、缺字段、`result` 未知）返回 null，不抛；调用方按「未确认」处理。
  static LivePositionWriteOutcome? tryParse(Object? json) {
    if (json is! Map) return null;
    final LiveWriteResult? result = _liveWriteResultOf(json['result']);
    final Object? pos = json['positionMs'];
    final Object? at = json['positionUpdatedAtMs'];
    if (result == null || pos is! num || at is! num) return null;
    return LivePositionWriteOutcome(
      result: result,
      positionMs: pos.toInt(),
      updatedAtMs: at.toInt(),
      progressOnlyLimitReached: _limitReachedOf(json),
    );
  }
}

/// 书进度 live 写入的回执：结果 + host 写后的当前进度（BUG-4431）。
class LiveBookProgressWriteOutcome {
  const LiveBookProgressWriteOutcome({
    required this.result,
    required this.current,
    this.progressOnlyLimitReached = false,
  });

  final LiveWriteResult result;
  final RemoteBookProgress current;

  /// 见 [kLiveProgressOnlyLimitReachedKey]。
  final bool progressOnlyLimitReached;

  Map<String, Object?> toJson() => <String, Object?>{
    'result': result.name,
    'progress': current.toJson(),
    if (progressOnlyLimitReached) kLiveProgressOnlyLimitReachedKey: true,
  };

  /// 解析失败（非 Map、缺 `progress`、`result` 未知）返回 null，不抛。
  static LiveBookProgressWriteOutcome? tryParse(Object? json) {
    if (json is! Map) return null;
    final LiveWriteResult? result = _liveWriteResultOf(json['result']);
    final Object? progress = json['progress'];
    if (result == null || progress is! Map) return null;
    return LiveBookProgressWriteOutcome(
      result: result,
      current: RemoteBookProgress.fromJson(progress.cast<String, Object?>()),
      progressOnlyLimitReached: _limitReachedOf(json),
    );
  }
}

/// 可选 host 能力：带结果回执与前置条件的 live 写入（BUG-4431）。与
/// [MangaLibraryHost] 同范式，装没装看 [LibraryHostModules] 的槽位；没装的 host 端点照旧回 200 空体、
/// 不发 [kLiveWriteHeader]。
///
/// [createProgressOnly]（[kLiveCreateProgressOnlyKey]）：host 库里没有这个条目时是否替
/// client 建 progress-only 记录。只有同时实现 [ProgressOnlyHost] 的 host 才看它；已有记录
/// 的键不论它真假都照常更新（规则见 [ProgressOnlyHost]）。
abstract interface class LivePositionWriteHost {
  /// [expectedPositionsMs] 非 null 时是前置条件：host 当前位置不在其中 →
  /// [LiveWriteResult.preconditionFailed]，不写。判定口径见 [resolveLivePositionWrite]。
  Future<LivePositionWriteOutcome> putVideoPositionChecked(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
    List<int>? expectedPositionsMs,
    bool createProgressOnly = false,
  });

  /// 有声书版；host 无该有声书（也无它的记录）→ [LiveWriteResult.missing]。
  Future<LivePositionWriteOutcome> putAudiobookPositionChecked(
    String identity,
    int positionMs,
    int updatedAtMs, {
    List<int>? expectedPositionsMs,
    bool createProgressOnly = false,
  });

  /// 书进度版；host 无该书（也无它的记录）→ [LiveWriteResult.missing]。判定口径见
  /// [resolveLiveBookProgressWrite]。
  Future<LiveBookProgressWriteOutcome> putBookProgressChecked(
    String bookKey,
    RemoteBookProgress progress, {
    List<BookProgressBaseline>? expected,
    bool createProgressOnly = false,
  });
}

// ── progress-only 记录（设计稿 docs/specs/2026-11-28-progress-only-books-design.md）──

/// `/api/capabilities` 的 `liveLibrary` 里声明 [ProgressOnlyHost] 的能力位（书 / 有声书 /
/// 视频三种）。老 host 无此位 → client 不把本机独有的有声书 / 视频算进进度 sweep，并在同步
/// 报告里提示升级对端。
const String kLiveLibraryProgressOnlyCapability = 'progressOnly';

/// 一台 host 最多存多少条 progress-only 记录（三种合计，约 2 MB）。到了上限，新建请求回
/// missing + [kLiveProgressOnlyLimitReachedKey]；已有记录照常更新。
const int kProgressOnlyRecordLimit = 20000;

/// 有声书 / 视频 progress-only 记录的批量读端点：`GET <path>?kind=audiobook|video` →
/// `{"positions": {key: {"positionMs": int, "positionUpdatedAtMs": int}}}`。
///
/// 挂在新前缀上（与 [kBookProgressBatchPath] 同理）：老 host 落进 WebDAV 文件分支回 404，
/// 不会把它当成某个条目的子路由。client 只在 host 报了 [kLiveLibraryProgressOnlyCapability]
/// 时才请求。
const String kProgressOnlyPositionsPath =
    '/api/library/progress-only-positions';

/// [kProgressOnlyPositionsPath] 回包里位置表的键。
const String kProgressOnlyPositionsKey = 'positions';

/// 管理页列出的一条 progress-only 记录的种类。
enum ProgressOnlyRecordKind {
  book('book'),
  audiobook('audiobook'),
  video('video'),

  /// 在线源章节式漫画的每章状态（v184，一部作品一条）。
  mangaChapters('manga_chapters');

  const ProgressOnlyRecordKind(this.wireValue);

  final String wireValue;

  /// 播放位置表里对应的种类；书 / 在线漫画 → null（它们的记录在各自的表里）。
  ProgressOnlyPositionKind? get positionKind => switch (this) {
    ProgressOnlyRecordKind.book => null,
    ProgressOnlyRecordKind.audiobook => ProgressOnlyPositionKind.audiobook,
    ProgressOnlyRecordKind.video => ProgressOnlyPositionKind.video,
    ProgressOnlyRecordKind.mangaChapters => null,
  };

  /// [wireValue] 的逆；不认识的值返回 null。
  static ProgressOnlyRecordKind? fromWire(String? value) {
    for (final ProgressOnlyRecordKind kind in ProgressOnlyRecordKind.values) {
      if (kind.wireValue == value) return kind;
    }
    return null;
  }
}

/// 管理页的一行：一条 progress-only 记录。书记录带 [sectionIndex] / [normCharOffset]，
/// 有声书 / 视频记录带 [positionMs]，在线漫画记录带 [title] / [chapterCount] /
/// [readChapterCount]。
class ProgressOnlyRecordInfo {
  const ProgressOnlyRecordInfo({
    required this.kind,
    required this.key,
    required this.updatedAtMs,
    required this.createdAtMs,
    this.sectionIndex,
    this.normCharOffset,
    this.positionMs,
    this.title,
    this.chapterCount,
    this.readChapterCount,
  });

  final ProgressOnlyRecordKind kind;

  /// wire 身份（书键 / 有声书 bookKey / 视频 bookUid / 在线漫画书架键）。
  final String key;
  final int updatedAtMs;
  final int createdAtMs;
  final int? sectionIndex;
  final int? normCharOffset;
  final int? positionMs;

  /// 在线漫画：client 上报的作品名（可能为空串：老数据 / client 没给）。
  final String? title;

  /// 在线漫画：记着状态的章数 / 其中读完的章数。
  final int? chapterCount;
  final int? readChapterCount;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.wireValue,
    'key': key,
    'updatedAtMs': updatedAtMs,
    'createdAtMs': createdAtMs,
    if (sectionIndex != null) 'sectionIndex': sectionIndex,
    if (normCharOffset != null) 'normCharOffset': normCharOffset,
    if (positionMs != null) 'positionMs': positionMs,
    if (title != null) 'title': title,
    if (chapterCount != null) 'chapterCount': chapterCount,
    if (readChapterCount != null) 'readChapterCount': readChapterCount,
  };
}

/// 可选 host 能力：替配对 client 记住 host 库里**没有**的条目的进度（progress-only 记录）。
///
/// 场景：同一本本地书 / 有声书 / 视频留在几台 client 上，host 不存文件。契约：
/// - **只按请求建**：live 写入带 [kLiveCreateProgressOnlyKey] 才建记录（client 只对合格的
///   本地内容条目发）；已有记录的键任何 client 都能更新。判定与真条目同一个函数
///   （[resolveLiveBookProgressWrite] / [resolveLivePositionWrite]），前置条件照常生效。
/// - **上限** [kProgressOnlyRecordLimit]：到了上限新建回 missing +
///   [kLiveProgressOnlyLimitReachedKey]。
/// - **收养**：真条目进了 host 库，记录在入库的同一事务里搬进真条目的进度并删掉（fushi_core
///   `adoptProgressOnly*`），任何已提交状态下一个键不会两边都有。
/// - **与删除无关**：client 删条目不碰记录，记录也不否决任何删除；不过期。只有管理页显式删除
///   （[deleteProgressOnlyRecord]）或收养会让它消失。
///
/// 与 [MangaLibraryHost] 同范式：server 用 `is` 协商能力位 [kLiveLibraryProgressOnlyCapability]，
/// 不实现的 host（含各测试替身）行为与从前一致。
abstract interface class ProgressOnlyHost {
  /// 记录总数上限（[kProgressOnlyRecordLimit]）。
  int get progressOnlyRecordLimit;

  /// [kind] 的全部播放位置记录：key → 位置（[kProgressOnlyPositionsPath]）。
  Future<Map<String, ({int positionMs, int updatedAtMs})>>
  getProgressOnlyPositions(ProgressOnlyPositionKind kind);

  /// [kind] / [key] 这一条播放位置记录；没有 → null（视频位置端点在 host 没这个视频时用）。
  Future<({int positionMs, int updatedAtMs})?> getProgressOnlyPosition(
    ProgressOnlyPositionKind kind,
    String key,
  );

  /// 全部记录（管理页），新改的在前。
  Future<List<ProgressOnlyRecordInfo>> listProgressOnlyRecords();

  /// 删掉一条记录（管理页，用户确认过）；返回是否真删了一行。
  Future<bool> deleteProgressOnlyRecord(
    ProgressOnlyRecordKind kind,
    String key,
  );
}

/// 解析位置 `PUT` 请求体的 [kLiveExpectedPositionsKey]：缺省 / null → null（不设
/// 前置条件）；不是全为整数的数组 → 抛 [FormatException]（端点回 400）。
List<int>? parseLiveExpectedPositionsMs(Object? raw) {
  if (raw == null) return null;
  if (raw is! List) {
    throw const FormatException('expectedPositionsMs must be an int array');
  }
  return <int>[
    for (final Object? e in raw)
      if (e is int)
        e
      else
        throw const FormatException('expectedPositionsMs must be an int array'),
  ];
}

/// 解析书进度 `PUT` 请求体的 [kLiveExpectedBookProgressKey]：缺省 / null → null；
/// 元素不是带整数 `sectionIndex` 与 `normCharOffset` 的对象 → 抛 [FormatException]。
List<BookProgressBaseline>? parseLiveExpectedBookProgress(Object? raw) {
  if (raw == null) return null;
  const FormatException bad = FormatException(
    'expected must be an array of {sectionIndex, normCharOffset}',
  );
  if (raw is! List) throw bad;
  return <BookProgressBaseline>[
    for (final Object? e in raw)
      if (e is Map && e['sectionIndex'] is int && e['normCharOffset'] is int)
        BookProgressBaseline(
          sectionIndex: e['sectionIndex'] as int,
          normCharOffset: e['normCharOffset'] as int,
        )
      else
        throw bad,
  ];
}

/// host 位置写入（视频 / 有声书 `PUT`）的唯一判定口径（BUG-4431）。纯函数。
///
/// - 上报位置 clamp 0，上报戳截到 `now + 余量`；已存超限毒戳按 0 比较。
/// - [expectedPositionsMs] 非 null（新 client 带前置条件）：host 当前位置不在其中 →
///   [LiveWriteResult.preconditionFailed]；命中时**不按戳拒收**（写入方已核对过 host
///   此刻的值，时钟偏慢的设备也不该被拒），落库戳取 `max(上报戳, 已存可信戳 + 1)`，
///   保证 host 戳单调前进；同位置且已存戳可信、上报戳不新 → [LiveWriteResult.unchanged]。
///   已存毒戳一定被改写成可信戳。
/// - null（旧 client）：沿用 [resolvePositionLww]；胜者是 host 已存值时按上报位置是否
///   相同回 [LiveWriteResult.unchanged] / [LiveWriteResult.stale]，否则
///   [LiveWriteResult.applied]。
///
/// 返回的 `next` 是 host 写后应处的值（未写时即 [current]）。
({LiveWriteResult result, ({int positionMs, int updatedAtMs}) next})
resolveLivePositionWrite({
  required ({int positionMs, int updatedAtMs}) current,
  required int positionMs,
  required int updatedAtMs,
  required List<int>? expectedPositionsMs,
  required int nowMs,
}) {
  final int inPos = positionMs < 0 ? 0 : positionMs;
  final int inTs = capFutureSyncStamp(updatedAtMs, nowMs: nowMs);
  final int curTs = trustedStoredSyncStamp(current.updatedAtMs, nowMs: nowMs);
  final bool stampTrusted = curTs == current.updatedAtMs;
  if (expectedPositionsMs != null) {
    if (!expectedPositionsMs.contains(current.positionMs)) {
      return (result: LiveWriteResult.preconditionFailed, next: current);
    }
    if (inPos == current.positionMs &&
        stampTrusted &&
        inTs <= current.updatedAtMs) {
      return (result: LiveWriteResult.unchanged, next: current);
    }
    return (
      result: LiveWriteResult.applied,
      next: (
        positionMs: inPos,
        updatedAtMs: capFutureSyncStamp(
          inTs > curTs ? inTs : curTs + 1,
          nowMs: nowMs,
        ),
      ),
    );
  }
  final ({int positionMs, int updatedAtMs}) winner = resolvePositionLww(
    localPositionMs: current.positionMs,
    localUpdatedAtMs: curTs,
    remotePositionMs: inPos,
    remoteUpdatedAtMs: inTs,
  );
  if (winner.positionMs == current.positionMs && winner.updatedAtMs == curTs) {
    return (
      result: inPos == current.positionMs
          ? LiveWriteResult.unchanged
          : LiveWriteResult.stale,
      next: current,
    );
  }
  return (result: LiveWriteResult.applied, next: winner);
}

/// host 书进度写入（`PUT /api/library/books/<bookKey>/progress`）的唯一判定口径
/// （BUG-4431）。纯函数；书不在库的 [LiveWriteResult.missing] 由调用方判。
///
/// 与 [resolveLivePositionWrite] 同构：前置条件用 [BookProgressBaseline.matches]；
/// 命中时 [LiveWriteResult.unchanged] 要求 section / normCharOffset / **charOffset**
/// 三者都相同且已存戳可信、上报戳不新——同位置只差 charOffset 时照样写，host 才拿得到
/// 精确锚点。无前置条件时沿用 [resolveBookProgressSync]（可信戳视图 vs 截戳上报）。
({LiveWriteResult result, RemoteBookProgress next})
resolveLiveBookProgressWrite({
  required RemoteBookProgress current,
  required RemoteBookProgress incoming,
  required List<BookProgressBaseline>? expected,
  required int nowMs,
}) {
  final RemoteBookProgress inP = RemoteBookProgress(
    sectionIndex: incoming.sectionIndex < 0 ? 0 : incoming.sectionIndex,
    normCharOffset: incoming.normCharOffset < 0 ? 0 : incoming.normCharOffset,
    charOffset: incoming.charOffset,
    updatedAtMs: capFutureSyncStamp(incoming.updatedAtMs, nowMs: nowMs),
  );
  final int curTs = trustedStoredSyncStamp(current.updatedAtMs, nowMs: nowMs);
  final bool stampTrusted = curTs == current.updatedAtMs;
  if (expected != null) {
    if (!expected.any((BookProgressBaseline b) => b.matches(current))) {
      return (result: LiveWriteResult.preconditionFailed, next: current);
    }
    if (sameBookPosition(inP, current) &&
        inP.charOffset == current.charOffset &&
        stampTrusted &&
        inP.updatedAtMs <= current.updatedAtMs) {
      return (result: LiveWriteResult.unchanged, next: current);
    }
    return (
      result: LiveWriteResult.applied,
      next: RemoteBookProgress(
        sectionIndex: inP.sectionIndex,
        normCharOffset: inP.normCharOffset,
        charOffset: inP.charOffset,
        updatedAtMs: capFutureSyncStamp(
          inP.updatedAtMs > curTs ? inP.updatedAtMs : curTs + 1,
          nowMs: nowMs,
        ),
      ),
    );
  }
  final RemoteBookProgress trustedCurrent = withTrustedStoredStamp(
    current,
    nowMs: nowMs,
  );
  final RemoteBookProgress winner = resolveBookProgressSync(
    local: trustedCurrent,
    remote: inP,
  );
  // 胜者是 host 已存那份（可信戳视图）就不写：不能把毒戳视图的 0 戳写回库。胜者是
  // 上报那份时仍与**原始** current 逐字段比较（含原始戳）。
  if (identical(winner, trustedCurrent) ||
      (sameBookPosition(winner, current) &&
          winner.charOffset == current.charOffset &&
          winner.updatedAtMs == current.updatedAtMs)) {
    return (
      result: sameBookPosition(inP, current)
          ? LiveWriteResult.unchanged
          : LiveWriteResult.stale,
      next: current,
    );
  }
  return (result: LiveWriteResult.applied, next: winner);
}

/// 互联播放位置（视频 / 有声书）的三方判定（BUG-3367）。纯函数。
///
/// 与书籍进度 [resolveBookProgressThreeWay]（BUG-2506）同口径，只是位置是单维
/// 毫秒：此前这里是纯「取较新时间戳」（[resolvePositionLww]），两台设备在两次同步
/// 之间各自看 / 听过同一条目时，后同步的一端会被静默盖掉，用户毫无察觉。判定看的
/// 是**位置基线**（上次两端达成一致的位置，`sync_baselines` 一行），不看时间戳：
/// - 一端「无记录」（updatedAtMs<=0，含没带时间戳的旧数据）→ 另一端直接胜出；
/// - 两端位置相同 → [BookProgressSyncAction.synced]（调用方只对齐时间戳）；
/// - 没有基线且两端位置不同 → [BookProgressSyncAction.conflict] 交用户（BUG-4435，
///   与书籍同口径）。不比较两台设备各自的墙钟：时钟偏快的一端会静默盖掉另一端的
///   真实进度。升级首轮不会因此批量弹冲突——存量基线由按 host 分槽的领养
///   （`ensureBaselinesAdopted`，BUG-4434）搬到新作用域；只有从未记过基线的条目
///   （多 host、从备份恢复的新设备、新配对的 host）首次两端不等时问一次；
/// - 有基线：只一端偏离 → 那端胜；两端都偏离 → [BookProgressSyncAction.conflict]，
///   谁都不覆盖。
///
/// 结论枚举复用 [BookProgressSyncAction]：四个结论的含义与书籍完全相同。
BookProgressSyncAction resolvePlaybackPositionThreeWay({
  required ({int positionMs, int updatedAtMs}) local,
  required ({int positionMs, int updatedAtMs}) remote,
  required int? basePositionMs,
}) {
  final bool localEmpty = local.updatedAtMs <= 0;
  final bool remoteEmpty = remote.updatedAtMs <= 0;
  if (localEmpty && remoteEmpty) {
    // 两端都没有时间戳（旧数据）：沿用 LWW 的平局规则「取较远位置」。
    if (local.positionMs == remote.positionMs) {
      return BookProgressSyncAction.synced;
    }
    return local.positionMs > remote.positionMs
        ? BookProgressSyncAction.pushLocal
        : BookProgressSyncAction.applyRemote;
  }
  if (remoteEmpty) return BookProgressSyncAction.pushLocal;
  if (localEmpty) return BookProgressSyncAction.applyRemote;
  if (local.positionMs == remote.positionMs) {
    return BookProgressSyncAction.synced;
  }
  if (basePositionMs == null) return BookProgressSyncAction.conflict;
  final bool localMoved = local.positionMs != basePositionMs;
  final bool remoteMoved = remote.positionMs != basePositionMs;
  if (localMoved && remoteMoved) return BookProgressSyncAction.conflict;
  if (localMoved) return BookProgressSyncAction.pushLocal;
  return BookProgressSyncAction.applyRemote;
}

// ── 有声书进度（BUG-471）──────────────────────────────────────────────────────

/// 有声书播放位置 pref key（毫秒）——单一真相源，host service 与
/// `AudiobookRepository._kPositionMsKeyPrefix` 共用同一公式。
String audiobookPositionPrefKey(String bookKey) =>
    audiobookPositionPrefKeys.positionKey(bookKey);

/// [audiobookPositionPrefKey] 对应的「最后更新时间」pref key（epoch 毫秒）——与
/// `AudiobookRepository._kPositionAtMsKeyPrefix` 同公式。冲突解决「取较新时间戳」用它。
String audiobookPositionAtPrefKey(String bookKey) =>
    audiobookPositionPrefKeys.atKey(bookKey);

/// 有声书调轴三件套（互联完整支持批次）——键结构与断点三件套同构。值键
/// `audiobook_delay_<identity>` 是既有冻结键（`AudiobookRepository._kDelayMsKeyPrefix`
/// 同公式）；时间戳键 `audiobook_delay_at_<identity>` 为 LWW 新增（repo 的
/// `updateDelayMs` 现同步盖戳）。identity = srt-backed 的 bookKey / 纯 SRT 的 uid，
/// 与断点键空间同一身份约定。
const PositionPrefKeys audiobookDelayPrefKeys = PositionPrefKeys(
  'audiobook_delay_',
);

/// 有声书 [identity] 的调轴 pref key（值 = 毫秒，可负）。
String audiobookDelayPrefKey(String identity) =>
    audiobookDelayPrefKeys.positionKey(identity);

/// [audiobookDelayPrefKey] 对应的「最后更新时间」pref key（epoch 毫秒；LWW 用）。
String audiobookDelayAtPrefKey(String identity) =>
    audiobookDelayPrefKeys.atKey(identity);

/// [audiobookPositionPrefKey] 的逆：从位置 pref key 反解出 bookKey，非该 key 返回
/// null。用于全量同步枚举「本地有有声书播放进度的 bookKey」。时间戳键的排除见
/// [PositionPrefKeys.idFromPositionKey]。
String? audiobookKeyFromPositionPrefKey(String key) =>
    audiobookPositionPrefKeys.idFromPositionKey(key);

/// 旧名兼容：有声书进度 LWW（BUG-471）已并入 [resolvePositionLww]。
@Deprecated('已并入 resolvePositionLww（与 resolveVideoPositionSync 逐字节相同），请改用新名')
({int positionMs, int updatedAtMs}) resolveAudiobookPositionSync({
  required int localPositionMs,
  required int localUpdatedAtMs,
  required int remotePositionMs,
  required int remoteUpdatedAtMs,
}) => resolvePositionLww(
  localPositionMs: localPositionMs,
  localUpdatedAtMs: localUpdatedAtMs,
  remotePositionMs: remotePositionMs,
  remoteUpdatedAtMs: remoteUpdatedAtMs,
);

/// host 视频容器内封字幕轨的清单条目（[RemoteVideoInfo.embeddedSubtitleTracks]
/// 的元素）：[streamIndex]/[codec] 定位轨道，[isText] 区分文本轨与图形轨，
/// [url]/[fileName] 是 client 侧下载该轨转出文本时的定位与落地名。
class RemoteVideoEmbeddedSubtitleTrack {
  const RemoteVideoEmbeddedSubtitleTrack({
    required this.streamIndex,
    required this.codec,
    this.language,
    this.title,
    this.isText = true,
    this.url,
    this.fileName,
    this.containerTrackOrdinal,
    this.isExternalFile = false,
    this.isDefault = false,
  });

  /// 服务端定位该轨用的流号：Fushi host 是 ffmpeg `-map 0:s:N` 的字幕相对序号，
  /// Jellyfin / Emby 是 `MediaStreams[].Index`（**全局**流号，视频/音频也占号）。
  /// 两者语义不同，只能原样回传给同一 host 下载；容器内选轨用 [containerTrackOrdinal]。
  final int streamIndex;
  final String codec;
  final String? language;
  final String? title;
  final bool isText;
  final String? url;
  final String? fileName;

  /// 该轨在**容器内字幕轨**里的 0 基序号（按 demux 顺序、含图形轨、不含外挂文件），
  /// 与 libmpv `tracks.subtitle` 去掉 auto/no 后的下标同构——服务器抽不出该轨时
  /// （兼容层无字幕端点，BUG-2590）播放页据此把它交给 libmpv 自绘。
  /// null = 旧 host / 未换算，调用方按 [streamIndex] 兜底（Fushi host 两者同值）。
  final int? containerTrackOrdinal;

  /// 该轨是独立的字幕文件、**不在**播放流的容器里（Jellyfin/Emby 的外挂字幕、
  /// 在线源扩展 `Video.subtitleTracks` 的 WebVTT 链接）。true 时服务器/站点下载失败
  /// 不得回落到「交给 libmpv 自绘」（BUG-2590）：libmpv 正在 demux 的流里没有这条轨，
  /// 按 [streamIndex] 去选只会选中另一条不相干的内嵌轨。
  final bool isExternalFile;

  /// 服务端把这条轨标成**默认**（Jellyfin / Emby `MediaStreams[].IsDefault`，即容器
  /// disposition default 或服务器上设的默认）。起播时 app 的字幕语言偏好没命中任何轨
  /// 才按它自动挂（反馈 wCQIR4Pvz9，见 `pickRemoteStartupSubtitleTrack`）。
  final bool isDefault;

  Map<String, Object?> toJson() => <String, Object?>{
    'streamIndex': streamIndex,
    'codec': codec,
    if (_isNonEmpty(language)) 'language': language,
    if (_isNonEmpty(title)) 'title': title,
    'isText': isText,
    if (_isNonEmpty(url)) 'url': url,
    if (_isNonEmpty(fileName)) 'fileName': fileName,
    if (containerTrackOrdinal != null)
      'containerTrackOrdinal': containerTrackOrdinal,
    if (isExternalFile) 'isExternalFile': true,
    if (isDefault) 'isDefault': true,
  };

  RemoteVideoEmbeddedSubtitleTrack copyWith({String? url, String? fileName}) =>
      RemoteVideoEmbeddedSubtitleTrack(
        streamIndex: streamIndex,
        codec: codec,
        language: language,
        title: title,
        isText: isText,
        url: url ?? this.url,
        fileName: fileName ?? this.fileName,
        containerTrackOrdinal: containerTrackOrdinal,
        isExternalFile: isExternalFile,
        isDefault: isDefault,
      );

  static RemoteVideoEmbeddedSubtitleTrack fromJson(Map<String, Object?> json) =>
      RemoteVideoEmbeddedSubtitleTrack(
        streamIndex: _jsonInt(json['streamIndex']) ?? -1,
        codec: json['codec']?.toString() ?? '',
        language: _jsonString(json['language']),
        title: _jsonString(json['title']),
        isText: json['isText'] != false,
        url: _jsonString(json['url']),
        fileName: _jsonString(json['fileName']),
        containerTrackOrdinal: _jsonInt(json['containerTrackOrdinal']),
        isExternalFile: json['isExternalFile'] == true,
        isDefault: json['isDefault'] == true,
      );
}

/// host 上某一集的一条**外挂字幕文件**（`/streamurl` 的 `sidecarSubtitles[]`，
/// 反馈 -CaVsioFhG）。
///
/// [fileName] 只是 basename（目录结构留在 host），同时是下载选择子：client 用
/// `GET .../subtitle?sidecar=<fileName>` 取这一条（[kVideoSidecarSubtitleQueryParam]）。
/// [format] 是小写扩展名（`srt` / `ass` / `ssa` / `vtt`），决定解析器。
/// [language] 是文件名里视频 stem 与扩展名之间的标记（`ep01.ja.srt` → `ja`），没有
/// 标记时为 null。[isDefault] = 这一条就是旧单值字段 `subtitleFileName` /
/// `subtitleUrl` 指的那条（host 的默认字幕）。[url] 与 [RemoteVideoStreamUrls.subtitleUrl]
/// 同口径：只说明 host 怎么定位它，client 实际按自己的 api base 拼请求。
class RemoteVideoSidecarSubtitle {
  const RemoteVideoSidecarSubtitle({
    required this.fileName,
    required this.format,
    this.language,
    this.sizeBytes,
    this.isDefault = false,
    this.url,
  });

  final String fileName;
  final String format;
  final String? language;
  final int? sizeBytes;
  final bool isDefault;
  final String? url;

  Map<String, Object?> toJson() => <String, Object?>{
    'fileName': fileName,
    'format': format,
    if (_isNonEmpty(language)) 'language': language,
    if (sizeBytes != null) 'sizeBytes': sizeBytes,
    if (isDefault) 'isDefault': true,
    if (_isNonEmpty(url)) 'url': url,
  };

  /// 坏条目（没有文件名 / 文件名带路径分隔符 / 格式缺失）返回 null，调用方丢弃。
  static RemoteVideoSidecarSubtitle? fromJson(Object? value) {
    if (value is! Map) return null;
    final String fileName = value['fileName']?.toString().trim() ?? '';
    if (fileName.isEmpty || fileName.contains('/') || fileName.contains(r'\')) {
      return null;
    }
    final String format = (value['format']?.toString() ?? '')
        .trim()
        .toLowerCase();
    if (format.isEmpty) return null;
    return RemoteVideoSidecarSubtitle(
      fileName: fileName,
      format: format,
      language: _jsonString(value['language']),
      sizeBytes: _jsonInt(value['sizeBytes']),
      isDefault: value['isDefault'] == true,
      url: _jsonString(value['url']),
    );
  }
}

/// 解析 `sidecarSubtitles` 数组（缺失 / 非数组 → 空表，坏条目丢弃）。
List<RemoteVideoSidecarSubtitle> _jsonSidecarSubtitles(Object? value) =>
    <RemoteVideoSidecarSubtitle>[
      if (value case final List<Object?> items)
        for (final Object? item in items)
          ?RemoteVideoSidecarSubtitle.fromJson(item),
    ];

/// 远端播放列表中的一集（TODO-885）。
///
/// **铁律：只带 [index]+[title]，绝不带 host 端文件 path**——path 是 host 本地绝对
/// 路径，client 无意义且会泄露 host 文件结构。client 持 (bookUid, episodeIndex) 向
/// server 请求该集的流式 url / 字幕，server 端按 `playlistJson[episodeIndex].path`
/// 反查真实文件（DB-only，沿用既有「绝不接受外部传入 path」安全契约）。
class RemoteVideoEpisode {
  const RemoteVideoEpisode({required this.index, required this.title});

  /// 该集在 `VideoBooks.playlistJson` 数组里的下标（= client 请求时传的 episodeIndex）。
  final int index;

  /// 集标题（来自 m3u8 `#EXTINF` 解析，或回退文件名）。
  final String title;

  Map<String, Object?> toJson() => <String, Object?>{
    'index': index,
    'title': title,
  };

  static RemoteVideoEpisode fromJson(Map<String, Object?> json) =>
      RemoteVideoEpisode(
        index: _jsonInt(json['index']) ?? 0,
        title: json['title']?.toString() ?? '',
      );
}

/// host 实时视频的清单条目（只读，不同步——视频文件通常过大，不走同步管道）。
///
/// [id] 即 `VideoBooks.bookUid`，从文件名派生的稳定字符串（如 `video/my_film`
/// 或 `video/playlist/series`）。host 服务用 id 反查 DB 行拿真实路径，client
/// 持 id 请求流式传输时 **host 只做 DB 查询，绝不接受外部传入的文件路径**。
///
/// [sizeBytes] 对单视频是当前集文件大小（字节）；播放列表取第一集大小；
///             文件不存在或无法 stat 时为 null。
/// [durationMs] DB 无 duration 列，此字段留给后续任务由 ffprobe/libmpv 填充；
///              目前恒为 null（占位）。
/// [hasSubtitle] host 能找到可下载/可查词的文本字幕时为 true；
///               包括当前集 sidecar 或容器内封文本轨，不包括 PGS/DVD 等图形轨。
/// [subtitleFileName] host 找到的 sidecar 字幕文件名（含真实扩展名），供 client
///                    下载到本地临时文件时保留 `.ass/.ssa/.vtt/.srt` 解析语义。
///                    内封字幕的临时下载名在 [RemoteVideoEmbeddedSubtitleTrack.fileName]。
class RemoteVideoInfo {
  const RemoteVideoInfo({
    required this.id,
    required this.title,
    this.sizeBytes,
    this.hasSubtitle = false,
    this.subtitleFileName,
    this.embeddedSubtitleTracks = const <RemoteVideoEmbeddedSubtitleTrack>[],
    this.durationMs,
    this.hasCover = false,
    this.coverUrl,
    this.coverPath,
    this.seriesCoverUrl,
    this.positionMs = 0,
    this.positionUpdatedAtMs = 0,
    this.delayMs = 0,
    this.delayUpdatedAtMs = 0,
    this.audioTrackId,
    this.audioTrackUpdatedAtMs = 0,
    this.secondarySubtitleSource,
    this.secondarySubtitleUpdatedAtMs = 0,
    this.secondaryDelayMs,
    this.secondaryDelayUpdatedAtMs = 0,
    this.completedAt,
    this.completedMarkedAtMs = 0,
    this.episodes = const <RemoteVideoEpisode>[],
    this.currentEpisode = 0,
    this.tags = const <String>[],
    this.tagsAddedAt = const <String, int>{},
    this.tagTombstones = const <String, int>{},
    this.collection,
    this.importedAt,
    this.fileName,
    this.sectionKey,
    this.peerPlayable = true,
    this.locked = false,
    this.stream,
  });

  final String id;
  final String title;

  /// 这个文件在 host 上的**生效分栏**（`s<N>` / `extras`；BUG-5084）。
  ///
  /// host 的合集分栏 = 手动分栏 → 手动季集指定 → 文件名派生（引擎
  /// `loadCollectionSections`，拍板台 iR6ccUys9H），前两张覆盖表只在 host 本机。
  /// client 只拿得到 [fileName]（basename）去派生，认不出 host 上钉到 PV·特典的
  /// 短篇，也看不到只写在 host 父目录上的季号——所以由 host 按同一入口算好下发，
  /// client 的合集详情页 / 剧集面板直接用它（[collectionGroupKey]）。
  ///
  /// wire：`sectionKey`，只在非空时写；解析时形状不合法（[isValidCollectionSectionKey]）
  /// 按缺省处理。null = 旧 host / 非互联来源，client 照旧按 [parseName] 派生；旧
  /// client 不认识该键、按旧行为派生。
  final String? sectionKey;

  /// client 侧这一集的分栏键：host 下发了生效分栏就用它，否则按 [parseName]
  /// 派生（与本机文件名派生同一判据）。
  String get collectionGroupKey =>
      sectionKey ?? collectionGroupKeyForFilename(parseName);

  /// 对端能否经 host 播放 / 下载这一条（host 有没有媒体字节可给）。
  ///
  /// 「host 有哪些视频」是同步层的事实，「对端能不能远程播放它」是展示 / 播放层的
  /// 属性，两者不共用一份被过滤过的清单（BUG-3875）：网络流书（Netflix / YouTube
  /// 网页视频、直链、rtsp）与 `.strm` 流指针 host 照常列出——两端都有的同一条的
  /// 进度 / 播放偏好 / 合集归属仍靠这份清单同步——但标 false，库页 / 首页 / 合集
  /// 详情 / 卡片来源跳转经 [peerPlayableRemoteVideos] 不给它出远端占位卡（host
  /// 的 `/streamurl` 对它恒 404）。
  ///
  /// wire：只在 false 时写 `peerPlayable: false`；缺省 = true，旧 host（不带该键）
  /// 与改动前逐字节同行为；旧 client 不认识该键，按旧行为照常列出。
  final bool peerPlayable;

  /// host 上这部作品被用户「上锁」（拍板台 qiqSbvdxrk，v171）。上锁标记本身经
  /// 标签清单同步，但只落到本机已有的宿主上；对端还没下载的条目只能靠这一位知道
  /// ——client 本次会话没解锁时不给它出远端占位卡 / 「继续」/ 活动行。additive：
  /// 只在 true 时写键，旧 host 不带 = 未上锁，旧 client 忽略。
  final bool locked;

  /// 流媒体书（「粘贴 URL 导入」/ 网页视频站，[isSyncableStreamVideo]）的重开信息：
  /// URL + 重开规格 + host 拥有时刻。client 据此在本机落一本同 uid 的流媒体书，行两端
  /// 都有之后进度 / 播放偏好 sweep 照常接管（拍板台 Z2OhxAjKVv）。其余条目恒 null。
  ///
  /// wire：`stream: {url, spec?, addedAt?}`，只在非 null 时写；旧 client 不认识该键。
  final RemoteStreamVideoEntry? stream;

  /// host 视频文件的**文件名**（只取 basename，绝不带目录——目录结构仍留在 host）。
  ///
  /// host 刮削会把 `VideoBooks.title` 改写成分集标题（`video_metadata_database_store`
  /// 的 `updateVideoBookTitle`），之后 [title] 不再是文件名：client 按标题解析季号 /
  /// 集号（合集详情页分季、本地与远端同集归并）就全部落空，几十集挤成一列
  /// （BUG-3613）。host 本机这些判据读的是文件路径，故把同一份输入的文件名下发，
  /// 两端用同一判据。null = 旧 host / 网络流 / 非互联来源，调用方回落 [title]。
  final String? fileName;

  /// 季号 / 集号解析的输入：有文件名用文件名，否则回落标题（媒体服务器标题是
  /// `剧名 S01E02 集名`，旧 host 标题默认即文件名）。
  String get parseName => _isNonEmpty(fileName) ? fileName! : title;
  final int? sizeBytes;
  final bool hasSubtitle;
  final String? subtitleFileName;
  final List<RemoteVideoEmbeddedSubtitleTrack> embeddedSubtitleTracks;
  final int? durationMs;
  final bool hasCover;
  final String? coverUrl;
  final String? coverPath;

  /// 所属剧的海报地址（仅媒体服务器的单集填写；其余来源恒 null）。
  /// [coverUrl] 对单集是截图，剧 / 合集卡片应优先用本字段。只在 client
  /// 本地由服务器条目派生，不进 wire。
  final String? seriesCoverUrl;

  /// 远端播放列表的剧集（TODO-885）。空 = 单视频（向后兼容）；length>1 = 多集播放列表。
  final List<RemoteVideoEpisode> episodes;

  /// 默认起播集下标（= host 端 `VideoBooks.currentEpisode`）。单视频恒 0。
  final int currentEpisode;

  /// 该视频在 host 端的标签名列表（TODO-1165）。标签每设备本地，只传名；
  /// client 下载后 getOrCreateTagByName + addTagToVideoBook 重建映射。
  final List<String> tags;

  /// tags 稳健档 LWW：标签「名→加入戳」（下载端 mergeRemoteVideoTags 用，云清单携带）。
  /// 空 = 旧端未带（退化为按 [tags] 名单只增）。
  final Map<String, int> tagsAddedAt;

  /// tags 稳健档 LWW：标签移除墓碑「名→移除戳」（跨端传播删除/改名、防复活）。
  final Map<String, int> tagTombstones;

  /// 该视频在 host 端的主合集归属（多端库联合视图 §2.3 任务5.1；null = 散卡）。
  /// 远端占位卡据此归进对应合集行（UI 批任务 10）。
  final RemoteCollectionMembership? collection;

  /// host 端 `VideoBooks.importedAt`（epoch 毫秒；null = 旧 host 不带该字段）。
  ///
  /// 缺了它，client 的视频首页「最近添加」行结构上就只能是本地条目——远端占位没有
  /// 入库时刻，既排不进时间序也判不出是不是在窗口内，于是「互联」在首页只兑现了
  /// 一半（继续观看有远端、最近添加没有）。同理 [_groupVideos] 只能给远端造一个
  /// 负数假 importedAt 来占位排序。
  ///
  /// 旧 host 不带 → null → 与改动前逐字节同行为（不进「最近添加」、排序回落假值）。
  final int? importedAt;

  /// 是否为多集远端播放列表（≥2 集）。client UI 据此渲染集数角标 + 切集面板。
  bool get isPlaylist => episodes.length > 1;

  /// host 端记录的该视频上次播放断点（毫秒，TODO-653 跨设备视频进度同步）。
  ///
  /// 视频远端是 host/client 模型——client 不存视频、只从 host 流式播放——故进度的
  /// 唯一真相源是 host，落 host 自己的 `video_remote_position_<bookUid>` prefs（与
  /// host 本地播放该视频时同一键空间，见 video_fushi_page `_remotePositionPrefKey`）。
  /// 0 表示无记录（从头）。
  final int positionMs;

  /// [positionMs] 的最后更新时间（epoch 毫秒）。跨设备冲突解决用「取较新时间戳」
  /// （last-write-wins by timestamp），与有声书进度的 `_determineSyncDirection`
  /// 同范式。0 表示无记录。
  final int positionUpdatedAtMs;

  /// host 端该视频的字幕时序偏移（毫秒，可负；BUG-996）。设备无关的纯时序设置，
  /// 跨端语义一致 → 远端播放时应用，使桌面设的字幕调轴在手机跟随。取值为 host 端
  /// `video_remote_delay_` prefs（带戳，client 上报 / host 本机调轴写入）与旧
  /// `VideoBooks.delayMs`（无戳记 0）经 [resolveDelayLww] 的胜者。
  final int delayMs;

  /// [delayMs] 的最后更新时间（epoch 毫秒）。跨设备冲突解决「严格较新者胜」
  /// （[resolveDelayLww]）。0 = 旧 host 未带 / 从未有人带戳调过轴（client 侧视为
  /// 「host 无新主张」，本机带戳值即胜）。
  final int delayUpdatedAtMs;

  /// host 端该视频的音轨偏好（系列级 ?? 本集 `VideoBooks.audioTrackId`，schema v52
  /// 同系列音轨记忆；null = host 没选过 → client 跟随 libmpv 默认轨）。同一文件的
  /// 轨 id 跨设备同义，client 本机没选过音轨时按它起播（远端音轨持久化 bug 的
  /// host→client 半边；client 自己的选择落本地 prefs、优先于此值）。
  final String? audioTrackId;

  /// [audioTrackId] 的最后更新时刻（播放偏好同步泛化批；LWW）。0 = 无带戳记录
  /// （值来自系列级/row 基底）。
  final int audioTrackUpdatedAtMs;

  /// host 端副字幕来源四态编码 + 时刻（TODO-2837 副字幕入同步通道）。值可能是
  /// host 本机的绝对路径——对端恢复时文件不存在自然跳过（无特例分支）。
  final String? secondarySubtitleSource;
  final int secondarySubtitleUpdatedAtMs;

  /// host 端副字幕独立调轴 + 时刻（null = 跟随主字幕；带戳 null = 显式清除过）。
  final int? secondaryDelayMs;
  final int secondaryDelayUpdatedAtMs;

  /// 清单字段 → 播放偏好带戳状态（client 起播 LWW 决议 / sweep 的 host 侧读数）。
  VideoPlaybackSyncState get playback => VideoPlaybackSyncState(
    delayMs: delayMs,
    delayAt: delayUpdatedAtMs,
    audioTrackId: audioTrackId,
    audioTrackAt: audioTrackUpdatedAtMs,
    secondarySubtitleSource: secondarySubtitleSource,
    secondarySubtitleAt: secondarySubtitleUpdatedAtMs,
    secondaryDelayMs: secondaryDelayMs,
    secondaryDelayAt: secondaryDelayUpdatedAtMs,
    completedAt: completedAt,
    completedMarkedAt: completedMarkedAtMs,
  );

  /// host 端该视频的「看完」时刻（epoch 毫秒；null = 未看完）。client 剧集面板的
  /// 看完角标（Jellyfin played 勾）数据源——此前远端集无口径恒无标记。
  final int? completedAt;

  /// [completedAt] 最后一次被手动标记 / 取消的时刻（LWW 戳；0 = 从未带戳标过，
  /// 旧 host 不下发）。client sweep 据此与本地看完标记逐字段收敛。
  final int completedMarkedAtMs;

  bool get hasDisplayCover =>
      hasCover || _isNonEmpty(coverUrl) || _isNonEmpty(coverPath);

  /// 只换断点（[positionMs] / [positionUpdatedAtMs]）的副本，其余字段原样。
  ///
  /// 客户端展示远端条目时把清单快照里的 host 断点与本机库断点取较新者
  /// （BUG-4303，见 app 侧 `withLocalRemoteVideoPositions`）用。
  RemoteVideoInfo withPosition({
    required int positionMs,
    required int positionUpdatedAtMs,
  }) => RemoteVideoInfo(
    id: id,
    title: title,
    sizeBytes: sizeBytes,
    hasSubtitle: hasSubtitle,
    subtitleFileName: subtitleFileName,
    embeddedSubtitleTracks: embeddedSubtitleTracks,
    durationMs: durationMs,
    hasCover: hasCover,
    coverUrl: coverUrl,
    coverPath: coverPath,
    seriesCoverUrl: seriesCoverUrl,
    positionMs: positionMs,
    positionUpdatedAtMs: positionUpdatedAtMs,
    delayMs: delayMs,
    delayUpdatedAtMs: delayUpdatedAtMs,
    audioTrackId: audioTrackId,
    audioTrackUpdatedAtMs: audioTrackUpdatedAtMs,
    secondarySubtitleSource: secondarySubtitleSource,
    secondarySubtitleUpdatedAtMs: secondarySubtitleUpdatedAtMs,
    secondaryDelayMs: secondaryDelayMs,
    secondaryDelayUpdatedAtMs: secondaryDelayUpdatedAtMs,
    completedAt: completedAt,
    completedMarkedAtMs: completedMarkedAtMs,
    episodes: episodes,
    currentEpisode: currentEpisode,
    tags: tags,
    tagsAddedAt: tagsAddedAt,
    tagTombstones: tagTombstones,
    collection: collection,
    importedAt: importedAt,
    fileName: fileName,
    sectionKey: sectionKey,
    peerPlayable: peerPlayable,
    locked: locked,
    stream: stream,
  );

  Map<String, Object?> toJson() => <String, Object?>{
    'id': id,
    'title': title,
    if (sizeBytes != null) 'sizeBytes': sizeBytes,
    'hasSubtitle': hasSubtitle,
    if (_isNonEmpty(subtitleFileName)) 'subtitleFileName': subtitleFileName,
    if (embeddedSubtitleTracks.isNotEmpty)
      'embeddedSubtitleTracks': <Map<String, Object?>>[
        for (final RemoteVideoEmbeddedSubtitleTrack track
            in embeddedSubtitleTracks)
          track.toJson(),
      ],
    if (durationMs != null) 'durationMs': durationMs,
    if (hasDisplayCover) 'hasCover': true,
    if (_isNonEmpty(coverUrl)) 'coverUrl': coverUrl,
    if (positionMs > 0) 'positionMs': positionMs,
    if (positionUpdatedAtMs > 0) 'positionUpdatedAtMs': positionUpdatedAtMs,
    if (delayMs != 0) 'delayMs': delayMs,
    if (delayUpdatedAtMs > 0) 'delayUpdatedAtMs': delayUpdatedAtMs,
    if (_isNonEmpty(audioTrackId)) 'audioTrackId': audioTrackId,
    if (audioTrackUpdatedAtMs > 0)
      'audioTrackUpdatedAtMs': audioTrackUpdatedAtMs,
    if (_isNonEmpty(secondarySubtitleSource))
      'secondarySubtitleSource': secondarySubtitleSource,
    if (secondarySubtitleUpdatedAtMs > 0)
      'secondarySubtitleUpdatedAtMs': secondarySubtitleUpdatedAtMs,
    if (secondaryDelayMs != null) 'secondaryDelayMs': secondaryDelayMs,
    if (secondaryDelayUpdatedAtMs > 0)
      'secondaryDelayUpdatedAtMs': secondaryDelayUpdatedAtMs,
    if (completedAt != null) 'completedAt': completedAt,
    if (completedMarkedAtMs > 0) 'completedMarkedAtMs': completedMarkedAtMs,
    if (importedAt != null) 'importedAt': importedAt,
    // 单视频（episodes <=1）向后兼容：不写 episodes/currentEpisode 键。
    if (episodes.length > 1) ...<String, Object?>{
      'episodes': <Map<String, Object?>>[
        for (final RemoteVideoEpisode ep in episodes) ep.toJson(),
      ],
      if (currentEpisode > 0) 'currentEpisode': currentEpisode,
    },
    if (tags.isNotEmpty) 'tags': tags,
    if (tagsAddedAt.isNotEmpty) 'tagsAddedAt': tagsAddedAt,
    if (tagTombstones.isNotEmpty) 'tagTombstones': tagTombstones,
    if (collection != null) 'collection': collection!.toJson(),
    if (_isNonEmpty(fileName)) 'fileName': fileName,
    if (_isNonEmpty(sectionKey)) 'sectionKey': sectionKey,
    if (!peerPlayable) 'peerPlayable': false,
    if (locked) 'locked': true,
    if (stream != null) kRemoteStreamVideoWireKey: stream!.toJson(),
  };

  RemoteVideoInfo copyWith({
    bool? hasCover,
    String? coverUrl,
    String? coverPath,
    String? seriesCoverUrl,
    String? subtitleFileName,
    List<RemoteVideoEmbeddedSubtitleTrack>? embeddedSubtitleTracks,
    int? positionMs,
    int? positionUpdatedAtMs,
    int? delayMs,
    int? delayUpdatedAtMs,
    String? audioTrackId,
    int? audioTrackUpdatedAtMs,
    String? secondarySubtitleSource,
    int? secondarySubtitleUpdatedAtMs,
    int? secondaryDelayMs,
    int? secondaryDelayUpdatedAtMs,
    int? completedAt,
    int? completedMarkedAtMs,
    RemoteCollectionMembership? collection,
    bool? locked,
  }) => RemoteVideoInfo(
    id: id,
    title: title,
    sizeBytes: sizeBytes,
    hasSubtitle: hasSubtitle,
    subtitleFileName: subtitleFileName ?? this.subtitleFileName,
    embeddedSubtitleTracks:
        embeddedSubtitleTracks ?? this.embeddedSubtitleTracks,
    durationMs: durationMs,
    hasCover: hasCover ?? this.hasCover,
    coverUrl: coverUrl ?? this.coverUrl,
    coverPath: coverPath ?? this.coverPath,
    seriesCoverUrl: seriesCoverUrl ?? this.seriesCoverUrl,
    positionMs: positionMs ?? this.positionMs,
    positionUpdatedAtMs: positionUpdatedAtMs ?? this.positionUpdatedAtMs,
    delayMs: delayMs ?? this.delayMs,
    delayUpdatedAtMs: delayUpdatedAtMs ?? this.delayUpdatedAtMs,
    audioTrackId: audioTrackId ?? this.audioTrackId,
    audioTrackUpdatedAtMs: audioTrackUpdatedAtMs ?? this.audioTrackUpdatedAtMs,
    secondarySubtitleSource:
        secondarySubtitleSource ?? this.secondarySubtitleSource,
    secondarySubtitleUpdatedAtMs:
        secondarySubtitleUpdatedAtMs ?? this.secondarySubtitleUpdatedAtMs,
    secondaryDelayMs: secondaryDelayMs ?? this.secondaryDelayMs,
    secondaryDelayUpdatedAtMs:
        secondaryDelayUpdatedAtMs ?? this.secondaryDelayUpdatedAtMs,
    completedAt: completedAt ?? this.completedAt,
    completedMarkedAtMs: completedMarkedAtMs ?? this.completedMarkedAtMs,
    episodes: episodes,
    currentEpisode: currentEpisode,
    tags: tags,
    tagsAddedAt: tagsAddedAt,
    tagTombstones: tagTombstones,
    collection: collection ?? this.collection,
    importedAt: importedAt,
    fileName: fileName,
    sectionKey: sectionKey,
    peerPlayable: peerPlayable,
    locked: locked ?? this.locked,
    stream: stream,
  );

  static RemoteVideoInfo fromJson(Map<String, Object?> json) {
    final String? coverUrl = _jsonString(json['coverUrl']);
    final String? coverPath = _jsonString(json['coverPath']);
    final String? subtitleFileName = _jsonString(json['subtitleFileName']);
    final List<RemoteVideoEmbeddedSubtitleTrack> embeddedSubtitleTracks =
        _jsonEmbeddedSubtitleTracks(json['embeddedSubtitleTracks']);
    return RemoteVideoInfo(
      id: json['id']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt(),
      hasSubtitle: json['hasSubtitle'] == true,
      subtitleFileName: subtitleFileName,
      embeddedSubtitleTracks: embeddedSubtitleTracks,
      durationMs: (json['durationMs'] as num?)?.toInt(),
      hasCover:
          json['hasCover'] == true ||
          _isNonEmpty(coverUrl) ||
          _isNonEmpty(coverPath),
      coverUrl: coverUrl,
      coverPath: coverPath,
      positionMs: _jsonInt(json['positionMs']) ?? 0,
      positionUpdatedAtMs: _jsonInt(json['positionUpdatedAtMs']) ?? 0,
      delayMs: _jsonInt(json['delayMs']) ?? 0,
      delayUpdatedAtMs: _jsonInt(json['delayUpdatedAtMs']) ?? 0,
      audioTrackId: _jsonString(json['audioTrackId']),
      audioTrackUpdatedAtMs: _jsonInt(json['audioTrackUpdatedAtMs']) ?? 0,
      secondarySubtitleSource: _jsonString(json['secondarySubtitleSource']),
      secondarySubtitleUpdatedAtMs:
          _jsonInt(json['secondarySubtitleUpdatedAtMs']) ?? 0,
      secondaryDelayMs: _jsonInt(json['secondaryDelayMs']),
      secondaryDelayUpdatedAtMs:
          _jsonInt(json['secondaryDelayUpdatedAtMs']) ?? 0,
      completedAt: _jsonInt(json['completedAt']),
      completedMarkedAtMs: _jsonInt(json['completedMarkedAtMs']) ?? 0,
      importedAt: _jsonInt(json['importedAt']),
      episodes: _jsonVideoEpisodes(json['episodes']),
      currentEpisode: _jsonInt(json['currentEpisode']) ?? 0,
      tags: _jsonStringList(json['tags']),
      tagsAddedAt: _jsonNameIntMap(json['tagsAddedAt']),
      tagTombstones: _jsonNameIntMap(json['tagTombstones']),
      // BUG：toJson 写了 'collection'（合集归属）但 fromJson 从不解析 → LAN 远端视频
      // video.collection 恒 null → 首页收不到合集分组（全成散卡）、播放器也无从重建合集连播。
      // 对齐 RemoteBookInfo.fromJson。旧 host 无该字段 → fromJson 返 null（向后兼容）。
      collection: RemoteCollectionMembership.fromJson(json['collection']),
      fileName: _jsonString(json['fileName']),
      sectionKey: _jsonSectionKey(json['sectionKey']),
      peerPlayable: json['peerPlayable'] != false,
      locked: json['locked'] == true,
      stream: RemoteStreamVideoEntry.tryParse(json[kRemoteStreamVideoWireKey]),
    );
  }
}

/// 解析 host 下发的生效分栏键：只认 [isValidCollectionSectionKey] 的形状，其余
/// （缺键 / 空串 / 将来的新键形状）一律 null，client 回落文件名派生。
String? _jsonSectionKey(Object? value) {
  final String? key = _jsonString(value);
  return key != null && isValidCollectionSectionKey(key) ? key : null;
}

/// 解析 `{name: ms}` 映射（值容忍 int/num/数字串；空名/非数值跳过）。非 Map → 空。
Map<String, int> _jsonNameIntMap(Object? raw) {
  if (raw is! Map) return const <String, int>{};
  final Map<String, int> out = <String, int>{};
  raw.forEach((Object? k, Object? v) {
    final String name = k?.toString() ?? '';
    if (name.isEmpty) return;
    final int? ms = v is int
        ? v
        : (v is num ? v.toInt() : int.tryParse(v?.toString() ?? ''));
    if (ms != null) out[name] = ms;
  });
  return out;
}

List<RemoteVideoEpisode> _jsonVideoEpisodes(Object? value) {
  if (value is! List) return const <RemoteVideoEpisode>[];
  return <RemoteVideoEpisode>[
    for (final Object? item in value)
      if (item is Map)
        RemoteVideoEpisode.fromJson(item.cast<String, Object?>()),
  ];
}

/// 解析 JSON 数组为非空字符串列表（标签名）。非 List / 缺字段返回空列表
/// （向后兼容：旧 host 不带 tags 字段时按空标签处理）。
List<String> _jsonStringList(Object? value) {
  if (value is! List) return const <String>[];
  return <String>[
    for (final Object? item in value)
      if (item != null && item.toString().isNotEmpty) item.toString(),
  ];
}

String? _jsonString(Object? value) {
  if (value == null) return null;
  final String text = value.toString();
  return text.isEmpty ? null : text;
}

int? _jsonInt(Object? value) {
  if (value is num) return value.toInt();
  if (value == null) return null;
  return int.tryParse(value.toString());
}

List<RemoteVideoEmbeddedSubtitleTrack> _jsonEmbeddedSubtitleTracks(
  Object? value,
) {
  if (value is! List) return const <RemoteVideoEmbeddedSubtitleTrack>[];
  return <RemoteVideoEmbeddedSubtitleTrack>[
    for (final Object? item in value)
      if (item is Map)
        RemoteVideoEmbeddedSubtitleTrack.fromJson(item.cast<String, Object?>()),
  ];
}

bool _isNonEmpty(String? value) => value != null && value.isNotEmpty;

/// 一条**可选**外挂音轨（EXlaIL2eKQ：Aniyomi `Video.audioTracks`）。
///
/// 与 [RemoteVideoStreamUrls.audioStreamUrl]（必须选中的 audio-only 分离流）不同：
/// 播放器以 `audio-add <url> auto` 外挂、不强制选中，交给 mpv 默认选轨——流自带
/// 音轨时仍放原声（这些是替代配音），纯视频流（DASH 分离）没有自带音轨时 mpv
/// 自动选中外挂音频。两种语义在同一字段下共存，与上游 Aniyomi 一致。
class RemoteVideoExternalAudioTrack {
  const RemoteVideoExternalAudioTrack({
    required this.url,
    this.label,
    this.language,
  });

  final String url;

  /// 给人看的名字（扩展给的语言标签，如 `日本語`）。
  final String? label;

  /// 语言码（若来源给得出）；扩展只给标签时为 null。
  final String? language;

  /// wire 形状（`/streamurl` 的 `externalAudioTracks[]`），缺省值不上 wire。
  Map<String, Object?> toJson() => <String, Object?>{
    'url': url,
    'label': ?label,
    'language': ?language,
  };

  static RemoteVideoExternalAudioTrack? fromJson(Object? value) {
    if (value is! Map) return null;
    final String url = value['url']?.toString() ?? '';
    if (url.isEmpty) return null;
    return RemoteVideoExternalAudioTrack(
      url: url,
      label: _jsonString(value['label']),
      language: _jsonString(value['language']),
    );
  }
}

/// client 向 host 申请到的视频播放 URL。
///
/// [streamUrl] 是可直接交给播放器的短时 token URL；[subtitleUrl] 仅表示 host 有
/// 可下载外挂字幕，实际播放器应先通过 client 下载到本地再复用现有字幕路径。
/// [subtitleFileName] 与 [subtitleUrl] 配套，保留 host sidecar 的真实文件名/扩展名。
class RemoteVideoStreamUrls {
  const RemoteVideoStreamUrls({
    required this.streamUrl,
    this.subtitleUrl,
    this.subtitleFileName,
    this.audioStreamUrl,
    this.externalAudioTracks = const <RemoteVideoExternalAudioTrack>[],
    this.miningVideoUrl,
    this.miningVideoHasAudio = false,
    this.embeddedSubtitleTracks = const <RemoteVideoEmbeddedSubtitleTrack>[],
    this.sidecarSubtitles = const <RemoteVideoSidecarSubtitle>[],
    this.streamIsOriginalContainer = true,
    this.sourceRequiresDolbyVisionReshape = false,
    this.discTitle,
  });

  final String streamUrl;

  /// 非 null = 这是一条蓝光标题，播放器要用它的段表拼 `edl://`（每段 URL 先过本地
  /// TLS 中继改写），而不是直接打开 [streamUrl]。只有互联 host 会发；老 host 不发 →
  /// null，行为与从前一致。
  final BlurayRemoteTitle? discTitle;
  final String? subtitleUrl;
  final String? subtitleFileName;

  /// [streamUrl] 是否原样送出源文件容器（Fushi host 直传 / Jellyfin·Emby
  /// DirectPlay·DirectStream）。true 时 [embeddedSubtitleTracks] 里的轨也在 libmpv
  /// 正在 demux 的流里，服务器抽不出文本时可交给 libmpv 自绘（BUG-2590）；转码
  /// HLS 流不带内嵌字幕轨，这条回落路不可用。
  final bool streamIsOriginalContainer;

  /// 服务器元数据说这条流是**无兼容基础层**的杜比视界（Profile 5 类，需要 RPU 重整
  /// 才能出正确颜色）。libmpv 旧版（mac / iOS 的 0.36、Android）不报
  /// `colormatrix=dolbyvision`，播放页只能靠这一位得知（BUG-2691）。转码流为 false。
  final bool sourceRequiresDolbyVisionReshape;

  /// TODO-1000：分离音视频流（YouTube video-only）时的 audio-only 流 URL；播放页经
  /// `AudioTrack.uri` 外挂、制卡音频从它裁。同轨/muxed 时为 null。
  final String? audioStreamUrl;

  /// 可选外挂音轨（`audio-add ... auto`，不强制选中），见
  /// [RemoteVideoExternalAudioTrack]。在线源扩展的 `Video.audioTracks` 走这里。
  final List<RemoteVideoExternalAudioTrack> externalAudioTracks;

  /// TODO-1000（BUG-528）：制卡 GIF/帧专用的低分辨率视频流 URL（muxed 360p 等）。播放
  /// 用的 [streamUrl] 可达 4K，从它抽 GIF 会网络超时；制卡封面只需小图，故另取小流。
  /// null=从 [streamUrl] 抽（本地文件 / 已是低分辨率流）。
  final String? miningVideoUrl;

  /// TODO-1301（BUG-600）：[miningVideoUrl] 是否自带音轨（muxed）。true 时制卡音频从
  /// [miningVideoUrl] 抽，播放页把制卡音频源置 null 回落 miningSource；false 时用
  /// [audioStreamUrl]（分离 audio-only 流）。见 [UrlStreamVideoClient.miningVideoHasAudio]。
  final bool miningVideoHasAudio;
  final List<RemoteVideoEmbeddedSubtitleTrack> embeddedSubtitleTracks;

  /// 这一集 host 上的**全部**外挂字幕文件（反馈 -CaVsioFhG），默认那条
  /// （[subtitleFileName]）标 [RemoteVideoSidecarSubtitle.isDefault]。只有实现了
  /// [VideoSidecarSubtitleListHost] 的互联 host 会发；老 host / 其它来源恒空，client
  /// 退回只用 [subtitleUrl] / [subtitleFileName] 这一条的旧行为。
  final List<RemoteVideoSidecarSubtitle> sidecarSubtitles;

  static RemoteVideoStreamUrls fromJson(Map<String, Object?> json) {
    final String streamUrl = json['url']?.toString() ?? '';
    final String? subtitleUrl = json['subtitleUrl']?.toString();
    final String? subtitleFileName = _jsonString(json['subtitleFileName']);
    final String? audioStreamUrl = _jsonString(json['audioStreamUrl']);
    final String? miningVideoUrl = _jsonString(json['miningVideoUrl']);
    final bool miningVideoHasAudio = json['miningVideoHasAudio'] == true;
    final List<RemoteVideoEmbeddedSubtitleTrack> embeddedSubtitleTracks =
        _jsonEmbeddedSubtitleTracks(json['embeddedSubtitleTracks']);
    // 老 host 不发这个字段 → 缺省 true（整文件直传，与从前一致）；转码 host 会明确
    // 报 false，让内嵌字幕回落到 host 外挂下发而不是指望 libmpv 自绘（BUG-2590）。
    final bool streamIsOriginalContainer =
        json['streamIsOriginalContainer'] != false;
    return RemoteVideoStreamUrls(
      streamUrl: streamUrl,
      subtitleUrl: subtitleUrl,
      subtitleFileName: subtitleFileName,
      audioStreamUrl: audioStreamUrl,
      externalAudioTracks: <RemoteVideoExternalAudioTrack>[
        if (json['externalAudioTracks'] case final List<Object?> tracks)
          for (final Object? item in tracks)
            ?RemoteVideoExternalAudioTrack.fromJson(item),
      ],
      miningVideoUrl: miningVideoUrl,
      miningVideoHasAudio: miningVideoHasAudio,
      embeddedSubtitleTracks: embeddedSubtitleTracks,
      sidecarSubtitles: _jsonSidecarSubtitles(json['sidecarSubtitles']),
      streamIsOriginalContainer: streamIsOriginalContainer,
      discTitle: BlurayRemoteTitle.fromJson(json['discTitle']),
    );
  }
}

/// 从远端视频清单 [remote] 里剔除本端已存在的视频（按 [localBookUids] 去重）。
///
/// 纯函数。视频的跨设备身份就是 [RemoteVideoInfo.id]（= `VideoBooks.bookUid`，
/// 从文件名经 [sanitizeTtuFilename] 派生，host 与本端同源），故直接按 id 精确去重，
/// 不必再走标题再派生（标题可能两端不同，bookUid 才是规范同步键）。本端已有同 id 的
/// 视频就不在「配对设备」区重复展示（TODO-033 #6：远端与本地重复同一视频）。
List<RemoteVideoInfo> dedupeRemoteVideos({
  required List<RemoteVideoInfo> remote,
  required Set<String> localBookUids,
}) {
  return <RemoteVideoInfo>[
    for (final RemoteVideoInfo video in remote)
      if (!localBookUids.contains(video.id)) video,
  ];
}

// ── Abstract service ───────────────────────────────────────────────────────

/// 词典：host 实时词典的清单 / 打包 / 导入 / 删除。
///
/// 主库契约 [FushiLibraryHostService] 按域拆出的一块；`LocalLibraryHostService` 里每块是一个
/// 各自持有装配期依赖的模块类。
abstract interface class DictionaryLibraryHost {
  /// host 当前实时词典清单（从 DictionaryMeta 表读，不是从任何暂存目录）。
  Future<List<RemoteDictionaryInfo>> listDictionaries();

  /// 即时把名为 [name] 的实时词典打包成 .fushidict 临时文件，返回该文件。
  /// 调用方负责删除返回的临时文件（及其父临时目录）。词典不存在抛 [StateError]。
  Future<File> exportDictionary(String name);

  /// 把 [packageFile]（.fushidict）导入 host 实时库（幂等：同名覆盖资源 + upsert 元数据）。
  Future<void> importDictionary(File packageFile);

  /// 从 host 实时库删除名为 [name] 的词典（DB 元数据 + 资源目录）。
  Future<void> deleteDictionary(String name);
}

/// 书籍：书库清单、EPUB 打包 / 导入 / 删除、阅读进度、封面。
///
/// 主库契约 [FushiLibraryHostService] 按域拆出的一块；`LocalLibraryHostService` 里每块是一个
/// 各自持有装配期依赖的模块类。
abstract interface class BookLibraryHost {
  /// host 当前书库清单（从 EpubBooks 表读）。
  Future<List<RemoteBookInfo>> listBooks();

  /// 即时把书名为 [title] 的书 extractDir 重打包成 .epub 临时文件，返回该文件。
  /// 调用方负责删除返回的临时文件（及其父临时目录）。
  /// [title] 含路径穿越字符时抛 [ArgumentError]；
  /// 书不存在或 extractDir 为空/不存在时抛 [StateError]。
  Future<File> exportBook(String title);

  /// 把 [epubFile] 导入 host 书库（复用 EpubImporter）。
  ///
  /// [displayTitle] / [displayTitleAt]（BUG-1503）是**推送方用户给这本书改的名字**
  /// 及其 LWW 毫秒戳，经 [kBookDisplayTitleHeader] / [kBookDisplayTitleAtHeader]
  /// 随行。落地后按 last-write-wins 写成 host 本机的 `override_title://` 覆盖行。
  ///
  /// ⚠️ 身份红线（BUG-1488 定的原则）：只搬显示名，**绝不搬身份**。host 端这本书
  /// 的 bookKey / uid 仍完全由 [epubFile] 的内容 + 文件名经 `EpubImporter` 派生
  /// （含重名 `(2)` 后缀），[displayTitle] 永不参与任何键派生。
  ///
  /// 旧 client 不发这两个 header → 两参为 null/0 → 与本轮之前逐字同行为。
  Future<void> importBook(
    File epubFile, {
    String? displayTitle,
    int displayTitleAt = 0,
  });

  /// 从 host 书库删除书名为 [title] 的书（DB 行 + 磁盘目录）。
  /// [title] 含路径穿越字符时抛 [ArgumentError]。
  Future<void> deleteBook(String title);

  /// 读 host 端记录的书 [bookKey] 阅读进度（TODO-767）。返回 host 自己
  /// `reader_positions` 行；无记录时返回 [RemoteBookProgress.empty]。
  Future<RemoteBookProgress> getBookProgress(String bookKey);

  /// 把 client 上报的书 [bookKey] 阅读进度写入 host 自己的 `reader_positions`
  /// （TODO-767）。冲突解决「取较新时间戳」（见 [resolveBookProgressSync]）：仅当
  /// [progress] 严格新于 host 已存时间戳才覆盖，避免旧设备滞后上报回退新进度。
  Future<void> putBookProgress(String bookKey, RemoteBookProgress progress);

  /// 按 [id]（downloadId：bookKey 或 title）单查该书封面的磁盘绝对路径；无封面 /
  /// 文件不存在 / id 未知时返回 null。与 [videoCoverPath] 同理——封面端点专用的
  /// 单行查询，不 materialize 整份 [listBooks]。
  Future<String?> bookCoverPath(String id);
}

/// 本地音频库：清单 / 打包 / 导入 / 删除。
///
/// 主库契约 [FushiLibraryHostService] 按域拆出的一块；`LocalLibraryHostService` 里每块是一个
/// 各自持有装配期依赖的模块类。
abstract interface class LocalAudioLibraryHost {
  /// host 当前本地音频来源清单（displayName + 内容身份 contentId）。
  Future<List<RemoteLocalAudioInfo>> listLocalAudio();

  /// 即时把 [key] 指向的本地音频库打包成临时文件，返回该文件。[key] 先按内容
  /// 身份 contentId 认、再按 displayName 认（旧版本客户端只会传 displayName）。
  /// 调用方负责删除返回的临时文件（及其父临时目录）。
  /// [key] 含路径穿越字符时抛 [ArgumentError]；
  /// 找不到该来源或其 DB 文件不存在时抛 [StateError]。
  Future<File> exportLocalAudio(String key);

  /// 把本地音频包文件导入 host（解包 + 注册回调）。
  /// 实现应调用 [onLocalAudioImported] 回调完成 native 注册；
  /// 回调为 null 时抛 [UnsupportedError]。
  Future<void> importLocalAudio(File packageFile);

  /// 从 host 删除内容身份为 [key] 的本地音频来源（HBK-AUDIT-022）。**只认
  /// contentId**：显示名在各端可以不同，同名的可能是另一份库，按名删会删错——
  /// [key] 不是合格内容身份时不删任何东西（幂等返回）。[key] 含路径穿越字符时抛
  /// [ArgumentError]。
  Future<void> deleteLocalAudio(String key);
}

/// 有声书包：清单 / 打包 / 导入 / 删除、播放位置。
///
/// 主库契约 [FushiLibraryHostService] 按域拆出的一块；`LocalLibraryHostService` 里每块是一个
/// 各自持有装配期依赖的模块类。
abstract interface class AudiobookLibraryHost {
  /// host 当前可导出的有声书清单。
  Future<List<RemoteAudiobookInfo>> listAudiobooks();

  /// 即时把 bookKey 为 [bookKey] 的有声书打包成临时文件，返回该文件。
  /// 调用方负责删除返回的临时文件（及其父临时目录）。
  /// [bookKey] 含路径穿越字符时抛 [ArgumentError]；
  /// 找不到该有声书时抛 [StateError]。
  Future<File> exportAudiobook(String bookKey);

  /// 廉价判断 host 库是否存在 bookKey 为 [bookKey] 的有声书（仅一次 DB 查询，
  /// 不打包导出）。position 路由的存在性闸门用它替代重量级 [exportAudiobook]
  /// （BUG-471a：旧实现每次 GET/PUT position 都把整本有声书打包成 .fushiaudio
  /// 临时文件再删，对每本共享有声书的 live sweep 造成大量无谓 zip I/O）。与视频
  /// position 路由用 [resolveVideoFile] 廉价等价。
  /// [bookKey] 含路径穿越字符时抛 [ArgumentError]。
  Future<bool> audiobookExists(String bookKey);

  /// 把有声书包文件导入 host（解包写 DB + 音频文件）。
  /// 实现需要 [audioDatabaseRoot] 来确定音频文件落盘目录。
  Future<void> importAudiobook(File packageFile, {String? bookKeyOverride});

  /// 从 host 删除 bookKey 为 [bookKey] 的有声书（Audiobooks/SrtBooks/AudioCues 行
  /// + 磁盘音频目录）。[bookKey] 含路径穿越字符时抛 [ArgumentError]。
  Future<void> deleteAudiobook(String bookKey);

  /// 读 host 端记录的有声书 [bookKey] 播放断点（BUG-471）。返回 (位置毫秒, 更新时间毫秒)；
  /// 无记录时返回 (0, 0)。
  Future<({int positionMs, int updatedAtMs})> getAudiobookPosition(
    String bookKey,
  );

  /// 把 client 上报的有声书 [bookKey] 播放断点写入 host（BUG-471）。
  ///
  /// 冲突解决「取较新时间戳」（见 [resolvePositionLww]）：仅当 [updatedAtMs]
  /// 严格新于 host 已存时间戳才覆盖，避免旧设备的滞后上报回退新进度。
  Future<void> putAudiobookPosition(
    String bookKey,
    int positionMs,
    int updatedAtMs,
  );
}

/// 视频：清单、上传、字幕、文件与封面解析、片段音频、播放断点。
///
/// 主库契约 [FushiLibraryHostService] 按域拆出的一块；`LocalLibraryHostService` 里每块是一个
/// 各自持有装配期依赖的模块类。
abstract interface class VideoLibraryHost {
  /// host 当前视频清单（从 VideoBooks 表读，按 importedAt DESC 排序）。
  ///
  /// 流式播放：视频文件通常数 GB，host→client 只按需流式传输（不走同步管道下发整
  /// 文件）；client→host 方向由 [importVideo] 接收上传（syncVideoFiles 开关驱动，
  /// 见 [SyncOrchestrator]._syncVideosLive）。
  Future<List<RemoteVideoInfo>> listVideos();

  /// 廉价判断 host 库是否已存在 bookUid 为 [id] 的视频（仅 DB 查询，不碰文件系统）。
  /// 供 client 侧 push 幂等判据（远端已有同 uid+同尺寸则跳过重传）、上传端点，以及
  /// 进度 / 播放偏好端点的存在性闸门用（防任意 id 写脏 prefs）。
  ///
  /// [episodeIndex] > 0 时还要求该下标落在这一行的播放列表内（越界 = 不存在）；
  /// 0 = 当前集 / 单视频，行在即存在。只认 DB 行，**不**要求 host 有媒体字节：
  /// 网络流书与 `.strm` 行的进度照样要能经互联同步（BUG-3875）。
  /// [id] 含路径穿越字符（`..` / `\`）时抛 [ArgumentError]。
  Future<bool> videoExists(String id, {int episodeIndex = 0});

  /// 接收 client 上传的单文件视频并注册进 host 视频库（client→host，
  /// syncVideoFiles 开关驱动的 live push）。
  ///
  /// [videoFile] 是已落到临时位置的上传字节；实现把它搬进 host 拥有的视频目录，按
  /// [id]（= client 端 `VideoBooks.bookUid`，跨设备稳定同步键）+ [title] upsert 一行
  /// `VideoBooks`（`videoPath` = 目录内绝对路径），使上传的视频出现在 host 视频列表、
  /// 可被其它 client 流式播放。bookUid 稳定 ⇒ upsert，重复上传同一视频只覆盖同一行。
  /// [originalFileName] 用于保留扩展名（media_kit 依赖），实现须做路径穿越校验。
  /// 封面为可选增强，best-effort 抽取，绝不挡建行落库。
  Future<void> importVideo(
    File videoFile, {
    required String id,
    required String title,
    String? originalFileName,
  });

  /// 接收 client 上传的视频外挂字幕（sidecar，BUG-964）。
  ///
  /// [subtitleFile] 是已落到临时位置的上传字节；实现把它搬到 [id] 视频文件的
  /// **同目录**，命名为 `<视频文件 stem><suffix>`（[suffix] 形如 `.srt` / `.ja.srt`，
  /// 由 client 从其本地 sidecar 名裁出、实现须用 [isSidecarSubtitleSuffix] 白名单
  /// 校验），使 [resolveVideoSubtitle] 的同 stem 匹配天然可见。落盘后按 host 学习
  /// 语言重解析首选 sidecar，镜像 client 下载路径的行语义（`subtitleSource` /
  /// `subtitleFormat`、`embeddedSubtitleTrack=null`、解析 cue 落库）。
  /// [id] 未知视频抛 [StateError]（端点映射 404）；非法 [suffix] 抛 [ArgumentError]
  /// （端点映射 400）。
  Future<void> importVideoSubtitle(
    File subtitleFile, {
    required String id,
    required String suffix,
  });

  /// 按 [id]（即 `VideoBooks.bookUid`）反查真实视频文件。
  ///
  /// 实现**只查 DB** 得到 videoPath，然后验证文件存在后返回；文件不存在或 id 未知
  /// 时返回 null。绝不接受外部任意路径——[id] 只能来自 [listVideos] 返回的条目，
  /// 防止路径穿越。
  ///
  /// [episodeIndex]>0（远端播放列表，TODO-885）时反查 `playlistJson[episodeIndex].path`
  /// 那一集的文件（仍 DB-only，不接受外部 path）；0 = 当前选中集（`videoPath`）。
  Future<File?> resolveVideoFile(String id, {int episodeIndex = 0});

  /// 按 [id]（即 `VideoBooks.bookUid`）单查该视频封面的磁盘绝对路径；无封面 /
  /// 文件不存在 / id 未知时返回 null。
  ///
  /// 封面端点的廉价存在判据：**只做一次 DB 单行查询 + 文件 stat**，绝不 materialize
  /// 整份 [listVideos] 清单（旧实现每张封面请求重跑全量清单——每行一次目录扫描 +
  /// 多次 DB 查询，N 张封面就是 O(N²)，大库浏览一次封面墙拖成分钟级）。
  Future<String?> videoCoverPath(String id);

  /// 按 [id] 查找对应视频的外挂字幕文件（sidecar）。
  ///
  /// 用 [langCode] 优先匹配带语言标记的字幕（如 `.ja.srt`）；内封字幕不在此列。
  /// 找不到外挂字幕或视频未知时返回 null。[episodeIndex]>0（TODO-885）时按
  /// `playlistJson[episodeIndex]` 那一集的视频路径找 sidecar。
  Future<File?> resolveVideoSubtitle(
    String id, {
    String langCode = '',
    int episodeIndex = 0,
  });

  /// BUG-1004：在 host **本地**对视频 [id] 的 `[startMs,endMs)` 段裁出 mining 句子音频，
  /// 返回临时 aac(adts) 文件（调用方读完负责删其所在临时目录）；无该视频 / 区间非法 /
  /// ffmpeg 失败时返回 null。host 用本地文件裁、不经网络/TLS，是「client ffmpeg 打不开 host
  /// 自签 https / token 流」（BUG-891 残余缺口）的根治路径——client 全程不用 ffmpeg 抓远端流。
  /// [audioStreamIndex]/[audioStreamCount] 选多音轨视频里用户当前听的轨（越界回退默认轨）；
  /// [audioChannels]/[audioBitrate] 对齐制卡压缩档，使 host 裁出的片段与本地路径同规格。
  Future<File?> clipVideoAudio(
    String id, {
    required int startMs,
    required int endMs,
    int episodeIndex = 0,
    int? audioStreamIndex,
    int? audioStreamCount,
    int audioChannels = 1,
    String audioBitrate = '64k',
  });

  /// 读 host 端记录的视频 [id] 播放断点（TODO-653）。返回 (位置毫秒, 更新时间毫秒)；
  /// 无记录时返回 (0, 0)。[episodeIndex]>0（TODO-885）按集隔离读断点。
  Future<({int positionMs, int updatedAtMs})> getVideoPosition(
    String id, {
    int episodeIndex = 0,
  });

  /// 把 client 上报的视频 [id] 播放断点写入 host（TODO-653）。
  ///
  /// 冲突解决「取较新时间戳」（见 [resolvePositionLww]）：仅当 [updatedAtMs]
  /// 严格新于 host 已存时间戳才覆盖，避免旧设备的滞后上报回退新进度。
  /// [episodeIndex]>0（TODO-885）按集隔离写断点。
  Future<void> putVideoPosition(
    String id,
    int positionMs,
    int updatedAtMs, {
    int episodeIndex = 0,
  });
}

/// 同步状态：活动流、聚合快照、合集清单。
///
/// 主库契约 [FushiLibraryHostService] 按域拆出的一块；`LocalLibraryHostService` 里每块是一个
/// 各自持有装配期依赖的模块类。
abstract interface class LibrarySyncStateHost {
  /// host 最近 [limit] 条活动事件（`activity_events` 表，按精确时刻倒序），供
  /// client 新首页 Activity 面板与本地事件混排展示（display-only，不落库）。
  Future<List<RemoteActivityEvent>> listActivityEvents({int limit = 100});

  /// 读 host 端当前聚合快照（四张统计表 + 挖掘计数 + 收藏词 + 收藏句），编码成互联
  /// 报文体（UTF-8 JSON，`aggregate_wire_codec.dart`），供 client 拉取 host 真相源做
  /// 并集合并（TODO-1056 phase C 互联 live 通道）。纯读，无副作用。
  ///
  /// 与云后端 phase B 用同一 [AggregateSnapshot] 形状（materialize 自 host DB），
  /// 但通道是互联 live 端点而非云上 per-device 快照文件。HBK-AUDIT-028：交出的是
  /// 编码好的字节，组装与编码由实现方放在后台做，不经 host 所在 isolate。
  Future<Uint8List> getAggregateBody();

  /// 把 client 上报的（已在 client 端与 host 并集合并的）聚合快照报文体折叠进 host
  /// 自己的 DB（TODO-1056 phase C）。写入语义只用 MAX / 并集 upsert（统计逐桶取大、
  /// 挖掘计数 MAX 非 SUM、收藏词/句并集去重），故重复 apply 同一快照是幂等 no-op，
  /// 删除绝不跨端传播——与云后端 phase B 的 applySnapshotToLocal 完全同语义（复用
  /// 同一实现）。返回 false = 报文体不是合法的 JSON object（非法 UTF-8 / JSON、顶层
  /// 不是 object），什么都不写，端点据此回 400。
  Future<bool> applyAggregateBody(Uint8List body);

  /// 读 host 当前合集全量快照清单（`loadLocalCollectionManifest` 结果）。GET
  /// `/api/library/collections` 返回其 canonicalJson，供 client 拉取 host 合集真相源
  /// 做读-合并-写。纯读，无副作用。
  Future<CollectionManifest> getCollectionManifest();

  /// 把 client 上报的合集清单 [incoming] 并入 host 自己的合集库并返回合并后清单
  /// （POST `/api/library/collections`）。语义：`CollectionSyncEngine.merge`（host 自身
  /// 因果基线 `sync_collections_baseline_ms`）→ `applyCollectionLocalChanges` 把变更
  /// 落 host DB → 推进 host 基线 → 返回合并后清单。与云后端 `__collections__` 通道
  /// 同一引擎、同一墓碑/LWW 语义，仅通道不同；成员并集 + 移出/删除墓碑防复活 +
  /// 手动序整合集 LWW。重放同一清单幂等（应用端按目标态调和）。
  Future<CollectionManifest> mergeCollectionManifest(
    CollectionManifest incoming,
  );
}

/// host 侧「库感知」服务的主契约：把 host 的实时库即时 export/import/delete/list。
///
/// 是六块按域契约的并集（词典 / 书 / 本地音频 / 有声书 / 视频 / 同步状态），服务器的 handler 与测试
/// 替身拿它当一个整体用；真实实现 `LocalLibraryHostService` 把每个方法转给对应域的模块类。
/// 所有实现里的库变动必须串行（经库锁）。
abstract interface class FushiLibraryHostService
    implements
        DictionaryLibraryHost,
        BookLibraryHost,
        LocalAudioLibraryHost,
        AudiobookLibraryHost,
        VideoLibraryHost,
        LibrarySyncStateHost {}

/// host 端「列删除墓碑」的**可选**能力（显式确认式删除传播，host→client 消费方向）。
/// 与 [FushiLibraryHostService] 分开：不是每个 host 实现（尤其测试 fake）都需要它，
/// 塞进主接口会强制全部实现者补方法（Never break userspace）。真实 host 由
/// [LocalLibraryHostService] 的同步状态模块提供；装没装看 [LibraryHostModules] 的槽位——没装
/// 就 GET `/api/tombstones` → 404，client 侧 [getRemoteDeletionTombstones] 已优雅降级。
abstract interface class DeletionTombstoneHost {
  /// 列出 host 当前全部删除墓碑（`sync_deletion_tombstones`）为 JSON 数组，供 client
  /// 拉取后与本地在库键求交、弹逐条确认删本地。纯读，无副作用。
  Future<List<({String mediaType, String itemKey, int deletedAt})>>
  listDeletionTombstones();
}

/// host 端「对端推送导入要过删除墓碑闸门」的**可选**能力（反馈 Et3pmRzo0k）。
///
/// 对端自动同步把「本端有 ∧ host 无」的书 / 有声书 / 视频推上来，而 host「无」可能正是
/// 因为有人选了「从所有设备删除」。host 的入库路径（`insertEpubBook` / 有声书 / 视频
/// upsert）一律把重新入库视为新的加入意图、顺手清掉自己的同步删除墓碑——这对 host
/// 本机用户亲手重新导入是对的，对一次**推送**则等于让对端静默撤销别人的删除。
///
/// server 在 PUT 落盘前问一次：返回 true → 409、不导入、墓碑原样保留。判据是
/// `peerTombstoneVetoesPush`（与删除确认候选同源的 `tombstoneAppliesTo`）：推送方报
/// 来的本端存在起始时刻 [presentSinceAt]（[kPeerPushPresentSinceHeader]）晚于删除 →
/// 是删后在推送方重新加入的新条目，放行；早于或未报（旧版 client）→ 否决。
///
/// 与主接口分开的理由同 [DeletionTombstoneHost]：不实现的 host（测试 fake / 无墓碑表
/// 的实现）照旧直接导入。
abstract interface class PeerPushDeletionGate {
  /// [itemKey] 在 host 上是否有 [kinds] 任一种、且管得着推送方这条的同步删除墓碑。
  Future<bool> vetoesPeerPush({
    required List<SyncTombstoneKind> kinds,
    required String itemKey,
    required int? presentSinceAt,
  });
}

/// host 端「删除视频」的**可选**能力（client→host 删除方向）。
///
/// 与 [FushiLibraryHostService] 分开的理由同 [DeletionTombstoneHost]：主接口有十余个
/// 测试 fake 用 `implements` 全量实现，往主接口加方法会强制它们全部补桩（Never break
/// userspace）。书 / 有声书 / 本地音频 / 词典的 delete 是主接口的历史既成事实，新增的
/// 视频删除不再扩大那个面。
///
/// 装没装看 [LibraryHostModules] 的槽位——没装就让 `DELETE /api/library/videos/<id>` 落 404，
/// client 侧 [RemoteVideoDeletionClient.deleteRemoteVideo] 已按 404/405 优雅降级
/// （旧版本 host 天然如此）。
abstract interface class VideoDeletionHost {
  /// 从 host 视频库删除 bookUid 为 [id] 的视频。
  ///
  /// 语义与 host 用户在自己视频库里长按删除**完全一致**：删 `VideoBooks` 行 + 其字幕
  /// cue、清合集引用、记删除墓碑（供 host 的其它已配对设备继续传播），磁盘侧**只回收
  /// app 自己拥有的文件**——client 上传副本目录、封面 / 字幕缓存。
  /// **用户自己导入的原始视频文件绝不删除**（本地删除路径同此约束，见
  /// `VideoBookRepository.reclaimDeletedVideoBookAssets`）。
  ///
  /// 幂等：[id] 不存在时静默返回。[id] 含路径穿越字符时抛 [ArgumentError]。
  Future<void> deleteVideo(String id);
}

/// host 端「标签清单」的**可选**能力（互联标签同步，`tag_sync.dart`）。
///
/// 与 [VideoMetadataHost] 同范式：不扩大主接口（十余个测试 fake 全量 implements），
/// 装没装看 [LibraryHostModules] 的槽位，没装 → `/api/library/tags` 404，能力位
/// `liveLibrary.tags=false`，client 记一条「对端版本过旧」后跳过标签维度。
abstract interface class TagSyncHost {
  /// host 全部宿主（书 / 漫画 / 字幕书 / 视频 / 合集 / 游戏）的标签时钟清单。纯读。
  Future<TagManifest> getTagManifest();

  /// 把 client 上报的标签清单按 LWW 并入 host DB，返回并入后的 host 清单。
  Future<TagManifest> mergeTagManifest(TagManifest incoming);
}

/// host 端「能否收下对端推来的 PDF 书」的**可选**能力（反馈 Jq1_ujHa4t）。
///
/// PDF 原件与 EPUB / 漫画包走同一个 books 端点推来，服务器按内容嗅探：是 PDF 就交给这个模块，
/// [BookLibraryHost.importBook] 不碰 PDF。模块自己持有 PDF 导入器（app 里是 pdfrx 量页数 / 渲染封面），
/// 无头服务端没有 PDF 引擎——装配期依赖不齐就**没有这个模块**（`LibraryHostModules.pdfBooks`），
/// 能力位 `liveLibrary.pdfBooks` 就是模块在不在，推来的 PDF 由服务器当场 415 拒收，没有「模块在、
/// 却收不下」的中间态。client 只在能力位为 true 时才推 PDF，否则 PDF 留在本机。
abstract interface class PdfBookImportHost {
  /// 把推来的 PDF 原件导入书库。[title] 是推送方 URL 里的书名（host 端 bookKey 由它派生）；
  /// [displayTitle] / [displayTitleAt] 同 [BookLibraryHost.importBook]（BUG-1503，没带时 null / 0）。
  Future<void> importPdfBook(
    File pdfFile, {
    required String title,
    required String? displayTitle,
    required int displayTitleAt,
  });
}

/// host 端「作品图谱清单」的**可选**能力（互联作品图谱同步，`media_link_sync.dart`）。
///
/// 与 [TagSyncHost] 同范式：装没装看 [LibraryHostModules] 的槽位，没装 → `/api/library/media-links`
/// 404，能力位 `liveLibrary.mediaLinks=false`，client 记一条「对端版本过旧」后跳过。
abstract interface class MediaLinkSyncHost {
  /// host 全部作品连接（含建议与墓碑）的清单。纯读。
  Future<MediaLinkManifest> getMediaLinkManifest();

  /// 把 client 上报的清单按 LWW 并入 host DB，返回并入后的 host 清单。
  Future<MediaLinkManifest> mergeMediaLinkManifest(MediaLinkManifest incoming);
}

/// host 端「收下对端注册的流媒体书」的**可选**能力（拍板台 Z2OhxAjKVv，
/// `stream_video_sync.dart`）。
///
/// 与 [MediaLinkSyncHost] 同范式：装没装看 [LibraryHostModules] 的槽位，没装 →
/// `PUT /api/library/videos/<id>/streamentry` 404，能力位
/// `liveLibrary.streamVideos=false`。client **先看能力位再推**：老 host 没有这条
/// 路由，带后缀的 PUT 会落进「裸 id 上传视频」分支，把请求体当视频文件入库。
abstract interface class StreamVideoSyncHost {
  /// 在 host 视频库落一本 uid 为 [id] 的流媒体书（不传任何视频字节）。
  ///
  /// host 已有同 uid 的行时不改它（host 自己的标题 / 封面 / 进度是真相），返回
  /// false；新建返回 true。[id] / URL 不满足 [isSyncableStreamVideo] 抛
  /// [ArgumentError]（端点回 400）。
  Future<bool> registerStreamVideo(String id, StreamVideoRegistration entry);
}

/// host 端「视频刮削元数据」的**可选**能力（`docs/specs/2026-09-12-interconnect-scrape-metadata.md`）。
///
/// 与 [DeletionTombstoneHost] 同范式：主接口有十余个测试 fake 全量 implements，
/// 新能力不扩大那个面。装没装看 [LibraryHostModules] 的槽位，没装 → `/api/library/metadata*` 404，
/// 能力位 `liveLibrary.videoMetadata=false`，client 静默跳过。
abstract interface class VideoMetadataHost {
  /// 7c：host 全部作品的刮削元数据（`VideoMetadataWorks` + 从属表反向装载）。
  /// [since] 非 null 时只回 `updatedAt > since` 的作品。[bookUid] 非 null 时只回
  /// 该视频自己拥有的作品（独立电影 / 单集；client 远端资料页按需取，BUG-3613）。
  /// 纯读。
  Future<List<VideoMetadataWorkEntry>> listVideoMetadata({
    int? since,
    String? bookUid,
  });

  /// 7a：在 host 上按 [query] 搜候选（host 自己的 provider 配置 / 主源选择 / 资料
  /// 语言）。[key] 用来定作品形态（电影 / 剧集）与来源设置；host 无刮削链或作品
  /// 不在任何本地来源的计划里时返回空列表。
  Future<List<VideoMetadataCandidateEntry>> searchVideoMetadataCandidates({
    required VideoMetadataWorkKey key,
    required String query,
  });

  /// 7a：让 host 用用户选定的 [lookup] 重刮 [key] 对应作品（等价于 host 用户本地
  /// 「手动指定身份重刮」），同步等到落库。合集对应多个作品单元时回
  /// [VideoMetadataConflict.ambiguousWork]。
  Future<VideoMetadataWriteResult> scrapeVideoMetadata({
    required VideoMetadataWorkKey key,
    required VideoMetadataLookup lookup,
  });

  /// 7b：把客户端本地刮好的 [work] 写进 host（`VideoMetadataDatabaseStore.apply`，
  /// host 字段锁保留旧值）。host 已有与 [lookup] 不同的主身份且 [replaceIdentity]
  /// 为 false → [VideoMetadataConflict.identity]，不动库。
  Future<VideoMetadataWriteResult> putVideoMetadata({
    required VideoMetadataWorkKey key,
    required VideoMetadataLookup lookup,
    required VideoMetadataWork work,
    bool replaceIdentity = false,
  });
}

/// host 端「TMDB 备选排序」的**可选**能力（Shoko `PreferredAlternateOrderingID` 的
/// 互联面）：客户端列出 host 上某部剧的 episode groups，选定后由 host 写作品行、
/// 上 `episodeGroup` 锁并按分组重刮。与 [VideoMetadataHost] 同范式：装没装看 [LibraryHostModules] 的槽位，
/// 没装 → `/api/library/metadata/episode-group*` 404，能力位
/// `liveLibrary.videoMetadataOrdering=false`。
abstract interface class VideoMetadataOrderingHost {
  /// [key] 对应作品的全部备选排序 + 当前选定。作品没有 TMDB 剧集身份 / host 无
  /// 刮削链 → 空 groups；合集对应多个单元 → null（调用方走 ambiguousWork）。
  Future<VideoMetadataEpisodeGroupListing?> listVideoMetadataEpisodeGroups({
    required VideoMetadataWorkKey key,
  });

  /// 选定 [groupId]（null = TMDB 默认排序）：写作品行 + 锁 → 以既有身份重刮，
  /// 结果与 [VideoMetadataHost.scrapeVideoMetadata] 同形。
  Future<VideoMetadataWriteResult> setVideoMetadataEpisodeGroup({
    required VideoMetadataWorkKey key,
    required String? groupId,
  });
}

/// host 端「弹幕匹配指纹」的**可选**能力（BUG-3614）。
///
/// 弹幕（弹弹play）按文件名 + 前 16 MiB md5 + 字节数匹配，client 远端流播时本机
/// 没有文件、算不出指纹，弹幕整条短路。host 用自己的文件算好下发，client 再自己
/// 去问弹弹play——与「下载到本机再播」走同一条匹配。与 [VideoPlaybackSyncHost]
/// 同范式：装没装看 [LibraryHostModules] 的槽位，没装 → `/api/library/videos/<id>/danmakukey` 404，
/// client 当作没有弹幕来源（与改动前相同）。
abstract interface class VideoDanmakuKeyHost {
  /// 视频 [id] 第 [episodeIndex] 集文件的弹弹play 指纹；视频未知 / 没有本地媒体
  /// 文件（网络流、`.strm`）→ null。
  Future<DandanplayFileKey?> videoDanmakuKey(String id, {int episodeIndex = 0});
}

/// host 端「把一张原盘按只读目录共享给对端」的**可选**能力（远端原盘第二期，
/// `disc_share_routes.dart`）。与 [VideoDanmakuKeyHost] 同范式：装没装看 [LibraryHostModules] 的槽位，
/// 没装 → `/api/library/videos/<id>/disc` 404、能力位不出现。
abstract interface class VideoDiscShareHost {
  /// 视频 [id] 若是一条原盘标题（蓝光 `.mpls` / DVD title），返回它所在盘的本机
  /// 盘根（目录或 `.iso`）；不是原盘标题、行不存在或盘已不在 → null。路径只来自
  /// host 自己的 DB。
  Future<String?> resolveVideoDiscRoot(String id);

  /// 库里成员路径落在 [discRoot] 这张盘上的全部视频行：`id` 是 bookUid，`path`
  /// 是成员路径相对盘根的部分（正斜杠，如 `BDMV/PLAYLIST/00800.mpls`、
  /// `VIDEO_TS/TITLE_01.dvdtitle`）。client 整盘下载落地后据此把这些行认领成本地行。
  Future<List<({String id, String path})>> videoTitlesOnDisc(String discRoot);
}

/// `/api/capabilities` 的 `liveLibrary` 里声明 [VideoClipExportHost] 的能力位。
const String kVideoClipExportCapability = 'videoClipExport';

/// `/api/capabilities` 的 `liveLibrary` 里声明 [VideoDiscTitleAudioHost] 的能力位：
/// `clipaudio` 认 `?discTitle=`。老 host 无此字段 → client 不带 `discTitle` 请求（老 host
/// 不认它，会照 `<id>` 那一行裁，拿回的是另一条 title 的音频）。
const String kVideoClipAudioDiscTitleCapability = 'videoClipAudioDiscTitle';

/// `/api/capabilities` 的 `liveLibrary` 里声明「`clipaudio?discTitle=` 认多角度 title 的
/// 角度成员路径（`BDMV/PLAYLIST/00001.a2.mpls`，见 `bluray_angle.dart`）、按该角度裁」的
/// 能力位。老 host 无此字段 → client 不发角度路径（老 host 认不出这个虚拟路径，只会 404）。
const String kVideoClipAudioDiscTitleAngleCapability =
    'videoClipAudioDiscTitleAngle';

/// `/api/capabilities` 的 `liveLibrary` 里声明「`clipaudio?discTitle=` 认 DVD title
/// （`VIDEO_TS/TITLE_nn.dvdtitle`，`<id>` 是同一张 DVD 上的行）、经 `dvdvideo` demuxer
/// 按 title 裁」的能力位。老 host 无此字段 → client 不发 DVD title（老 host 判它读不到）。
const String kVideoClipAudioDiscTitleDvdCapability =
    'videoClipAudioDiscTitleDvd';

/// `/api/capabilities` 的 `liveLibrary` 里声明「`clipaudio?discTitle=` 认 DVD 多角度 title
/// 的角度成员路径（`VIDEO_TS/TITLE_nn.aK.dvdtitle`，见 `dvd_angle.dart`）、按该角度裁」的
/// 能力位。只声明了 [kVideoClipAudioDiscTitleDvdCapability] 与
/// [kVideoClipAudioDiscTitleAngleCapability] 的 host 认不出这种形态（只会 404）→ client
/// 不发。
const String kVideoClipAudioDiscTitleDvdAngleCapability =
    'videoClipAudioDiscTitleDvdAngle';

/// host 端「按（盘, title）裁音频」的**可选**能力（远端原盘会话：盘在 host 上，会话里
/// 正在看的 title 可能是库里没有行的特典 / 菜单 title）。与 [VideoClipExportHost] 同范式：
/// 装没装看 [LibraryHostModules] 的槽位，没装 → `clipaudio?discTitle=` 404、能力位
/// [kVideoClipAudioDiscTitleCapability] 为 false。
abstract interface class VideoDiscTitleAudioHost {
  /// 在 host 本地裁出视频 [id] 那一行所在蓝光盘上 [discTitle]（相对盘根，
  /// `BDMV/PLAYLIST/<名>.mpls`）那条 title 的 `[startMs, endMs)` 音频，返回落在**独立
  /// 临时目录**里的 aac 文件（调用方读完负责删该目录）。视频未知 / 不是蓝光行 / title
  /// 不合法或本机读不到 / 区间非法 / ffmpeg 失败 → null。其余参数同
  /// [FushiLibraryHostService.clipVideoAudio]。
  Future<File?> clipVideoDiscTitleAudio(
    String id, {
    required String discTitle,
    required int startMs,
    required int endMs,
    int? audioStreamIndex,
    int? audioStreamCount,
    int audioChannels = 1,
    String audioBitrate = '64k',
  });
}

/// host 端「替 client 裁出视频片段原料」的**可选**能力（反馈 6nBmSBj_2W：互联远端
/// 视频的片段导出）。
///
/// 分工：host 只裁**无字幕**的原料段（本地文件、不经网络 / TLS，与 `clipaudio` 同一
/// 理由——移动端 client ffmpeg 打不开 host 自签 https / token 流）；字幕烧录留在
/// client，用它屏幕上正在显示的那份 cue（含 ASS 样式、用户调轴与字幕外观），与本机
/// 导出共用同一个导出器。与 [VideoDiscShareHost] 同范式：装没装看 [LibraryHostModules] 的槽位，不实现
/// → `/api/library/videos/<id>/clipvideo` 404、能力位 [kVideoClipExportCapability]
/// 为 false，client 提示「对端版本过低」而不发请求。
abstract interface class VideoClipExportHost {
  /// 把视频 [id] 第 [episodeIndex] 集的 `[startMs, endMs)` 逐帧精确裁成无字幕 mp4，
  /// 返回落在**独立临时目录**里的文件（调用方传完负责删该目录）。视频未知 / 没有
  /// 本地媒体文件 / 区间非法 / ffmpeg 失败 → null。[audioStreamIndex] /
  /// [audioStreamCount] 选 client 当前在听的音轨（越界回退默认轨）。
  Future<File?> clipVideoSegment(
    String id, {
    required int startMs,
    required int endMs,
    int episodeIndex = 0,
    int? audioStreamIndex,
    int? audioStreamCount,
  });
}

/// host 端「视频播放偏好跨设备同步」的**可选**能力（BUG-1620 调轴起步，播放偏好
/// 同步泛化批扩展为统一带戳字段模型：调轴 / 音轨 / 副字幕源 / 副字幕调轴）。
///
/// 与 [FushiLibraryHostService] 分开的理由同 [VideoDeletionHost]：主接口有十余个
/// 测试 fake 用 `implements` 全量实现，往主接口加方法会强制它们全部补桩。
///
/// 装没装看 [LibraryHostModules] 的槽位——没装就让 `GET/PUT /api/library/videos/<id>/playback`
/// 落 404；client 上报是 best-effort（失败只记日志），本地 prefs 已持久化，对旧
/// host 优雅降级（Never break userspace）。
abstract interface class VideoPlaybackSyncHost {
  /// 读 host 端视频 [id] 的播放偏好带戳状态。无带戳记录的字段回退行/系列级基底
  /// （时间戳 0）；id 未知返回全默认。
  Future<VideoPlaybackSyncState> getVideoPlayback(String id);

  /// 把 client 上报的播放偏好合并进 host（逐字段严格较新者胜，
  /// [VideoPlaybackSyncState.merge]）。调轴类字段越界 clamp 到
  /// ±[kVideoSubtitleDelayLimitMs]、时间戳截到 now+5min（防未来戳锁死 LWW）；
  /// host 库不存在该视频时 no-op（防任意 id 写脏 prefs）。
  Future<void> putVideoPlayback(String id, VideoPlaybackSyncState incoming);
}
