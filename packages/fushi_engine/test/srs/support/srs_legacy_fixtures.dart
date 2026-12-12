// 测试夹具：造旧协议形态的事件（别的设备 / 旧版本写出来、之后经备份合并或导入进来的那种）。
//
// 本机的写入者（dot / 因果上下文）与 HLC 时钟都在内核里（native/fushi_fsrs/src/store/legacy_clock.rs、
// store/sync2/mod.rs `apply_local_on`），生产代码不再有 Dart 版；这里的两个小工具只给测试造「对端写的」数据用。
import 'dart:io';

import 'package:fushi_engine/srs/srs_backup_bundle.dart'
    show srsWriteLegacyEventsJsonl;
import 'package:fushi_engine/srs/srs_backup_merge.dart' show srsEventsOf;
import 'package:fushi_srs/fushi_srs.dart';

/// 旧协议的写入者：按序分配 dot，每条记录的因果上下文覆盖它此前写过的全部。
class LegacyEditWriter {
  /// [seen] = 写第一条之前已经见过的（默认什么都没见过）。
  LegacyEditWriter(this.writerId, {SrsCausalContext? seen})
    : _applied = seen ?? SrsCausalContext.empty();

  final String writerId;
  int _lastSeq = 0;
  SrsCausalContext _applied;

  SrsFieldEdit create({
    required String profileUid,
    required SrsEntityKind entityKind,
    required String entityId,
    required String fieldKey,
    required Object? value,
    required Hlc hlc,
    required SrsTimeSource timeSource,
    bool machine = false,
  }) {
    _lastSeq += 1;
    final SrsFieldEdit edit = SrsFieldEdit(
      profileUid: profileUid,
      entityKind: entityKind,
      entityId: entityId,
      fieldKey: fieldKey,
      dot: SrsDot(writerId, _lastSeq),
      ctx: _applied,
      value: value,
      hlc: hlc,
      timeSource: timeSource,
      machine: machine,
    );
    _applied = _applied.merge(edit.ctx).add(edit.dot);
    return edit;
  }
}

/// 旧协议写入者 [writerId] 的 HLC 来源：发出事件时取 max(可信时间, 已见过的最大 HLC)，从 [last] 接着走。
Hlc Function(int nowMs) legacyTicker(String writerId, {Hlc? last}) {
  Hlc cur = last ?? Hlc(0, 0, writerId);
  return (int nowMs) => cur = nowMs > cur.physical
      ? Hlc(nowMs, 0, writerId)
      : Hlc(cur.physical, cur.counter + 1, writerId);
}

/// 「一台设备删除了这条笔记，另一台设备同时修改了它」的旧形态夹具（BUG-5881 / 拍板 d6njR3G6zE）：把 [core] 里
/// [profileUid] 的全部数据导出成 v1 事件，再追加 [writes]——每个写入者（键）一台旧设备，各自见过导出的全部、互相没
/// 见过——写成内核 `legacy_backup_import`（`source: "events"`）读的 JSONL [out]，回写入的行数。
///
/// 新代把与修改并发的删除扣住（冲突中心「扣住的删除」），「已删 + 与删除并发的修改」只剩带旧戳的记录（v2 同步之前
/// 的事件不参与扣住，`native/fushi_fsrs/src/store/gen4/weigh.rs`），所以要从旧备份读入造。
Future<int> srsWriteLegacyConcurrentEvents(
  SrsCore core,
  String profileUid,
  File out,
  Map<
    String,
    List<(SrsEntityKind kind, String entity, String key, Object? value)>
  >
  writes, {
  required int nowMs,
}) async {
  final List<SrsEvent> events = await srsEventsOf(core, profileUid);
  SrsCausalContext seen = SrsCausalContext.empty();
  final Map<String, String> noteOfCard = <String, String>{};
  for (final SrsEvent e in events) {
    switch (e) {
      case SrsEditEvent(:final SrsFieldEdit edit):
        seen = seen.add(edit.dot);
      case SrsEntityEvent(:final SrsEntityRecord record)
          when record.kind == SrsEntityKind.card:
        if (record.payload['noteId'] case final String note) {
          noteOfCard[record.id] = note;
        }
      default:
        break;
    }
  }
  for (final MapEntry<String, List<(SrsEntityKind, String, String, Object?)>> w
      in writes.entries) {
    final LegacyEditWriter writer = LegacyEditWriter(w.key, seen: seen);
    final Hlc Function(int) tick = legacyTicker(w.key);
    for (final (SrsEntityKind kind, String entity, String key, Object? value)
        in w.value) {
      events.add(
        SrsEditEvent(
          writer.create(
            profileUid: profileUid,
            entityKind: kind,
            entityId: entity,
            fieldKey: key,
            value: value,
            hlc: tick(nowMs),
            timeSource: SrsTimeSource.wall,
          ),
        ),
      );
    }
  }
  return srsWriteLegacyEventsJsonl(events, out, noteOfCard: noteOfCard);
}
