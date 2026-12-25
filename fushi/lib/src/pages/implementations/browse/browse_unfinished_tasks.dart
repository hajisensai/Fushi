import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:fushi/src/media/audiobook/audiobook_transcribe_tasks_section.dart';
import 'package:fushi/src/media/discovery/discovery_download_tasks_section.dart';
import 'package:fushi/src/media/download_tasks/download_task_entry.dart';
import 'package:fushi/src/media/download_tasks/download_task_share.dart';
import 'package:fushi/src/media/download_tasks/manga_download_tasks_section.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/home_nav_peek.dart'
    show loadDownloadTaskSnapshot;
import 'package:fushi/src/sync/interconnect_download_manager.dart';
import 'package:fushi/src/utils/misc/engine_listenable.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 还没完的任务：需要处理 / 进行中 / 排队 / 已暂停（做完、取消的不算）。
int countUnfinishedDownloadTasks(Iterable<DownloadTaskEntry> tasks) => tasks
    .where(
      (DownloadTaskEntry task) => switch (task.status) {
        DownloadTaskStatus.attention ||
        DownloadTaskStatus.active ||
        DownloadTaskStatus.queued ||
        DownloadTaskStatus.paused => true,
        DownloadTaskStatus.completed || DownloadTaskStatus.cancelled => false,
      },
    )
    .length;

/// 「下载」页签的未完成任务数：与下载页同一份来源清单（[loadDownloadTaskSnapshot]），
/// 任一来源变了就重读一次。
///
/// 不打网络、不扫盘：远端 host 的任务与「可重新入库」的漫画取下载页最近一次的结果
/// （[DownloadTaskShare]），下载页还没打开过时不计。读取串行合并：读的过程中又变了，
/// 读完只再补读一次。
class BrowseUnfinishedTaskCount extends ValueNotifier<int> {
  BrowseUnfinishedTaskCount({
    required Future<List<DownloadTaskEntry>> Function() load,
    List<Listenable> listenables = const <Listenable>[],
    List<Stream<Object?>> streams = const <Stream<Object?>>[],
  }) : _load = load,
       _listenables = listenables,
       super(0) {
    for (final Listenable listenable in _listenables) {
      listenable.addListener(_markDirty);
    }
    for (final Stream<Object?> stream in streams) {
      _subscriptions.add(
        stream.listen(
          (_) => _markDirty(),
          onError: (Object error, StackTrace stack) => ErrorLogService.instance
              .log('BrowseUnfinishedTaskCount.watch', error, stack),
        ),
      );
    }
    _markDirty();
  }

  /// 生产接线：各来源自己的变更通知。库还没就绪时恒为 0。
  factory BrowseUnfinishedTaskCount.ofApp({
    required AppModel appModel,
    required WidgetRef ref,
  }) {
    if (!appModel.isDatabaseReady) {
      return BrowseUnfinishedTaskCount(
        load: () async => const <DownloadTaskEntry>[],
      );
    }
    return BrowseUnfinishedTaskCount(
      load: () => loadDownloadTaskSnapshot(appModel: appModel, ref: ref),
      listenables: <Listenable>[
        if (AudiobookTranscribeTasksSection.appQueue(appModel)
            case final queue?)
          EngineListenable(queue),
        if (DiscoveryDownloadTasksSection.appQueue(appModel) case final queue?)
          EngineListenable(queue),
        ref.read(interconnectDownloadManagerProvider),
        DownloadTaskShare.instance,
      ],
      streams: <Stream<Object?>>[
        appModel.database.watchVideoDownloadJobs(),
        if (MangaDownloadTaskSources.ofApp(appModel).downloads
            case final downloads?)
          downloads.watchJobs(),
      ],
    );
  }

  final Future<List<DownloadTaskEntry>> Function() _load;
  final List<Listenable> _listenables;
  final List<StreamSubscription<Object?>> _subscriptions =
      <StreamSubscription<Object?>>[];

  bool _dirty = false;
  bool _running = false;
  bool _disposed = false;

  /// 只记脏、下个微任务再读：通知可能是在别的组件 build 里发出的。
  void _markDirty() {
    _dirty = true;
    if (_running || _disposed) return;
    _running = true;
    scheduleMicrotask(() => unawaited(_drain()));
  }

  Future<void> _drain() async {
    try {
      while (_dirty && !_disposed) {
        _dirty = false;
        final int count = countUnfinishedDownloadTasks(await _load());
        if (!_disposed) value = count;
      }
    } on Object catch (error, stack) {
      // 页面已卸下：读到一半的来源失效是正常收场。
      if (_disposed) return;
      ErrorLogService.instance.log(
        'BrowseUnfinishedTaskCount.load',
        error,
        stack,
      );
    } finally {
      _running = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final Listenable listenable in _listenables) {
      listenable.removeListener(_markDirty);
    }
    for (final StreamSubscription<Object?> subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    super.dispose();
  }
}
