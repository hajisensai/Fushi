import 'package:fushi/src/media/acquisition/media_acquisition_backends.dart';
import 'package:fushi/src/ops/ctl_ai_download_session.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/restricted/online_novel_feature.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';

/// 控制通道（CLI / AI 操作目录）里小说在线源那一支的登记槽。路由声明与参数校验在
/// `ctl_online_routes.dart`，过了 `kindGate` 才会取它。
final RestrictedSlot<OnlineNovelOpsFeature> onlineNovelOpsFeature =
    RestrictedSlot<OnlineNovelOpsFeature>('online novel ops');

abstract interface class OnlineNovelOpsFeature {
  OnlineNovelCtl ctl(OpContext context);

  /// [candidate] 出自小说在线源时启动可查进度 / 可取消的整本下载任务；别的来源的候选
  /// 返回 null，由调用方走通用入口。
  Future<CtlMediaAcquireOutcome>? startAcquisitionTask(
    OpContext context,
    MediaAcquisitionCandidate candidate,
  );
}

/// `kind=novel` 的在线源操作。每个方法返回该路由的应答体；失败抛 `CtlFailure`。
abstract interface class OnlineNovelCtl {
  /// 本地状态已读出的宿主；旧状态导入没完成时抛 503。
  Future<OnlineNovelHost> readyHost();

  Future<Map<String, Object?>> listSources();

  Future<Map<String, Object?>> search(
    String sourceId,
    String query, {
    required int page,
  });

  Future<Map<String, Object?>> work(String sourceId, String url);

  Future<Map<String, Object?>> addToShelf(String sourceId, String url);

  /// 整本 / 选章（[chapters]，null = 全部）下载，应答是任务快照。
  Future<Map<String, Object?>> download(
    String sourceId,
    String url, {
    String? chapters,
  });

  Future<Map<String, Object?>> setSourceSettings(
    String sourceId, {
    bool? enabled,
    bool? pinned,
  });

  Future<void> clearSourceData(String sourceId);

  Future<Map<String, Object?>> filters(String sourceId);

  /// 浏览页的一页：[query] 非空是搜索，否则是 [listing]（缺省热门）+ [filters]。
  Future<Map<String, Object?>> browse(
    String sourceId, {
    required int page,
    String? listing,
    String? query,
    required Map<String, String> filters,
  });
}
