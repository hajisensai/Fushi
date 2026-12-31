// BUG-3756 源码守卫：打开 / 播放视频、视频库页与合集详情页这些主 isolate 路径，会碰
// 用户视频文件、视频旁 sidecar、合集 / 视频封面——这些路径常落在网络盘（rclone /
// SMB / WinFsp 挂载）上，冷目录一次同步 stat / list 要数秒，UI 与同 isolate 的互联
// host 端点一起冻结。行为层由 IOOverrides 假网络盘测试钉住
// （test/media/video/video_network_mount_async_io_test.dart、
// test/media/async_file_existence_cache_test.dart、合集卡 / 合集详情页的 BUG-3756
// widget 用例）；本守卫补的是覆盖面：视频播放页体量太大、widget 测试驱动不到每条
// 字幕恢复分支，这里按文件 / 按方法钉住「不许再写同步文件调用」。
//
// 名单里剩下的同步调用只碰 app 自有临时目录（截图 / 缓冲副本 / 抽轨载荷），不在
// 守卫范围内——它们所在的文件按方法守，不按整文件守。

import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';

const Set<String> _syncFileApi = <String>{
  'existsSync',
  'statSync',
  'lengthSync',
  'listSync',
  'lastModifiedSync',
  'readAsBytesSync',
  'readAsStringSync',
  'readAsLinesSync',
  'openSync',
};

List<String> _syncCalls(AstNode scope) => <String>[
  for (final MethodInvocation call in nodesOf<MethodInvocation>(scope))
    if (_syncFileApi.contains(call.methodName.name)) call.toSource(),
];

/// 整个文件都不许出现同步文件调用。
const List<String> _wholeFiles = <String>[
  'lib/src/pages/implementations/video_fushi_page.dart',
  'lib/src/pages/implementations/video_fushi/danmaku.part.dart',
  'lib/src/media/video/video_danmaku_controller.dart',
  'lib/src/pages/implementations/video_fushi/playback_remote.part.dart',
  'lib/src/pages/implementations/media_collection_detail_page.dart',
  'lib/src/pages/implementations/video_work_detail_page.dart',
  'lib/src/media/video/metadata/video_credit_rail.dart',
  'lib/src/media/video/video_danmaku_source.dart',
  // 缺封面抽帧回填（入库后增强 worker 的封面 handler，app 的 UI isolate 上跑）。
  '../packages/fushi_engine/lib/media/library_enrichment/video_cover_enrichment.dart',
  // 书库后台维护（封面路径自愈）从库页搬进引擎，仍跑在 app 的 UI isolate。
  '../packages/fushi_engine/lib/media/video/library/video_library_maintenance.dart',
  'lib/src/media/video/subtitle/video_subtitle_generate_sheet.dart',
  // 补字幕服务已搬进引擎（服务端同一份），仍跑在 app 的 UI isolate。
  '../packages/fushi_engine/lib/media/video/subtitle/video_subtitle_backfill.dart',
  'lib/src/media/async_file_existence_cache.dart',
];

/// 文件里还有只碰临时目录的同步调用，按方法守：(文件, 方法签名开头)。
const List<(String, String)> _methods = <(String, String)>[
  (
    'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    '_restoreSecondarySubtitle',
  ),
  (
    'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    '_restoreRemoteSecondarySubtitle',
  ),
  (
    'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    '_currentExternalSubtitlePath',
  ),
  (
    'lib/src/pages/implementations/video_fushi/subtitle.part.dart',
    '_alignSubtitleToEmbeddedTracks',
  ),
  (
    'lib/src/pages/implementations/video_fushi/advanced_mining.part.dart',
    '_buildAdvancedMiningSectionsImpl',
  ),
  ('lib/src/pages/implementations/home_video_page.dart', '_buildCover'),
  (
    'lib/src/pages/implementations/home_video_page.dart',
    '_buildCollectionCover',
  ),
  (
    'lib/src/pages/implementations/home_video_page.dart',
    '_remoteCoverProvider',
  ),
  (
    'lib/src/media/video/subtitle/app_video_subtitle_service.dart',
    '_collectEpisodes',
  ),
];

void main() {
  for (final String path in _wholeFiles) {
    test('BUG-3756：$path 不许同步文件调用', () {
      final List<String> hits = _syncCalls(DartSource.file(path).unit);
      expect(hits, isEmpty, reason: '网络盘上一次同步 stat 就能冻结 UI isolate');
    });
  }

  for (final (String path, String method) in _methods) {
    test('BUG-3756：$path › $method 不许同步文件调用', () {
      expect(_syncCalls(DartSource.file(path).body(method)), isEmpty);
    });
  }
}
