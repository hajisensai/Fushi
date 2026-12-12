/// 入库后增强作业的值类型（设计 `docs/specs/2026-12-01-batch3-single-migration.md` §3.4）。
///
/// 落库形态是 `library_enrichment_jobs` 表（`fushi_core` `batch3_tables.dart`）；本文件是
/// 表里三列文本枚举（`unit_type` / `job_kind` / `state`）在运行期的唯一类型，读写口
/// （[LibraryEnrichmentQueue]）只经这里换成落库串，别处不写字面量。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:meta/meta.dart';

/// 增强作业挂在哪一类归组单元上（`unit_type`）。
enum EnrichmentUnitType {
  /// 一个视频库行（`video_books.book_uid`）。
  video('video'),

  /// 一本有声书（`audiobook_identities.audiobook_id`）。
  audiobook('audiobook'),

  /// 一首音乐（`music_tracks` 的 uid）。
  music('music'),

  /// 一本书（`epub_books.uid`）。
  book('book');

  const EnrichmentUnitType(this.dbValue);

  /// 落库串。
  final String dbValue;

  /// 落库串 → 枚举；不认识的串返回 null（读到更新版本写的行时不崩，交调用方跳过）。
  static EnrichmentUnitType? fromDb(String value) {
    for (final EnrichmentUnitType type in values) {
      if (type.dbValue == value) return type;
    }
    return null;
  }
}

/// 增强作业的种类（`job_kind`）。
enum EnrichmentJobKind {
  /// 封面（视频：内嵌封面 / 抽帧）。
  cover('cover'),

  /// 技术规格探测。
  specs('specs'),

  /// 内容指纹。
  fingerprint('fingerprint'),

  /// cue 切轨。
  cue('cue');

  const EnrichmentJobKind(this.dbValue);

  /// 落库串。
  final String dbValue;

  /// 落库串 → 枚举；不认识的串返回 null。
  static EnrichmentJobKind? fromDb(String value) {
    for (final EnrichmentJobKind kind in values) {
      if (kind.dbValue == value) return kind;
    }
    return null;
  }
}

/// 作业状态（`state`）。做完即删行，所以没有「完成」态。
enum EnrichmentJobState {
  /// 等 worker 认领。
  pending('pending'),

  /// 某个 worker 正在做（`claimed_by`）。进程退出后不可能还在跑：worker 起动时复位成
  /// [pending]。
  running('running'),

  /// 失败是终态：直到归组单元的签名变了（文件被换、补了 sidecar）或用户显式「重新获取」
  /// 才回到 [pending]。没有「过一会儿再试」。
  failed('failed');

  const EnrichmentJobState(this.dbValue);

  /// 落库串。
  final String dbValue;

  /// 落库串 → 枚举；不认识的串返回 null。
  static EnrichmentJobState? fromDb(String value) {
    for (final EnrichmentJobState state in values) {
      if (state.dbValue == value) return state;
    }
    return null;
  }
}

/// 一个归组单元的身份：类型 + 库身份。
@immutable
final class EnrichmentUnit {
  /// 见字段。
  const EnrichmentUnit(this.type, this.uid);

  /// 一个视频库行。
  const EnrichmentUnit.video(String bookUid)
    : this(EnrichmentUnitType.video, bookUid);

  /// 单元类型。
  final EnrichmentUnitType type;

  /// 单元的库身份（见 [EnrichmentUnitType] 各项）。
  final String uid;

  @override
  bool operator ==(Object other) =>
      other is EnrichmentUnit && other.type == type && other.uid == uid;

  @override
  int get hashCode => Object.hash(type, uid);

  @override
  String toString() => '${type.dbValue}:$uid';
}

/// 一条作业的运行期视图（表行的类型化投影）。
@immutable
final class EnrichmentJob {
  /// 见字段。
  const EnrichmentJob({
    required this.jobId,
    required this.unit,
    required this.kind,
    required this.state,
    required this.inputSignature,
    required this.attempts,
    required this.lastError,
    required this.claimedBy,
  });

  /// 表行 → 作业；三列枚举有任何一列不认识（更新版本写的行）返回 null。
  static EnrichmentJob? fromRow(LibraryEnrichmentJobRow row) {
    final EnrichmentUnitType? type = EnrichmentUnitType.fromDb(row.unitType);
    final EnrichmentJobKind? kind = EnrichmentJobKind.fromDb(row.jobKind);
    final EnrichmentJobState? state = EnrichmentJobState.fromDb(row.state);
    if (type == null || kind == null || state == null) return null;
    return EnrichmentJob(
      jobId: row.jobId,
      unit: EnrichmentUnit(type, row.unitUid),
      kind: kind,
      state: state,
      inputSignature: row.inputSignature,
      attempts: row.attempts,
      lastError: row.lastError,
      claimedBy: row.claimedBy,
    );
  }

  /// 自增作业 id。
  final int jobId;

  /// 作业挂的归组单元。
  final EnrichmentUnit unit;

  /// 作业种类。
  final EnrichmentJobKind kind;

  /// 当前状态。
  final EnrichmentJobState state;

  /// 入列（或失败）时归组单元的签名；null = 入列方不知道。
  final String? inputSignature;

  /// 失败次数。
  final int attempts;

  /// 最近一次失败原因。
  final String? lastError;

  /// 认领它的 worker；未认领为 null。
  final String? claimedBy;

  @override
  String toString() =>
      'EnrichmentJob#$jobId(${kind.dbValue} $unit ${state.dbValue})';
}
