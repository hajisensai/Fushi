/// 一类增强作业（「单元类型 × 种类」）的实现契约：worker 只认这一个接口，新增一类增强
/// 只需写一个 [EnrichmentHandler] 并交给宿主的 worker 清单（app 与服务端各一份）。
library;

import 'package:fushi_core/fushi_core.dart';

import 'package:fushi_engine/media/library_enrichment/enrichment_job.dart';
import 'package:fushi_engine/media/library_enrichment/library_enrichment_queue.dart';

/// 一次作业的结局。
sealed class EnrichmentOutcome {
  const EnrichmentOutcome();

  /// 做完了（含「已经不需要做」：单元已删、已有封面、不是本地可处理的源）：删行。
  const factory EnrichmentOutcome.done({bool changed}) = EnrichmentDone;

  /// 失败：终态，记下原因与此刻单元的签名；签名变了或用户「重新获取」才会再试。
  const factory EnrichmentOutcome.failed(String reason, {String? signature}) =
      EnrichmentFailed;

  /// 本轮做不了、也不是失败（共享资源被别的维护动作占着）：放回 `pending`，worker 等
  /// [EnrichmentHandler.unblocked] 发信号再认领。
  const factory EnrichmentOutcome.blocked() = EnrichmentBlocked;
}

/// 见 [EnrichmentOutcome.done]。
final class EnrichmentDone extends EnrichmentOutcome {
  /// 见字段。
  const EnrichmentDone({this.changed = false});

  /// 这次真的写了产物（封面落盘、指纹落库……），UI 据此刷新；「不需要做」为 false。
  final bool changed;
}

/// 见 [EnrichmentOutcome.failed]。
final class EnrichmentFailed extends EnrichmentOutcome {
  /// 见字段。
  const EnrichmentFailed(this.reason, {this.signature});

  /// 诊断用原因（`extract-failed` / `file-missing` …）。
  final String reason;

  /// 失败时归组单元的签名；null = 拿不到（之后只有「重新获取」能放它回来）。
  final String? signature;
}

/// 见 [EnrichmentOutcome.blocked]。
final class EnrichmentBlocked extends EnrichmentOutcome {
  /// 唯一实例形态。
  const EnrichmentBlocked();
}

/// 见库文档。
abstract class EnrichmentHandler {
  /// 处理哪一类单元。
  EnrichmentUnitType get unitType;

  /// 处理哪一种作业。
  EnrichmentJobKind get kind;

  /// 对账：把「该有作业却没有」的单元入列、删掉单元已不在的作业。worker 起动时跑一次，
  /// 之后每当 [planTriggers] 发信号再跑（合并成一次）。在已登记的库后台工作里调用。
  Future<void> plan(LibraryEnrichmentQueue queue);

  /// 库里与本类单元相关的变化（新行落库、封面被清）：触发 [plan]。
  Stream<void> planTriggers();

  /// [EnrichmentOutcome.blocked] 之后，共享资源空出来时发信号。
  Stream<void> unblocked();

  /// 此刻 [unit] 的签名（文件身份）；拿不到返回 null。worker 用它复查 `failed` 作业：
  /// 签名与失败时记下的不同就放回 `pending`。
  Future<String?> signatureOf(EnrichmentUnit unit);

  /// 做一条作业。在已登记的库后台工作里调用（[token] 是它的令牌，长操作中途查取消）。
  /// 预期内的失败返回 [EnrichmentOutcome.failed]（带签名）；漏出来的 [Exception]（库忙、
  /// IO 出错）由 worker 折成 `failed`，编程错误由 worker 先把作业落成 `failed` 再上抛。
  Future<EnrichmentOutcome> run(EnrichmentJob job, DatabaseWorkToken token);
}
