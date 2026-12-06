import 'package:fushi/src/media/video/seek_tracker.dart'
    show BestKnownPositionMs;

/// 断言用：把最佳已知位置交给断言（测试是 [BestKnownPositionMs.sinkMs] 这个出口的
/// 汇点，按文件登记在 `fushi_seek_target_unwrap` 的账上）。`fushi/test` 与
/// `integration_test` 一律经这一处读：不在别的测试文件里再建同类包装函数。
int? bestKnownMs(BestKnownPositionMs? position) => position?.sinkMs;
