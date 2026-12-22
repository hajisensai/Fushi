// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/**/lib/**

import 'dart:io';

import 'package:test/test.dart';

/// App Store 2.5.19（build 32563 拒审，2026-12-01）：受限能力的实现不许进 iOS 二进制。
///
/// Dart AOT 只编根库可达的代码，所以「从 `lib/main_ios.dart` 出发经 import / export / part
/// 走不到受限文件」就是「二进制里没有它」。规则见 `docs/agent/ios-store-split.md`。
///
/// 红了不要往 [kPendingRestrictedFiles] 里加：把公共代码需要的部分移出受限目录，或者改走
/// `src/restricted/<域>_feature.dart` 的槽。
const String kIosEntry = 'fushi/lib/main_ios.dart';

/// 受限实现所在（目录以 `/` 结尾）。公共代码需要的中性文件不放在这些目录里。
const List<String> kRestrictedPaths = <String>[
  'fushi/lib/src/restricted/full/',
  'packages/fushi_engine/lib/media/torrent/',
  'packages/fushi_torrent/lib/',
  'fushi/lib/src/media/torrent/',
  'packages/fushi_engine/lib/media/video/download/',
  'packages/fushi_engine/lib/media/video/acquisition/',
  'packages/fushi_engine/lib/ai/ai_video_acquisition_assistant.dart',
  'packages/fushi_engine/lib/ai/ai_video_franchise_assistant.dart',
  'packages/fushi_engine/lib/sync/assistant/video_acquisition_assistant_host.dart',
  'fushi/lib/src/media/video/acquisition/',
  'fushi/lib/src/pages/implementations/ai_video_acquisition_page.dart',
  'fushi/lib/src/settings/settings_schema_ai_video_download.dart',
  'fushi/lib/src/media/downloads/',
  'fushi/lib/src/models/download_center_host.dart',
  'packages/fushi_engine/lib/sync/torrent_engine/',
  'packages/fushi_engine/lib/sync/subscriptions/',
  'packages/fushi_engine/lib/sync/downloads/',
  'fushi/lib/src/sync/interconnect_torrent_engine_backend.dart',
  'fushi/lib/src/sync/interconnect_subscription_client.dart',
  'fushi/lib/src/sync/interconnect_download_client.dart',
  'fushi/lib/src/sync/app_peer_torrent_engine.dart',
  'fushi/lib/src/sync/app_download_host.dart',
  'fushi/lib/src/settings/settings_schema_downloads.dart',
  'fushi/lib/src/pages/implementations/video_resource_version_group_list.dart',
  'fushi/lib/src/pages/implementations/video_download_subscriptions_panel.dart',
  'fushi/lib/src/pages/implementations/video_download_subscription_edit_dialog.dart',
  'fushi/lib/src/pages/implementations/video_download_resource_settings_section.dart',
  'fushi/lib/src/pages/implementations/video_download_jobs_panel.dart',
  'fushi/lib/src/pages/implementations/video_discovery_acquisition_dialogs.dart',
  'fushi/lib/src/pages/implementations/torrent_upload_consent_dialog.dart',
  'fushi/lib/src/pages/implementations/torrent_settings_section.dart',
  'fushi/lib/src/pages/implementations/torrent_detail_dialog.dart',
  'fushi/lib/src/pages/implementations/remote_subscriptions_section.dart',
  'fushi/lib/src/pages/implementations/remote_download_tasks_section.dart',
  'fushi/lib/src/pages/implementations/manual_download_task_dialog.dart',
  'fushi/lib/src/pages/implementations/download_relocate_dialog.dart',
  'fushi/lib/src/pages/implementations/download_location_section.dart',
  'fushi/lib/src/pages/implementations/download_backend_setup_dialog.dart',
  'fushi/lib/src/pages/implementations/browse_page.dart',
  'fushi/lib/src/pages/implementations/anime_download_dialog.dart',
  'fushi/lib/src/ops/ctl_settings_body_downloads.dart',
  'fushi/lib/src/ops/ctl_settings_body_download_resources.dart',
  'fushi/lib/src/ops/ctl_download_wire.dart',
  'fushi/lib/src/ops/ctl_download_support.dart',
  'fushi/lib/src/ops/ctl_download_subscription_routes.dart',
  'fushi/lib/src/ops/ctl_download_job_routes.dart',
  'fushi/lib/src/media/discovery/sources/',
  'fushi/lib/src/pages/implementations/bt_site_settings_section.dart',
  'fushi/lib/src/ops/ctl_settings_body_bt_sites.dart',
  'fushi/lib/src/ops/ctl_video_discovery_routes.dart',
  'fushi/lib/src/media/manga/mihon/',
  'fushi/lib/src/media/manga/online/',
  'fushi/lib/src/media/video/online/',
  'fushi/lib/src/media/manga/discovery/',
  'fushi/lib/src/media/manga/manga_global_search_page.dart',
  'fushi/lib/src/media/manga/manga_global_search_runner.dart',
  'fushi/lib/src/media/manga/manga_online_sources_view.dart',
  'fushi/lib/src/ops/ctl_online_routes.dart',
  'fushi/lib/src/ops/ctl_online_filters.dart',
  'fushi/lib/src/ops/op_descriptions_online.dart',
  'fushi/lib/src/ops/op_descriptions_online_downloads.dart',
  'fushi/lib/src/media/novel/online/',
  'packages/fushi_music/lib/src/plugin/',
  'fushi/lib/src/media/music/plugin/',
  'fushi/lib/src/media/tracking/plugin/',
  'fushi/lib/src/ops/ctl_music_plugin_routes.dart',
  'fushi/lib/src/ops/op_descriptions_music_plugin.dart',
  'packages/fushi_engine/lib/media/music/youtube/',
];

