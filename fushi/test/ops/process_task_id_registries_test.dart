import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart' show processTaskEpoch;
import 'package:fushi_engine/media/discovery/discovery_download_queue.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart';

import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/media/video/video_playback_remote.dart';
import 'package:fushi/src/ops/ctl_data_wire.dart';
import 'package:fushi/src/ops/ctl_library_tasks.dart';
import 'package:fushi/src/ops/ctl_music_import_routes.dart';
import 'package:fushi/src/ops/ctl_music_routes.dart';
import 'package:fushi/src/ops/ctl_online_support.dart';
import 'package:fushi/src/settings/settings_cli_tasks.dart';

/// 进程内任务登记表的任务 id 跨进程唯一（`newProcessTaskId`）。
///
/// 任务 id 会被存档的 AI 对话记下来，续接时按它重新读状态。登记表若各自从 1 数起
/// （`t1` / `vj1` / `direct:0`），app 重启后别的任务会拿到同一个 id，续接的对话就把
/// 那个不相干任务的结果认成自己的。这里逐个登记表钉住：发出的 id 带本进程的纪元，
/// 换一张新表（= 重启后的空表）拿旧形状的 id 也查不到。
void main() {
  final Matcher ofThisProcess = contains('-$processTaskEpoch-');

  test('在线源任务（online.source.download 的小说下载）', () {
    final CtlOnlineTaskRegistry registry = CtlOnlineTaskRegistry();
    final CtlOnlineTask a = registry.start(kind: 'novel', title: 'A', total: 3);
    final CtlOnlineTask b = registry.start(kind: 'novel', title: 'B', total: 3);
    expect(a.id, ofThisProcess);
    expect(b.id, isNot(a.id));
    expect(registry.byId(a.id), same(a));
    // 重启后的新表：第一个任务不再是 t1，旧对话记下的 t1 查不到。
    final CtlOnlineTaskRegistry restarted = CtlOnlineTaskRegistry();
    final CtlOnlineTask first = restarted.start(
      kind: 'novel',
      title: 'C',
      total: 1,
    );
    expect(first.id, isNot(anyOf('t1', a.id, b.id)));
    expect(restarted.byId('t1'), isNull);
    expect(restarted.byId(a.id), isNull);
  });

  test('视频页任务', () {
    final VideoRemoteJobRegistry registry = VideoRemoteJobRegistry();
    final VideoRemoteJob job = registry.register(
      VideoRemoteJob(kind: VideoRemoteJobKind.subtitleOcr, bookUid: 'b'),
    );
    expect(job.id, ofThisProcess);
    expect(VideoRemoteJobRegistry()['vj1'], isNull);
  });

  test('直链下载队列：控制通道上的 id 是 direct: 加队列任务 id', () {
    DiscoveryDownloadTask task(String title) =>
        DiscoveryDownloadTask.forTesting(
          item: DiscoveryResourceItem(
            sourceId: 'shinnku',
            title: title,
            id: title,
            kind: DiscoveryMediaKind.game,
            payloadKind: DiscoveryPayloadKind.httpFile,
          ),
        );
    final DiscoveryDownloadTask a = task('a');
    final DiscoveryDownloadTask b = task('b');
    expect(a.taskId, ofThisProcess);
    expect(b.taskId, isNot(a.taskId));
    final String jobId = directDownloadTaskToWire(a)['jobId']! as String;
    expect(jobId, '$kCtlDirectDownloadIdPrefix${a.taskId}');
    expect(parseDirectDownloadTaskId(jobId), a.taskId);
    expect(parseDirectDownloadTaskId('direct:0'), isNot(a.taskId));
  });

  test('library / 设置 / 有声漫画导出包 / 整库识别 / 音频 CD 的任务', () async {
    final LibraryCtlTask library = LibraryCtlTaskRegistry().start(
      kind: 'attach',
      key: 'book:1',
      run: (LibraryCtlTask task) async => const <String, Object?>{},
      describe: (Object error) => '$error',
    );
    final SettingsCliTask settings = SettingsCliTaskRegistry().start(
      kind: 'update',
      run: (SettingsCliTask task) async => null,
    );
    final MangaAudioPackageTasks packages = MangaAudioPackageTasks();
    addTearDown(packages.dispose);
    final MangaAudioPackageTask package = packages.start(
      kind: MangaAudioPackageTaskKind.export,
      path: 'out.fushi-manga-audio',
      run: (MangaAudioPackageTask task) async => const <String, Object?>{},
    );
    final MusicScrapeJob scrape = MusicScrapeJobs().start(1000);
    final MusicAudioCdJob cd = MusicAudioCdJobs().start('D:/', 1000);
    final List<String> ids = <String>[
      library.id,
      settings.id,
      package.id,
      scrape.id,
      cd.id,
    ];
    expect(ids, everyElement(ofThisProcess));
    expect(ids.toSet(), hasLength(ids.length));
    // 同一毫秒起的两个任务也不重号（旧形状是 `<种类>-<毫秒>-<表内序号>`）。
    expect(MusicScrapeJobs().start(1000).id, isNot(scrape.id));
    await pumpEventQueue();
  });
}
