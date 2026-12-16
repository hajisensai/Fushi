import 'package:meta/meta.dart';

/// 一条已存在笔记的**句柄**：哪一份收藏（[collection]）里的哪条笔记（[noteId]）。
///
/// 拍板台 pr5240a：note id 只在它出自的那份收藏里有意义。AnkiDroid 可以在官方版、
/// 并行版、kuma3 之间切换（kuma3 的推荐用法就是导入官方 AnkiDroid 的备份，导入后
/// 两份收藏的 note id 完全相同），AnkiConnect 可以换 profile、换连接地址。裸 `int`
/// 拿在手里跨过一次切换，就会对新那份收藏里同号的笔记做覆写 / 删除 / 打开。
/// 所以按 id 操作笔记的入口（`BaseAnkiRepository.updateMinedNote` / `deleteMinedNote` /
/// `noteFields` / `openNoteInAnki` / `findDeletedNotes` …）一律收句柄，后端把
/// [collection] 与它**这一次**解析出的收藏比对，不一致就拒绝（[AnkiNoteCollectionMismatch]），
/// 不碰笔记。
///
/// [collection] 的取值由发出句柄的后端定，各后端带各自的前缀、互不相撞：
/// - AnkiDroid：安装包名（`com.ichi2.anki`、`com.ichi2.anki.e`、kuma3 包名；native 比对）；
/// - AnkiConnect：[ankiConnectCollection]（连接地址 + 当前 profile）；
/// - Fushi 复习：[fushiReviewCollection]（句柄是复习笔记 UUID 的哈希，跨库不撞）；
/// - Anki 同步客户端：[ankiSyncClientCollection]（这个后端没有按 id 的操作）。
///
/// `null` = **不知道**是哪一份：只来自本契约之前持久化的旧数据（制卡历史、网页制卡队列
/// 的旧行）或没带收藏的旧对端。不知道就不能按 id 动它——所有按 id 的操作都拒绝，
/// 调用方要按内容重新反查（`findMatchingNotes`）拿到新句柄。出处笔记的快照（升级前存下
/// 的改卡草稿）按出处 sourceId 找回后以找回的句柄续上，见 [isRefoundAs]。
@immutable
final class AnkiNoteHandle {
  const AnkiNoteHandle({required this.collection, required this.noteId});

  /// 收藏身份；`null` = 不知道（见类注释）。
  final String? collection;

  /// 那份收藏里的 note id。
  final int noteId;

  /// 线上 / 桥接 / 持久化里与 `noteId` 并列的收藏键。只增不改：旧读者只认 `noteId`、
  /// 读出来的就是收藏不明的句柄，按 id 的操作一律被拒，不会落到别的收藏。
  static const String collectionKey = 'noteCollection';

  /// 收藏身份明确（不是旧数据）。
  bool get hasKnownCollection => collection != null;

  /// [other] 是不是同一份收藏的同一条笔记。任何一方收藏不明都不算（不知道 ≠ 相同）。
  bool sameNoteAs(AnkiNoteHandle other) =>
      collection != null &&
      collection == other.collection &&
      noteId == other.noteId;

  /// 本句柄是早先存下的快照（出处笔记的草稿原件、对端传来的原件），[refound] 是刚按
  /// **内容**（卡里唯一的出处 sourceId）在后端此刻那份收藏里重新找回的句柄：两者是不是
  /// 同一条笔记。
  ///
  /// - 快照收藏明确：同 [sameNoteAs]（同收藏同号）。切换了 Anki 应用 / profile 后，新那份
  ///   收藏里同号、同出处的笔记（导入备份）不算。
  /// - 快照收藏不明（本契约之前存下的草稿、没带收藏的旧对端）：按内容找回本身就是身份
  ///   确认，只要求同号。这是旧数据唯一能续上的路——事后无从得知它当时落在哪份收藏；
  ///   之后的写一律用 [refound]（收藏明确），身份从这一刻补齐。
  ///
  /// [refound] 收藏不明（后端没给出收藏）时恒为 false：找回的那份也说不清是哪份。
  bool isRefoundAs(AnkiNoteHandle refound) {
    if (refound.collection == null || refound.noteId != noteId) return false;
    return collection == null || collection == refound.collection;
  }

  /// 读 `{noteId, noteCollection}`（[idKey] / [collectionKey] 可换成宿主自己的键名）。
  /// 没有可用的正整数 id 时返回 null；没有收藏键 = 收藏不明。
  static AnkiNoteHandle? fromMap(
    Map<Object?, Object?> map, {
    String idKey = 'noteId',
    String collectionKey = AnkiNoteHandle.collectionKey,
  }) {
    final Object? rawId = map[idKey];
    final int? id = switch (rawId) {
      final int v => v,
      final num v => v.toInt(),
      final String v => int.tryParse(v),
      _ => null,
    };
    if (id == null || id <= 0) return null;
    final Object? rawCollection = map[collectionKey];
    return AnkiNoteHandle(
      collection: rawCollection is String && rawCollection.isNotEmpty
          ? rawCollection
          : null,
      noteId: id,
    );
  }

  /// 落库形状（`FushiDatabase.addMinedSentence` 的 `note`）：id 与收藏成对存。
  ({int noteId, String? collection}) get stored =>
      (noteId: noteId, collection: collection);

  /// `{noteId, noteCollection}`；收藏不明时不写收藏键。
  Map<String, Object?> toJson() => <String, Object?>{
    'noteId': noteId,
    if (collection != null) collectionKey: collection,
  };

  /// Fushi 复习发出的句柄的收藏身份。
  static const String fushiReviewCollection = 'fushi-review';

  /// Anki 同步客户端（本机 rslib collection）发出的句柄的收藏身份。
  static const String ankiSyncClientCollection = 'anki-sync-client';

  /// AnkiConnect 发出的句柄的收藏身份：连接地址 + Anki 当前 profile。换地址（另一台
  /// 电脑上的 Anki）或换 profile 都是另一份收藏。
  static String ankiConnectCollection({
    required String host,
    required int port,
    required String profile,
  }) => 'ankiconnect:$host:$port/$profile';

  @override
  bool operator ==(Object other) =>
      other is AnkiNoteHandle &&
      other.collection == collection &&
      other.noteId == noteId;

  @override
  int get hashCode => Object.hash(collection, noteId);

  @override
  String toString() => 'AnkiNoteHandle(${collection ?? '?'}#$noteId)';
}

/// 按句柄操作笔记时，句柄的收藏不是后端这一次解析出的那份（用户切换了 Anki 应用 /
/// profile / 连接地址），或句柄收藏不明（旧数据）。后端没碰任何笔记；调用方应按内容
/// 重新反查拿新句柄，不能退回按裸 id 操作。
///
/// 运行期状态，不是编程错误（接收方按类型 catch，不按 `StateError` 分支）。
class AnkiNoteCollectionMismatch implements Exception {
  const AnkiNoteCollectionMismatch({
    required this.handle,
    required this.currentCollection,
  });

  /// 被拒绝的句柄。
  final AnkiNoteHandle handle;

  /// 后端此刻的收藏；`null` = 问不到（未必是没有）。
  final String? currentCollection;

  @override
  String toString() =>
      'The note belongs to ${handle.collection ?? 'an unknown collection'}, '
      'but Anki is now using ${currentCollection ?? 'another collection'}';
}
