import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../helpers/source_guard.dart';

/// 源码守卫：app 当互联 host 时必须把代下载 / 订阅 / 通用任务三面接进
/// [FushiSyncServer]（设计 §3.3）。
///
/// 为什么要钉：这三条端点此前只在无头 fushi_server 接线，app 侧的
/// `FushiSyncServerController` 构造 server 时没传 `downloads` / `subscriptions` /
/// `hostJobs`，对端探能力位时没有这些字段、UI 里「下载到 电脑」根本不出现——而
/// 本地与 CI 全绿，因为没有任何测试沿真实装配路径跑。少传一个参数就是回到那个
/// 状态，widget 测试探不到（host 是 AppModel 整会话持有的，测试从不 start）。
void main() {
  String read(String path) => maskComments(File(path).readAsStringSync());

  test('互联域装配把三面工厂交给 FushiSyncServerController', () {
    final String src = read('lib/src/sync/sync_host_assembly.dart');
    final String flat = src.replaceAll(RegExp(r'\s+'), ' ');
    for (final String module in <String>[
      'downloads',
      'subscriptions',
      'torrentEngine',
    ]) {
      expect(
        flat,
        contains(
          '${module}Factory: _downloadHostModule( '
          '(DownloadHostModules modules) => modules.$module, )',
        ),
      );
    }
    expect(flat, contains('feature.hostModules(_downloadCenter)'));
    final String install = read(
      'lib/src/restricted/full/downloads_install.dart',
    ).replaceAll(RegExp(r'\s+'), ' ');
    expect(
      install,
      contains(
        'HostDownloadsInterconnectModule(downloadCenter.full.appDownloadHost)',
      ),
    );
    expect(
      install,
      contains(
        'HostSubscriptionsInterconnectModule( '
        'downloadCenter.full.appDownloadHost.subscriptions, )',
      ),
    );
    expect(
      flat,
      contains(
        'hostJobsFactory: HostProvided<Future<HostJobManager> Function()>( '
        '() async {',
      ),
    );
    expect(
      src,
      contains('AsrHostJobRunner('),
      reason: '通用任务面至少要挂 ASR runner，否则 /api/jobs 的 kinds 为空',
    );
    expect(
      src,
      contains('VideoSubtitleHostJobRunner('),
      reason:
          '视频字幕管线任务（kind video_subtitle）app 与 fushi_server 两端都要挂，'
          '少挂一端对端就看不到「在电脑上生成字幕」',
    );
    expect(
      src,
      contains('resolveAppVideoSubtitleRecognizer('),
      reason: 'host 任务挑识别器必须走 asr_host.dart 的同一份装配（子进程登记表）',
    );
  });

  test('FushiSyncServerController 把三面传给 FushiSyncServer', () {
    final String src = read('lib/src/sync/fushi_server_controller.dart');
    // 三面都是 FushiHostAssembly 的 required 槽位（漏一个编不过）；这里守的是「接的是 AppHostServices
    // 里那一份」，而不是在控制器里另起一个。
    expect(src, contains('downloads: services.downloadsFactory.map('));
    expect(src, contains('subscriptions: services.subscriptionsFactory.map('));
    expect(src, contains('hostJobs: services.hostJobsFactory.map('));
    expect(
      src,
      contains('await services.hostJobsFactory.valueOrNull'),
      reason: '任务管理器要 load() 磁盘记录后再挂，工厂必须被 await',
    );
  });

  test('AI 助手会话面（手机把一句话交给电脑办）接到 server，且首页与 host 共用同一份装配', () {
    final String model = read('lib/src/sync/sync_host_assembly.dart');
    expect(
      model,
      contains(
        'assistantFactory: HostProvided<HostAssistantProvider Function()>(',
      ),
    );
    expect(model, contains('() => createAppAssistantHost(_context)'));
    // 组合 provider：AI 下视频与 AI 助手并存，AI 下视频仍是首页同一份装配。
    final String assembly = read(
      'lib/src/ai/agent/ai_agent_assistant_host.dart',
    );
    expect(assembly, contains('videoAcquisitionAssistantHostFor(host)'));
    expect(assembly, contains('createAppAgentAssistantHost(host)'));
    final String controller = read('lib/src/sync/fushi_server_controller.dart');
    expect(controller, contains('assistant: services.assistantFactory.map('));
    expect(
      read('lib/src/restricted/full/video_acquisition_install.dart'),
      contains(
        'videoAcquisitionAssistant.install(createVideoAcquisitionAssistantHost)',
      ),
    );
    final String home = read(
      'lib/src/media/video/acquisition/ai_video_acquisition_launcher.dart',
    );
    expect(
      home,
      contains('createAppVideoAcquisitionService('),
      reason: '首页入口与 host 会话必须同一份端口装配，否则两边行为悄悄分叉',
    );
    expect(
      home,
      isNot(contains('VideoAcquisitionPorts(')),
      reason: '端口装配只许在 app_video_acquisition_assembly.dart 写一次',
    );
  });

  test('AppDownloadHost 的落点 / 后端判据来自下载中心同一真相源', () {
    final String src = read('lib/src/models/download_center_host.dart');
    expect(src, contains('backendTarget: currentVideoDownloadBackendTarget'));
    expect(src, contains('readyBackend: () => readyVideoDownloadBackend'));
    final String actions = read(
      'lib/src/media/downloads/torrent_download_actions.dart',
    );
    expect(
      actions,
      contains(
        'appModel.downloadCenter.full.readyVideoDownloadBackend != null',
      ),
      reason: '下载页「添加任务」与 host 能力位必须是同一个就绪判据',
    );
  });
}
