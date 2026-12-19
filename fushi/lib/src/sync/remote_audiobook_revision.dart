/// 本机与互联对端「上一次对齐时」各是哪个内容版本：本机从 host 整包下载、或把自己
/// 那份推给 host 之后，记下 host 的 `contentRevision`（[RemoteAudiobookRevisionRecord.revision]）
/// 和本机此刻的内容版本（[RemoteAudiobookRevisionRecord.localRevision]）。之后：
/// - host 清单里的版本不同 = host 上换过音频 / 字幕：书架提示「有更新」，同步 sweep
///   在本机没改过时自动拉（BUG-6282）；
/// - 本机的版本不同 = 本机换过（例如有声书制作台补做了几章）：同步 sweep 在 host
///   没改过时自动推（BUG-6282）；
/// - 两边都改过 = 冲突，两边都不动，交用户。判定只在 [decideRemoteAudiobookUpdate]。
///
/// 存在一个设备本地偏好（[kInterconnectAudiobookRevisionsPrefKey]，JSON）里：互联
/// 下载没有落库的下载记录（`InterconnectDownloadManager` 的任务只在内存里），而加列
/// 是跨端 schema 迁移。键是本机身份：EPUB 有声书按本机 bookKey，纯字幕书按 uid
/// （[remoteAudiobookRevisionKeyForBook] / [remoteAudiobookRevisionKeyForSrt]）。
/// 读写见 `remote_audiobook_revision_store.dart`；本文件只放纯函数。
library;

import 'dart:convert';

/// 偏好键（设备本地，`SyncRepository` 的设备本地键清单里登记）。
const String kInterconnectAudiobookRevisionsPrefKey =
    'interconnect_audiobook_revisions';

/// 一条对齐记录：从哪个来源（来源种类 + 互联对端身份，见
/// `remoteAudiobookRevisionSourceId`）、对齐时 host 报的内容版本，以及对齐时本机的
/// 内容版本（`audiobookContentState`，本机路径 + 大小 + 修改时刻算出，与 host 的值
/// 不可互比，只与本机下一次算的值比）。
///
/// [localRevision] 为 null 是这项功能之前写下的旧记录（只记了下载时 host 的版本）。
class RemoteAudiobookRevisionRecord {
  const RemoteAudiobookRevisionRecord({
    required this.sourceId,
    required this.revision,
    this.localRevision,
  });

  final String sourceId;
  final String revision;
  final String? localRevision;

  Map<String, Object?> toJson() => <String, Object?>{
    'source': sourceId,
    'rev': revision,
    if (localRevision != null) 'local': localRevision,
  };

  static RemoteAudiobookRevisionRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? source = raw['source'];
    final Object? rev = raw['rev'];
    if (source is! String || rev is! String) return null;
    if (source.isEmpty || rev.isEmpty) return null;
    final Object? local = raw['local'];
    return RemoteAudiobookRevisionRecord(
      sourceId: source,
      revision: rev,
      localRevision: local is String && local.isNotEmpty ? local : null,
    );
  }
}

/// EPUB 有声书（本机 bookKey）的记录键。
String remoteAudiobookRevisionKeyForBook(String localBookKey) =>
    'book:$localBookKey';

/// 纯字幕书（uid）的记录键。
String remoteAudiobookRevisionKeyForSrt(String uid) => 'srt:$uid';

/// 记录键对应的互联传输身份（`RemoteAudiobookInfo.identity`）：EPUB 有声书是本机
/// bookKey，纯字幕书是 uid。认不出的键返回 null。
String? remoteAudiobookWireIdentityOfKey(String key) {
  for (final String prefix in const <String>['book:', 'srt:']) {
    if (key.startsWith(prefix) && key.length > prefix.length) {
      return key.substring(prefix.length);
    }
  }
  return null;
}

/// 解码偏好里的 JSON；空串 / 坏 JSON / 坏条目一律跳过（不抛）。
Map<String, RemoteAudiobookRevisionRecord> decodeRemoteAudiobookRevisions(
  String raw,
) {
  if (raw.isEmpty) return const <String, RemoteAudiobookRevisionRecord>{};
  final Object? decoded;
  try {
    decoded = jsonDecode(raw);
  } on FormatException {
    return const <String, RemoteAudiobookRevisionRecord>{};
  }
  if (decoded is! Map) return const <String, RemoteAudiobookRevisionRecord>{};
  return <String, RemoteAudiobookRevisionRecord>{
    for (final MapEntry<Object?, Object?> e in decoded.entries)
      if (e.key case final String key)
        if (RemoteAudiobookRevisionRecord.fromJson(e.value)
            case final RemoteAudiobookRevisionRecord record)
          key: record,
  };
}

