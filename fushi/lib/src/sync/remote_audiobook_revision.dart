/// 本机与互联对端「上一次对齐时」各是哪个内容版本：本机从 host 整包下载、或把自己
/// 那份推给 host 之后，记下 host 的 `contentRevision`（[RemoteAudiobookRevisionRecord.revision]）
/// 和本机此刻的内容版本（[RemoteAudiobookRevisionRecord.localRevision]）。之后：
/// - host 清单里的版本不同 = host 上换过音频 / 字幕：书架提示「有更新」，同步 sweep
///   在本机没改过时自动拉（BUG-6374）；
/// - 本机的版本不同 = 本机换过（例如有声书制作台补做了几章）：同步 sweep 在 host
///   没改过时自动推（BUG-6374）；
/// - 两边都改过 = 冲突，两边都不动，交用户。判定只在 [decideRemoteAudiobookUpdate]。
///
/// 冲突本身也记在同一条记录里（[RemoteAudiobookRevisionRecord.conflictRevision]）：书架
/// 据此给出「保留本机这份」，用户选了（[RemoteAudiobookRevisionRecord.keepLocal]）下一轮
/// sweep 就推本机这份；「用对端那份」就是书架原有的「下载更新」。
///
/// 存在一个设备本地偏好（[kInterconnectAudiobookRevisionsPrefKey]，JSON）里：互联
/// 下载没有落库的下载记录（`InterconnectDownloadManager` 的任务只在内存里），而加列
/// 是跨端 schema 迁移。键是本机身份：EPUB 有声书按本机 bookKey，纯字幕书按 uid
/// （[remoteAudiobookRevisionKeyForBook] / [remoteAudiobookRevisionKeyForSrt]）。
/// 一本书对**每个来源**（每台配对过的 host）各有一条记录（[RemoteAudiobookRevisionTable]）：
/// 对齐点是「本机与那一台」之间的事实，跟甲同步不能改写跟乙的对齐点，否则换着连两台 host
/// 时每次都丢掉另一台的对齐点，分不清是谁改过（BUG-6374）。
/// 读写见 `remote_audiobook_revision_store.dart`；本文件只放纯函数。
library;

import 'dart:convert';

import 'package:fushi_engine/sync/audiobook_content_fingerprint.dart'
    show audiobookFingerprintIsExact;
import 'package:fushi_engine/sync/audiobook_content_revision.dart'
    show audiobookRevisionsComparable;

/// 偏好键（设备本地，`SyncRepository` 的设备本地键清单里登记）。
const String kInterconnectAudiobookRevisionsPrefKey =
    'interconnect_audiobook_revisions';

/// 一条对齐记录：从哪个来源（来源种类 + 互联对端身份，见
/// `remoteAudiobookRevisionSourceId`）、对齐时 host 报的内容版本，以及对齐时本机的
/// 内容版本（`audiobookContentState`，本机的逻辑路径 + 大小 + 修改时刻 + cue 代次算出，与 host 的值
/// 不可互比，只与本机下一次算的值比）。
///
/// [localRevision] 为 null 是这项功能之前写下的旧记录（只记了下载时 host 的版本）。
/// [revision] 为 null 是「从没对齐过、只记着冲突」的记录（两端各有一份、指纹不同，
/// 见 [decideRemoteAudiobookUpdate]）。两者至少有一个。
class RemoteAudiobookRevisionRecord {
  const RemoteAudiobookRevisionRecord({
    required this.sourceId,
    required this.revision,
    this.localRevision,
    this.conflictRevision,
    this.keepLocal = false,
  }) : assert(revision != null || conflictRevision != null);

  final String sourceId;

  /// 上一次对齐时 host 的内容版本；从没对齐过为 null。
  final String? revision;

  /// 上一次对齐时本机的内容版本（与 [revision] 同一刻）。
  final String? localRevision;

  /// sweep 判出冲突时 host 的内容版本；没有冲突为 null。只在 host 仍是这一版时有效：
  /// host 之后又变了，冲突要重新判。
  final String? conflictRevision;

  /// 用户在书架上对这次冲突选了「保留本机这份」：下一轮 sweep 推本机这份。只对
  /// [conflictRevision] 那一版 host 内容有效。
  final bool keepLocal;