/// 待拆的存量（每行一个文件）。只减不增；空了就删掉这份基线文件。
final File _pendingFile = File('test/build/ios_import_graph_pending.txt');

final RegExp _directive = RegExp(
  r'^(?:import|export|part)\s+([^;]*);',
  multiLine: true,
);
final RegExp _uri = RegExp("'([^']+)'");

Map<String, String> _packageRoots() => <String, String>{
  'package:fushi/': 'fushi/lib/',
  for (final Directory dir in Directory(
    '../packages',
  ).listSync().whereType<Directory>())
    if (Directory('${dir.path}/lib').existsSync())
      'package:${_name(dir.path)}/': 'packages/${_name(dir.path)}/lib/',
};

String _name(String path) => path.replaceAll(r'\', '/').split('/').last;

/// 仓库内的直接依赖；条件 import 的每个分支都算（宁可多算）。
Iterable<String> _dependencies(String file, Map<String, String> roots) sync* {
  final String source = File('../$file').readAsStringSync();
  for (final RegExpMatch directive in _directive.allMatches(source)) {
    for (final RegExpMatch match in _uri.allMatches(directive[1]!)) {
      final String uri = match[1]!;
      String? target;
      for (final MapEntry<String, String> root in roots.entries) {
        if (uri.startsWith(root.key)) {
          target = root.value + uri.substring(root.key.length);
        }
      }
      if (target == null && !uri.contains(':')) {
        target = Uri.parse(file).resolve(uri).path;
      }
      if (target != null && File('../$target').existsSync()) yield target;
    }
  }
}

/// 可达文件 → 把它带进来的那个文件（入口为 null）。
Map<String, String?> _reachable(String entry) {
  final Map<String, String> roots = _packageRoots();
  final Map<String, String?> parent = <String, String?>{entry: null};
  final List<String> queue = <String>[entry];
  for (int i = 0; i < queue.length; i++) {
    for (final String next in _dependencies(queue[i], roots)) {
      if (parent.containsKey(next)) continue;
      parent[next] = queue[i];
      queue.add(next);
    }
  }
  return parent;
}

bool _isRestricted(String file) => kRestrictedPaths.any(
  (String path) => path.endsWith('/') ? file.startsWith(path) : file == path,
);

void main() {
  test('iOS 根库走不到受限实现', () {
    final Map<String, String?> reachable = _reachable(kIosEntry);
    // 防空转：解析坏了会「一个都没碰到」而假绿。
    expect(reachable.length, greaterThan(2000));
    expect(reachable, contains('fushi/lib/src/models/app_model.dart'));

    final Set<String> hit = reachable.keys.where(_isRestricted).toSet();
    final Set<String> pending = _pendingFile.existsSync()
        ? _pendingFile
              .readAsLinesSync()
              .map((String line) => line.trim())
              .where((String line) => line.isNotEmpty)
              .toSet()
        : <String>{};
    final List<String> added = hit.difference(pending).toList()..sort();
    expect(
      added.map((String file) => '$file  <-  ${reachable[file]}').toList(),
      isEmpty,
      reason: '这些受限文件会编进 iOS 二进制（docs/agent/ios-store-split.md）',
    );
    final List<String> gone = pending.difference(hit).toList()..sort();
    expect(gone, isEmpty, reason: '已经拆掉了，从 ${_pendingFile.path} 删掉这些行');
  });

  test('受限路径都存在，且其它平台的根库照样装配', () {
    for (final String path in kRestrictedPaths) {
      expect(
        path.endsWith('/')
            ? Directory('../$path').existsSync()
            : File('../$path').existsSync(),
        isTrue,
        reason: '$path 不存在：目录改名后守卫会空转',
      );
    }
    expect(
      File('lib/main.dart').readAsStringSync(),
      contains('installRestrictedFeatures();'),
    );
  });

  test('iOS 构建一律用 main_ios.dart', () {
    final String workflow = File('../.github/workflows/_build-ios.yml')
        .readAsLinesSync()
        .where((String line) => !line.trimLeft().startsWith('#'))
        .join('\n');
    final int builds = RegExp(
      r'flutter build (?:ios|ipa) --',
    ).allMatches(workflow).length;
    expect(builds, greaterThan(0));
    expect('-t lib/main_ios.dart'.allMatches(workflow).length, builds);
    expect(
      File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync(),
      contains('check_flutter_target.sh'),
    );
  });
}