/// [decodeRemoteAudiobookRevisions] 的逆；空表编码成空串（偏好被删掉）。
String encodeRemoteAudiobookRevisions(
  Map<String, RemoteAudiobookRevisionRecord> records,
) => records.isEmpty
    ? ''
    : jsonEncode(<String, Object?>{
        for (final MapEntry<String, RemoteAudiobookRevisionRecord> e
            in records.entries)
          e.key: e.value.toJson(),
      });

/// host 上的内容是否比上一次对齐时新：只有「本机记过、来源相同、host 报了版本、
/// 两者不同」才算。没记过（这项功能之前下的书、本机自己导入的书）、换了来源、
/// 旧 host 不报版本，一律不提示——不知道就不说。
bool remoteAudiobookUpdateAvailable({
  required RemoteAudiobookRevisionRecord? stored,
  required String sourceId,
  required String? remoteRevision,
}) =>
    stored != null &&
    remoteRevision != null &&
    remoteRevision.isNotEmpty &&
    stored.sourceId == sourceId &&
    stored.revision != remoteRevision;

/// 书架上哪些本机有声书该提示「对端有更新」，返回记录键集合。
///
/// [bookRefetch]：本机 bookKey → 对端身份（EPUB 有声书的「重新拉取」候选）；
/// [srtRefetchUids]：本机已有、对端也有的纯字幕书 uid（身份就是 uid）；
/// [remoteRevisions]：对端清单里 身份 → `contentRevision`。
Set<String> remoteAudiobookUpdateKeys({
  required Map<String, String> bookRefetch,
  required Iterable<String> srtRefetchUids,
  required Map<String, String> remoteRevisions,
  required Map<String, RemoteAudiobookRevisionRecord> stored,
  required String sourceId,
}) {
  final Set<String> out = <String>{};
  void check(String key, String identity) {
    if (remoteAudiobookUpdateAvailable(
      stored: stored[key],
      sourceId: sourceId,
      remoteRevision: remoteRevisions[identity],
    )) {
      out.add(key);
    }
  }

  for (final MapEntry<String, String> e in bookRefetch.entries) {
    check(remoteAudiobookRevisionKeyForBook(e.key), e.value);
  }
  for (final String uid in srtRefetchUids) {
    check(remoteAudiobookRevisionKeyForSrt(uid), uid);
  }
  return out;
}

/// 同步 sweep 对一本两端都有音频的有声书该做什么（[decideRemoteAudiobookUpdate]）。
enum RemoteAudiobookUpdate {
  /// 两端都没变，或无从判断（旧 host 不报版本）：不动。
  none,

  /// 没有可用的对齐记录：把两端此刻的版本记成对齐点，不传输。这一刻之前两端是否
  /// 一致无从得知，之后哪一端再改，另一端就跟上。
  adopt,

  /// 只有本机改过：把本机这份推给 host。
  push,

  /// 只有 host 改过：拉 host 那份覆盖本机。
  pull,

  /// 两端都改过：都不动，报给用户。
  conflict,
}

/// 一本两端都有音频的有声书在这一轮同步里该推、该拉还是不动——**唯一判定处**。
///
/// [stored]：这本书的对齐记录；[sourceId]：当前对端（来源种类 + host 键）；
/// [localRevision]：本机此刻的内容版本；[remoteRevision]：host 清单此刻报的版本
/// （旧 host 不报 = null）。
///
/// 记录来自别的对端、或根本没有：[RemoteAudiobookUpdate.adopt]。旧记录（只有下载时
/// host 的版本）：host 没变就补记本机版本（adopt），host 变了保持原样让书架继续提示
/// 「有更新」（本机那一侧改没改过无从得知，不自动覆盖任何一边）。
RemoteAudiobookUpdate decideRemoteAudiobookUpdate({
  required RemoteAudiobookRevisionRecord? stored,
  required String sourceId,
  required String localRevision,
  required String? remoteRevision,
}) {
  if (remoteRevision == null || remoteRevision.isEmpty) {
    return RemoteAudiobookUpdate.none;
  }
  if (stored == null || stored.sourceId != sourceId) {
    return RemoteAudiobookUpdate.adopt;
  }
  final bool remoteChanged = stored.revision != remoteRevision;
  final String? storedLocal = stored.localRevision;
  if (storedLocal == null) {
    return remoteChanged
        ? RemoteAudiobookUpdate.none
        : RemoteAudiobookUpdate.adopt;
  }
  final bool localChanged = storedLocal != localRevision;
  return switch ((localChanged, remoteChanged)) {
    (false, false) => RemoteAudiobookUpdate.none,
    (true, false) => RemoteAudiobookUpdate.push,
    (false, true) => RemoteAudiobookUpdate.pull,
    (true, true) => RemoteAudiobookUpdate.conflict,
  };
}