  /// 换来源（配对账本把 host 旧键并进规范键时），其余字段原样保留。
  RemoteAudiobookRevisionRecord withSource(String source) =>
      RemoteAudiobookRevisionRecord(
        sourceId: source,
        revision: revision,
        localRevision: localRevision,
        conflictRevision: conflictRevision,
        keepLocal: keepLocal,
      );

  Map<String, Object?> toJson() => <String, Object?>{
    'source': sourceId,
    if (revision != null) 'rev': revision,
    if (localRevision != null) 'local': localRevision,
    if (conflictRevision != null) 'conflict': conflictRevision,
    if (keepLocal) 'keepLocal': true,
  };

  static RemoteAudiobookRevisionRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? source = raw['source'];
    if (source is! String || source.isEmpty) return null;
    final String? rev = _nonEmptyString(raw['rev']);
    final String? conflict = _nonEmptyString(raw['conflict']);
    if (rev == null && conflict == null) return null;
    return RemoteAudiobookRevisionRecord(
      sourceId: source,
      revision: rev,
      localRevision: _nonEmptyString(raw['local']),
      conflictRevision: conflict,
      keepLocal: conflict != null && raw['keepLocal'] == true,
    );
  }

  static String? _nonEmptyString(Object? value) =>
      value is String && value.isNotEmpty ? value : null;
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

/// 偏好里的整张表：记录键 → 来源 → 记录。
class RemoteAudiobookRevisionTable {
  RemoteAudiobookRevisionTable();

  /// 解码偏好里的 JSON；空串 / 坏 JSON / 坏条目一律跳过（不抛）。每个键的值是一条记录
  /// （只有一个来源，也是旧版本唯一的形状）或记录数组。
  factory RemoteAudiobookRevisionTable.decode(String raw) {
    final RemoteAudiobookRevisionTable table = RemoteAudiobookRevisionTable();
    if (raw.isEmpty) return table;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return table;
    }
    if (decoded is! Map) return table;
    for (final MapEntry<Object?, Object?> e in decoded.entries) {
      final Object? key = e.key;
      if (key is! String) continue;
      final Object? value = e.value;
      for (final Object? item in value is List ? value : <Object?>[value]) {
        final RemoteAudiobookRevisionRecord? record =
            RemoteAudiobookRevisionRecord.fromJson(item);
        if (record != null) table.put(key, record);
      }
    }
    return table;
  }

  final Map<String, Map<String, RemoteAudiobookRevisionRecord>> _byKey =
      <String, Map<String, RemoteAudiobookRevisionRecord>>{};

  Iterable<String> get keys => _byKey.keys;

  /// 本机这本书（记录键 [key]）与来源 [sourceId] 之间的记录。
  RemoteAudiobookRevisionRecord? of(String key, String sourceId) =>
      _byKey[key]?[sourceId];

  /// 与来源 [sourceId] 之间的全部记录：记录键 → 记录。
  Map<String, RemoteAudiobookRevisionRecord> forSource(
    String sourceId,
  ) => <String, RemoteAudiobookRevisionRecord>{
    for (final MapEntry<String, Map<String, RemoteAudiobookRevisionRecord>> e
        in _byKey.entries)
      e.key: ?e.value[sourceId],
  };

  /// 写下一条记录，只替换**同一来源**的那条。
  void put(String key, RemoteAudiobookRevisionRecord record) =>
      (_byKey[key] ??=
              <String, RemoteAudiobookRevisionRecord>{})[record.sourceId] =
          record;

  /// 删掉与来源 [sourceId] 之间的那条，别的来源不动。
  void remove(String key, String sourceId) {
    final Map<String, RemoteAudiobookRevisionRecord>? records = _byKey[key];
    if (records == null) return;
    records.remove(sourceId);
    if (records.isEmpty) _byKey.remove(key);
  }

  /// 把来源 [from] 的记录全部并进来源 [into]（同一台 host 的旧键 → 规范键），返回有没有
  /// 改动。两边都有时留 [into] 的；它若从没对齐过，就取有对齐点的那条——两条都是同一台
  /// host 的真实对齐点，用哪条判都不会把改动过的一端当成没改过。
  bool mergeSources(Set<String> from, String into) {
    bool changed = false;
    for (final Map<String, RemoteAudiobookRevisionRecord> records
        in _byKey.values) {
      for (final String source in from) {
        if (source == into) continue;
        final RemoteAudiobookRevisionRecord? old = records.remove(source);
        if (old == null) continue;
        changed = true;
        final RemoteAudiobookRevisionRecord? kept = records[into];
        if (kept == null || (kept.revision == null && old.revision != null)) {
          records[into] = old.withSource(into);
        }
      }
    }
    return changed;
  }

  /// [RemoteAudiobookRevisionTable.decode] 的逆；空表编码成空串（偏好被删掉）。
  String encode() => _byKey.isEmpty
      ? ''
      : jsonEncode(<String, Object?>{
          for (final MapEntry<
                String,
                Map<String, RemoteAudiobookRevisionRecord>
              >
              e
              in _byKey.entries)
            e.key: e.value.length == 1
                ? e.value.values.single.toJson()
                : <Object?>[
                    for (final RemoteAudiobookRevisionRecord r
                        in e.value.values)
                      r.toJson(),
                  ],
        });
}

