import 'package:fushi/src/reader/reading_position_driver.dart';
import 'package:fushi_engine/epub/reading_position_machine.dart';

/// [ReadingPositionDriver] 行为测用的宿主：只记录驱动器交给页面的每一件事。
///
/// 生产里实现同一接口的是阅读器页面的 `_ReaderPositionHost`（只做转发，见
/// `reader_fushi/navigation.part.dart`），它转到的页面方法由
/// `reading_position_single_owner_guard_test.dart` 钉住。
class RecordingPositionHost implements ReadingPositionHost {
  bool active = true;
  bool writable = true;

  int contentReadyChanges = 0;
  int restoresBegan = 0;
  int staleReceipts = 0;
  int settleDeferrals = 0;
  int throttleWakeups = 0;
  int viewportSamples = 0;
  final List<RestoreSucceeded> succeeded = <RestoreSucceeded>[];
  final List<RestoreFailed> failed = <RestoreFailed>[];

  /// 宿主被要求写库的锚（按顺序）。
  final List<ReadingAnchor> written = <ReadingAnchor>[];

  /// 写库时位置机里的「上次落库值」：驱动器必须先发 [PersistIssued] 再写。
  final List<ReadingAnchor?> lastPersistedAtWrite = <ReadingAnchor?>[];

  /// 真正写库的那一步（默认只记录）。
  Future<void> Function(ReadingAnchor anchor)? onWrite;

  ReadingPositionDriver? driver;

  @override
  bool get positionHostActive => active;

  @override
  void onContentReadyChanged() => contentReadyChanges++;

  @override
  void onRestoreBegan() => restoresBegan++;

  @override
  void onRestoreSucceeded(RestoreSucceeded success) => succeeded.add(success);

  @override
  void onRestoreFailed(RestoreFailed failure) => failed.add(failure);

  @override
  void onStaleRestoreReceipt() => staleReceipts++;

  @override
  void onSampleDeferredPastSettle() => settleDeferrals++;

  @override
  void onScrollThrottleElapsed() => throttleWakeups++;

  @override
  void sampleViewportNow() => viewportSamples++;

  @override
  bool get acceptsPositionWrites => writable;

  @override
  Future<void> writePosition(ReadingAnchor anchor) async {
    written.add(anchor);
    lastPersistedAtWrite.add(driver?.state.lastPersisted);
    await onWrite?.call(anchor);
  }
}
