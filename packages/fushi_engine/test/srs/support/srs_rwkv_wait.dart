import 'dart:async';

import 'package:fushi_engine/srs/srs_rwkv_service.dart';
import 'package:test/test.dart';

/// 等 RWKV 服务进入 [want] 阶段：按 [SrsRwkvService.statusChanges] 事件等，不按墙钟轮询。
///
/// 以前各用例写「最多 N 次 × 几毫秒」的轮询，等于给准备 / 失败设了一个与机器速度挂钩的
/// 隐式时限，慢节点（self-linux）上 1 秒内没就绪就伪红。这里先看当前状态，已经到了就返回；
/// 否则同步订阅状态流（状态先写 `status` 再发事件，同一 isolate 里不会漏掉中间那条）。
/// 等 [SrsRwkvPhase.ready] 时进入 `failed` 直接判失败，免得一直挂到用例超时。
Future<void> srsRwkvAwaitPhase(
  SrsRwkvService service,
  SrsRwkvPhase want,
) async {
  bool reached(SrsRwkvStatus s) {
    if (s.phase == want) return true;
    if (want == SrsRwkvPhase.ready && s.phase == SrsRwkvPhase.failed) {
      fail('RWKV service failed instead of becoming ready: ${s.error}');
    }
    return false;
  }

  if (reached(service.status)) return;
  await service.statusChanges.firstWhere(reached);
}