/// host 上的内容是否比上一次对齐时新：只有「本机记过、来源相同、host 报了版本、
/// 两者不同」才算。没记过（这项功能之前下的书、本机自己导入的书）、换了来源、
/// 旧 host 不报版本，一律不提示——不知道就不说。只记着冲突、从没对齐过的记录
/// （[RemoteAudiobookRevisionRecord.revision] 为 null）算有更新：对端那份确实与本机不同。
/// host 升级换了版本算法（[audiobookRevisionsComparable] 为 false）也不提示：值必然不同，
/// 说明不了内容变没变，下一轮 sweep 按指纹重新对齐。
bool remoteAudiobookUpdateAvailable({
  required RemoteAudiobookRevisionRecord? stored,
  required String sourceId,
  required String? remoteRevision,
}) =>
    stored != null &&
    remoteRevision != null &&
    remoteRevision.isNotEmpty &&
    stored.sourceId == sourceId &&
    stored.revision != remoteRevision &&
    (stored.revision == null ||
        audiobookRevisionsComparable(stored.revision!, remoteRevision));

/// 书架上的这本有声书此刻是否处在 sweep 判出的冲突里（两端都改过、或早已分叉）：
/// 记录来自当前对端、记着冲突，且 host 仍是判出冲突时那一版。
bool remoteAudiobookInConflict({
  required RemoteAudiobookRevisionRecord? stored,
  required String sourceId,
  required String? remoteRevision,
}) =>
    stored != null &&
    stored.sourceId == sourceId &&
    stored.conflictRevision != null &&
    stored.conflictRevision == remoteRevision;

/// 书架上哪些本机 EPUB 有声书处在冲突里（[remoteAudiobookInConflict]），返回记录键集合。
/// 参数同 [remoteAudiobookUpdateKeys]；纯字幕书不进自动 sweep，也就不会有冲突。
Set<String> remoteAudiobookConflictKeys({
  required Map<String, String> bookRefetch,
  required Map<String, String> remoteRevisions,
  required Map<String, RemoteAudiobookRevisionRecord> stored,
  required String sourceId,
}) => <String>{
  for (final MapEntry<String, String> e in bookRefetch.entries)
    if (remoteAudiobookInConflict(
      stored: stored[remoteAudiobookRevisionKeyForBook(e.key)],
      sourceId: sourceId,
      remoteRevision: remoteRevisions[e.value],
    ))
      remoteAudiobookRevisionKeyForBook(e.key),
};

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

  /// 把两端此刻的版本记成对齐点，不传输：两端本来就是同一份内容（指纹相同）。之后哪一端
  /// 再改，另一端就跟上。
  adopt,

  /// 只有本机改过：把本机这份推给 host。
  push,

  /// 只有 host 改过：拉 host 那份覆盖本机。
  pull,

  /// 两端都改过、或从没对齐过而内容不同：都不动，记下冲突，交用户在书架上选。
  conflict,
}

