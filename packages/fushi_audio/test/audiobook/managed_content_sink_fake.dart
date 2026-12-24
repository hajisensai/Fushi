import 'package:fushi_core/fushi_core.dart' show ManagedContentSink;

/// 测试用的 [ManagedContentSink]：只记下上报过的路径（这些测试不开账本）。
final class RecordingContentSink implements ManagedContentSink {
  /// 按上报顺序记下的路径。
  final List<String> changed = <String>[];

  @override
  Future<void> contentChanged(String path) async => changed.add(path);

  /// 删旧文件之前要求落盘的次数。
  int flushes = 0;

  @override
  Future<void> flushCommitsToDisk() async {
    flushes++;
    onFlush?.call();
  }

  /// 落盘那一刻的回调（看磁盘状态，或抛错模拟落不了盘）。
  void Function()? onFlush;
}

/// 不关心上报内容的测试共用的一个。
final RecordingContentSink testContentSink = RecordingContentSink();
