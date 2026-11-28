import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart'
    show ProcessLocalTable, processLocalEpoch;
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

/// 进程内登记表 / 结果暂存发的 id 跨进程唯一（`newProcessLocalId`）。
///
/// 这些 id 会被存档的 AI 对话、CLI 用户记下来，之后按它重新读状态 / 取结果。发号的
/// 地方若各自从 1 数起（`t1` / `vj1` / `direct:0` / `r1` / `vw1`），app 重启后别的对象
/// 会拿到同一个 id，持有者就把那个不相干对象认成自己的。这里逐个钉住：发出的 id
/// 带本进程的纪元，换一张新表（= 重启后的空表）拿旧形状的 id 也查不到。
/// 「不许自己写计数器」本身由 process_local_id_guard_test.dart 守。
void main() {
  final Matcher ofThisProcess = contains('-$processLocalEpoch-');

  test('在线源任务（online.source.download 的小说下载）', () {
    final CtlOnlineTaskRegistry registry = CtlOnlineTaskRegistry();
    final CtlOnlineTask a = registry.start(kind: 'novel', title: 'A', total: 3);
    final CtlOnlineTask b = registry.start(kind: 'novel', title: 'B', total: 3);
    expect(a.id.value, ofThisProcess);
    expect(b.id, isNot(a.id));
    expect(registry.byId(a.id.value), same(a));
    // 重启后的新表：第一个任务不再是 t1，旧对话记下的 t1 查不到。
    final CtlOnlineTaskRegistry restarted = CtlOnlineTaskRegistry();
    final CtlOnlineTask first = restarted.start(
      kind: 'novel',
      title: 'C',
      total: 1,
    );
    expect(first.id.value, isNot(anyOf('t1', a.id.value, b.id.value)));
    expect(restarted.byId('t1'), isNull);
    expect(restarted.byId(a.id.value), isNull);
  });

  test('结果暂存（discover / 视频发现作品与资源 / 在线字幕候选 / 整理撤销回执）', () {
    final ProcessLocalTable<String> cache = ProcessLocalTable<String>(
      'vw',
      capacity: 2,
    );
    final String a = cache.put('a').value;
    final String b = cache.put('b').value;
    expect(a, startsWith('vw-$processLocalEpoch-'));
    expect(b, isNot(a));
    expect(cache[' $a '], 'a', reason: 'CLI 传来的 id 两端可能带空白');
    final String c = cache.put('c').value;
    expect(cache[a], isNull, reason: '超出容量丢最旧的');
    expect(cache[b], 'b');
    expect(cache[c], 'c');
    expect(cache.length, 2);
    expect(cache.take(b), 'b');
    expect(cache[b], isNull, reason: '取走的回执不能再取第二次');
    // 重启后的新暂存：旧对话 / CLI 用户记着的 id（不管新旧形状）都查不到，而不是
    // 落到新进程里的第一条结果上。
    final ProcessLocalTable<String> restarted = ProcessLocalTable<String>('vw');
    final String first = restarted.put('other').value;
    expect(first, isNot(anyOf('vw1', a, b, c)));
    expect(restarted['vw1'], isNull);
    expect(restarted[c], isNull);
  });

  test('视频页任务', () {
    final VideoRemoteJobRegistry registry = VideoRemoteJobRegistry();
    final VideoRemoteJob job = registry.register(
      VideoRemoteJob(kind: VideoRemoteJobKind.subtitleOcr, bookUid: 'b'),
    );
    expect(job.id.value, ofThisProcess);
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
    expect(a.taskId.value, ofThisProcess);
    expect(b.taskId, isNot(a.taskId));
    final String jobId = directDownloadTaskToWire(a)['jobId']! as String;
    expect(jobId, '$kCtlDirectDownloadIdPrefix${a.taskId}');
    expect(parseDirectDownloadTaskId(jobId), a.taskId.value);
    expect(parseDirectDownloadTaskId('direct:0'), isNot(a.taskId.value));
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
      library.id.value,
      settings.id.value,
      package.id.value,
      scrape.id.value,
      cd.id.value,
    ];
    expect(ids, everyElement(ofThisProcess));
    expect(ids.toSet(), hasLength(ids.length));
    // 同一毫秒起的两个任务也不重号（旧形状是 `<种类>-<毫秒>-<表内序号>`）。
    expect(MusicScrapeJobs().start(1000).id, isNot(scrape.id));
    await pumpEventQueue();
  });
}