/// 一本两端都有音频的有声书在这一轮同步里该推、该拉还是不动——**唯一判定处**。
///
/// [stored]：这本书的记录；[sourceId]：当前对端（来源种类 + host 键）；
/// [localRevision] / [remoteRevision]：本机 / host 此刻的内容版本（旧 host 不报 =
/// null）；[localFingerprint] / [remoteFingerprint]：两端此刻跨设备可比的内容指纹
/// （`audiobookContentFingerprint`；旧 host 不报 = null = 无从比较）。
///
/// 只有能**证明**只有一端改过时才自动跟随；其余一律不覆盖任何一端：
///
/// - 用户对 host 当前这一版选过「保留本机这份」：推。
/// - 完整的对齐点：只有本机变 → 推；只有 host 变 → 拉；都没变 → 不动（还挂着冲突的话
///   adopt，清掉它）；都变 → 指纹相同就 adopt（两端改成了同一份），否则冲突。
/// - 没有与这台 host 的对齐点：指纹相同 → adopt；不同 → 冲突；无从比较 → 不动。
/// - 旧记录（只有下载时 host 的版本）：指纹相同 → adopt；不同 → host 没变说明是本机改的，
///   推，host 变了 → 冲突；无从比较 → 不动，书架照旧提示「有更新」。
///
/// 「无从比较」不能当成一样：记成对齐点之后，host 一改就会把本机可能早就不同的那份盖掉。
/// 冲突也不按章节多少、修改时刻自动选边（拍板 pr5408：两边都改过一律由用户选）。
///
/// 版本变了只说明「可能改过」（文件被重新拷贝、同样的 cue 重写一遍也会变），所以只有一端
/// 变时也先看指纹：两端指纹相同、且是精确指纹（[audiobookFingerprintIsExact]）就 adopt，不
/// 把一字未改的几百 MB 传一遍；近似指纹看不出只换了音频的改动，仍照传。
///
/// 对齐点是另一代版本算法记的（[audiobookRevisionsComparable] 为 false）：两个值不可比，
/// 当成没有对齐点。
RemoteAudiobookUpdate decideRemoteAudiobookUpdate({
  required RemoteAudiobookRevisionRecord? stored,
  required String sourceId,
  required String localRevision,
  required String? remoteRevision,
  String? localFingerprint,
  String? remoteFingerprint,
}) {
  if (remoteRevision == null || remoteRevision.isEmpty) {
    return RemoteAudiobookUpdate.none;
  }
  final RemoteAudiobookRevisionRecord? own =
      stored != null && stored.sourceId == sourceId ? stored : null;
  if (own != null && own.keepLocal && own.conflictRevision == remoteRevision) {
    return RemoteAudiobookUpdate.push;
  }
  final bool? sameContent =
      localFingerprint == null ||
          localFingerprint.isEmpty ||
          remoteFingerprint == null ||
          remoteFingerprint.isEmpty
      ? null
      : localFingerprint == remoteFingerprint;
  final String? alignedRemote = own?.revision;
  final String? alignedLocal = own?.localRevision;
  if (own == null ||
      alignedRemote == null ||
      !audiobookRevisionsComparable(alignedRemote, remoteRevision) ||
      (alignedLocal != null &&
          !audiobookRevisionsComparable(alignedLocal, localRevision))) {
    return switch (sameContent) {
      true => RemoteAudiobookUpdate.adopt,
      false => RemoteAudiobookUpdate.conflict,
      null => RemoteAudiobookUpdate.none,
    };
  }
  final bool remoteChanged = alignedRemote != remoteRevision;
  if (alignedLocal == null) {
    return switch (sameContent) {
      true => RemoteAudiobookUpdate.adopt,
      false =>
        remoteChanged
            ? RemoteAudiobookUpdate.conflict
            : RemoteAudiobookUpdate.push,
      null => RemoteAudiobookUpdate.none,
    };
  }
  final bool localChanged = alignedLocal != localRevision;
  final bool unchangedContent =
      sameContent == true && audiobookFingerprintIsExact(localFingerprint!);
  return switch ((localChanged, remoteChanged)) {
    (false, false) =>
      own.conflictRevision == null
          ? RemoteAudiobookUpdate.none
          : RemoteAudiobookUpdate.adopt,
    (true, false) =>
      unchangedContent
          ? RemoteAudiobookUpdate.adopt
          : RemoteAudiobookUpdate.push,
    (false, true) =>
      unchangedContent
          ? RemoteAudiobookUpdate.adopt
          : RemoteAudiobookUpdate.pull,
    (true, true) =>
      sameContent == true
          ? RemoteAudiobookUpdate.adopt
          : RemoteAudiobookUpdate.conflict,
  };
}
