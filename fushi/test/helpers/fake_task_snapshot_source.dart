import 'dart:async';

import 'package:fushi_core/fushi_core.dart' show VideoDownloadJobRow;
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/video/download/video_download_pipeline_service.dart'
    show VideoDownloadTaskSnapshotSource;

/// 测试用快照源：订阅时用 [load] 读一次，之后每次 [refreshTaskSnapshots] 再读一次
/// 推给全部订阅者（模拟管线快照总线的「订阅 + 立刻补拉」，不起 Timer）。
class FakeTaskSnapshotSource implements VideoDownloadTaskSnapshotSource {
  FakeTaskSnapshotSource(this.load);

  final Future<Map<String, TorrentSnapshot>> Function(
    Iterable<VideoDownloadJobRow> jobs,
  )
  load;

  final List<_Watch> _watches = <_Watch>[];

  @override
  Stream<Map<String, TorrentSnapshot>> watchTaskSnapshots(
    Iterable<VideoDownloadJobRow> jobs,
  ) {
    late final _Watch watch;
    final StreamController<Map<String, TorrentSnapshot>> controller =
        StreamController<Map<String, TorrentSnapshot>>(
          onListen: () => unawaited(watch.pull()),
          onCancel: () => _watches.remove(watch),
        );
    watch = _Watch(this, List<VideoDownloadJobRow>.of(jobs), controller);
    _watches.add(watch);
    return controller.stream;
  }

  @override
  void refreshTaskSnapshots() {
    for (final _Watch watch in List<_Watch>.of(_watches)) {
      unawaited(watch.pull());
    }
  }
}

class _Watch {
  _Watch(this.source, this.jobs, this.controller);

  final FakeTaskSnapshotSource source;
  final List<VideoDownloadJobRow> jobs;
  final StreamController<Map<String, TorrentSnapshot>> controller;

  Future<void> pull() async {
    try {
      final Map<String, TorrentSnapshot> next = await source.load(jobs);
      if (!controller.isClosed) controller.add(next);
    } on Object catch (error) {
      if (!controller.isClosed) controller.addError(error);
    }
  }
}
