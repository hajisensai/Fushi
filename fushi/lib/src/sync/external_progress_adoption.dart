/// 采用外部来源书级进度的唯一提交点：云同步、互联 host、Kavita、Jellyfin 各自按自己的规则
/// 裁决，决定采用之后都经这里落进单一进度仓（BUG-5655）。
library;

import 'package:fushi_audio/fushi_audio_core.dart'
    show
        AdoptedProgressWrite,
        DecidedAgainst,
        ReaderCharAnchor,
        ReaderProgressOutcome,
        ReaderProgressStore;
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;

/// 把外部来源的位置写成 [bookUid] 的书级进度，只做比较后写入：[decidedAgainst] 是裁决时读到
/// 的本地行的时间戳（没有行为 0），它必填——裁决与写入之间隔着网络，本地行若已被别的写者
/// 改写就放弃，绝不用旧裁决盖掉（BUG-3537）。
///
/// [sourceStamp] 是来源上那次进度真实发生的时刻，原样交来，毒戳由进度仓截断；
/// [raiseAboveLocal] 见 [AdoptedProgressWrite]。[alongside] 与写入同一个事务。
Future<ReaderProgressOutcome> adoptExternalProgress(
  FushiDatabase db, {
  required String bookUid,
  required int sectionIndex,
  required int normCharOffset,
  required ReaderCharAnchor charAnchor,
  required int sourceStamp,
  required int decidedAgainst,
  bool raiseAboveLocal = false,
  Future<void> Function()? alongside,
}) => ReaderProgressStore(db).commit(
  AdoptedProgressWrite(
    bookUid: bookUid,
    sectionIndex: sectionIndex,
    normCharOffset: normCharOffset,
    charAnchor: charAnchor,
    sourceStamp: sourceStamp,
    guard: DecidedAgainst(decidedAgainst),
    raiseAboveLocal: raiseAboveLocal,
  ),
  alongside: alongside,
);
