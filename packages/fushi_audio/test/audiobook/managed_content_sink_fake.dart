import 'package:fushi_core/fushi_core.dart' show ManagedContentSink;

/// 测试用的 [ManagedContentSink]：只记下上报过的路径（这些测试不开账本）。
final class RecordingContentSink implements ManagedContentSink {
  /// 按上报顺序记下的路径。
  final List<String> changed = <String>[];

  @override
  Future<void> contentChanged(String path) async => changed.add(path);
}

/// 不关心上报内容的测试共用的一个。
final RecordingContentSink testContentSink = RecordingContentSink();
