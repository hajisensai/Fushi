// 架构重构 I4（审计 model-provisioning-duplicated）对齐守卫：本机模型下载只经
// `ModelAssetManager`。以前「单飞 + 进度 + 失败原因 + 取消」写了好几份，PR #4731
// 复审时又在漫画分镜 / 超分模型里各找到一份没收编的单飞表——靠人盘点会漏，这里
// 让新漏的一处直接红。
//
// 判据按「这一类的全部下载机制」，不按某几个类名：一个文件只要
// - 用了模型专用下载原语（上游 `ModelFileDownloader`、`MangaOcrModelDownloader`、
//   ASR 服务的 `.downloadModel(`），或
// - 既开出站连接（`ResumableDownloader` / `HttpClient`（含 `createAppHttpClient`）/
//   `http.Client` / Dio / `.getUrl(` / `.openUrl(` / `http.get(`）又把响应落盘
//   （`openWrite(` / `writeAsBytes` / `writeFrom(` / `.download(` / 断点续传器），
// 就算「下载到盘的文件」，必须在下面四类里恰好落一类：
// 1. 自己就是 `ModelAsset` provider（同文件 `extends ModelAsset`）；
// 2. [_wrappedPrimitives]：只定义下载流，由登记的 provider 文件包成 `ModelAsset`
//    （守卫核对 provider 确实 `extends ModelAsset` 且经登记的库拿到它）；
// 3. [_pending]：还没收编的模型下载，写明 BUG 号（BUG 文件须存在）；
// 4. [_nonModelDownloads]：下的不是本机模型（媒体、字典、更新包……），写明是什么。
// 三张登记表都只减不增、过期即红；新写一个下载到盘的文件不登记就红——是模型就写
// provider，不是模型就登记进第 4 类并写明下的是什么。
//
// 变异实测：把 `manga_panel_model_service.dart` 换回收编前（develop）的版本——那份
// 自己 `client.getUrl` + `.part.openWrite()`、不 `extends ModelAsset`——本守卫红。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 模型专用下载原语：出现就算模型下载。
final RegExp _modelPrimitive = RegExp(
  r'ModelFileDownloader\(|MangaOcrModelDownloader\(|\.downloadModel\(',
);

/// 出站连接（含应用代理出口工厂 `createAppHttpClient` / `createAppHttpIoClient` /
/// `createAppDio`）。
final RegExp _network = RegExp(
  r'ResumableDownloader\(|HttpClient\(|createAppHttpIoClient\(|createAppDio\(|'
  r'http\.Client\(|\bDio\(|\.getUrl\(|\.openUrl\(|http\.get\(',
);

/// 把字节落盘。
final RegExp _writesFile = RegExp(
  r'openWrite\(|writeAsBytes|writeFrom\(|\.download\(|ResumableDownloader\(',
);

/// 只定义下载流、由 provider 包成 `ModelAsset` 的文件 → (包它的 provider 文件,
/// provider 经哪个库拿到它)。
const Map<String, (String, String)> _wrappedPrimitives =
    <String, (String, String)>{
      'lib/src/media/music/analysis/music_audio_analysis_models.dart': (
        'lib/src/media/music/analysis/music_audio_analysis_service.dart',
        'music_audio_analysis_models.dart',
      ),
      // Windows GPU 运行时包的下载 / 解包（直连 `getUrl`），由 `GpuRuntimeAsset` 包着。
      'lib/src/asr_host/gpu_runtime_pack.dart': (
        'lib/src/asr_host/gpu_acceleration.dart',
        'package:fushi/src/asr_host/gpu_runtime_pack.dart',
      ),
      // OCR 模型下载经引擎的 `MangaOcrService.downloadModels`（实现里用下载器）。
      '../packages/fushi_engine/lib/ocr/manga_ocr_model_downloader.dart': (
        'lib/src/media/manga/ocr/manga_ocr_model_downloads.dart',
        'package:fushi_engine/ocr/manga_ocr_service.dart',
      ),
      '../packages/fushi_engine/lib/ocr/manga_ocr_service_impl.dart': (
        'lib/src/media/manga/ocr/manga_ocr_model_downloads.dart',
        'package:fushi_engine/ocr/manga_ocr_service.dart',
      ),
    };

/// 还没收编、已登记 BUG 的模型下载（只减不增）。
const Map<String, String> _pending = <String, String>{
  'lib/src/mining/gal_loopback_voice_detector.dart': 'BUG-5696',
  'lib/src/ocr/gal_lookup_calibration_ocr.dart': 'BUG-5696',
  '../packages/fushi_engine/lib/srs/srs_rwkv_models.dart': 'BUG-5696',
  '../packages/fushi_server/lib/src/admin/admin_api.dart': 'BUG-5683',
  '../packages/fushi_server/lib/src/cli.dart': 'BUG-5683',
  '../packages/fushi_server/lib/src/commands/ocr_commands.dart': 'BUG-5683',
  // 本机 TTS 引擎包 / 声库安装（各自 `ResumableDownloader` + 自己的单飞）。
  '../packages/fushi_engine/lib/tts/local/gpt_sovits_local_package.dart':
      'BUG-5682',
  '../packages/fushi_engine/lib/tts/local/irodori_local_package.dart':
      'BUG-5682',
  '../packages/fushi_engine/lib/tts/local/voicevox_local_engine.dart':
      'BUG-5682',
};

/// 下载到盘、但下的不是本机模型的文件 → 下的是什么（只减不增）。
const Map<String, String> _nonModelDownloads = <String, String>{
  '../packages/fushi_engine/lib/utils/misc/resumable_downloader.dart':
      '断点续传原语本身（谁构造它由本守卫逐文件分类）',
  'lib/src/creator/enhancements/local_audio_enhancement.dart': '制卡单词音频',
  'lib/src/media/manga/mihon/desktop_mihon_runtime.dart': 'Mihon 扩展 / 漫画图片',
  'lib/src/media/manga/online/mokuro_moe_volume_downloader.dart': '在线漫画卷',
  'lib/src/media/music/plugin/music_plugin_download.dart': '音乐插件曲目',
  'lib/src/media/music/server/music_server_downloads.dart': '音乐服务器曲目',
  'lib/src/media/novel/web/web_novel_library.dart': '网络小说章节 / 插图',
  'lib/src/media/source_library/source_file_system.dart': '来源库远端媒体文件',
  'lib/src/media/torrent/anime_download_subscription.dart': '番剧订阅种子文件',
  'lib/src/media/video/bluray_java_runtime.dart': '蓝光 BD-J 的 Java 运行时（播放依赖）',
  'lib/src/media/video/online/anime_episode_downloader.dart': '在线番剧整集',
  'lib/src/media/video/online/anime_source_video_client.dart': '视频源扩展整集',
  'lib/src/media/video/url_stream_video.dart': '串流视频的字幕 / 附件',
  'lib/src/media/video/video_shader_downloader.dart': 'mpv 着色器',
  'lib/src/models/app_model.dart': '媒体 / 种子下载的出站客户端',
  'lib/src/onboarding/recommended_pack.dart': '新手推荐字典包',
  'lib/src/ops/ctl_library_manage_routes.dart': '按 URL 导入媒体',
  'lib/src/pages/implementations/subtitle_collection_panel.dart': '在线字幕',
  'lib/src/pages/implementations/subtitle_search_panel.dart': '在线字幕',
  'lib/src/platform/widget_snapshot_source.dart': '桌面小组件封面',
  'lib/src/reader/font_download_service.dart': '阅读器字体',
  'lib/src/sync/interconnect_package_download.dart': '互联设备间的媒体包',
  'lib/src/sync/jellyfin_video_client.dart': 'Jellyfin 视频',
  'lib/src/utils/misc/update_checker_download.dart': '应用更新包',
  'lib/src/web_browser/tab_view/web_browser_downloader.dart': '内置浏览器下载',
  '../packages/fushi_anki/lib/src/ankiconnect/ankiconnect_installer.dart':
      'AnkiConnect 插件',
  '../packages/fushi_anki/lib/src/anki_local_media.dart': '制卡单词音频',
  '../packages/fushi_dictionary/lib/src/formats/dictionary_downloader.dart':
      '字典',
  '../packages/fushi_engine/lib/media/discovery/discovery_download_queue.dart':
      '发现页媒体',
  '../packages/fushi_engine/lib/media/kavita/kavita_api.dart': 'Kavita 书籍',
  '../packages/fushi_engine/lib/media/metadata/image_download.dart': '封面图片',
  '../packages/fushi_engine/lib/media/video/bluray/aacs_configuration.dart':
      'AACS 密钥库',
  '../packages/fushi_engine/lib/media/video/media_server/media_server_resumable_download.dart':
      '媒体服务器视频',
  '../packages/fushi_engine/lib/media/video/media_server/plex/plex_api.dart':
      'Plex 视频',
  '../packages/fushi_engine/lib/media/video/metadata/anidb_title_catalog.dart':
      'AniDB 标题目录',
  '../packages/fushi_engine/lib/srs/starter/srs_starter_packs.dart': 'SRS 入门卡包',
  '../packages/fushi_engine/lib/sync/fushi_sync_server/video.part.dart':
      '同步服务端视频中转',
  '../packages/fushi_engine/lib/tts/providers/tts_http.dart': '在线 TTS 合成音频',
  '../packages/fushi_engine/lib/utils/misc/desktop_audio_clipper.dart':
      '制卡音频片段源',
  '../packages/fushi_server/lib/src/self_update/server_self_updater.dart':
      '服务端更新包',
};

List<String> _libRoots() => <String>[
  'lib',
  for (final FileSystemEntity package in Directory('../packages').listSync())
    if (package is Directory && Directory('${package.path}/lib').existsSync())
      '${package.path.replaceAll(r'\', '/')}/lib',
];

Iterable<String> _dartFiles(String root) sync* {
  for (final FileSystemEntity entity in Directory(
    root,
  ).listSync(recursive: true)) {
    if (entity is! File) continue;
    final String path = entity.path.replaceAll(r'\', '/');
    if (!path.endsWith('.dart') || path.endsWith('.g.dart')) continue;
    yield path;
  }
}

/// 去掉整行注释（含 `///`），免得注释里提到的写法被当成代码。
String _code(String source) => source
    .split('\n')
    .where((String line) => !line.trimLeft().startsWith('//'))
    .join('\n');

/// 这份代码把网络上的东西下载到盘（见文件头的判据）。
bool _downloadsToDisk(String code) =>
    _modelPrimitive.hasMatch(code) ||
    (_network.hasMatch(code) && _writesFile.hasMatch(code));

bool _isProvider(String source) =>
    RegExp(r'extends\s+ModelAsset\b').hasMatch(source);

void main() {
  test('下载到盘的文件都分了类：provider / 包着的原语 / 待收编 / 非模型', () {
    expect(Directory('lib/src/model_assets').existsSync(), isTrue);
    final List<String> offenders = <String>[];
    final List<String> providersStillRegistered = <String>[];
    final Set<String> seen = <String>{};
    for (final String root in _libRoots()) {
      for (final String path in _dartFiles(root)) {
        final String code = _code(File(path).readAsStringSync());
        if (!_downloadsToDisk(code)) continue;
        seen.add(path);
        final bool registered =
            _wrappedPrimitives.containsKey(path) ||
            _pending.containsKey(path) ||
            _nonModelDownloads.containsKey(path);
        if (_isProvider(code)) {
          if (registered) providersStillRegistered.add(path);
          continue;
        }
        if (!registered) offenders.add(path);
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          '这些文件把网络上的东西下载到盘却没分类：下的是本机模型就写一个 '
          '`ModelAsset` provider 交给 `modelAssets.ensure`（单飞 / 进度 / 取消归'
          '管理器），或把下载流登记进 _wrappedPrimitives 并由 provider 包起来；'
          '下的不是模型就登记进 _nonModelDownloads 并写明下的是什么',
    );
    expect(
      providersStillRegistered,
      isEmpty,
      reason: '已经是 ModelAsset provider 的文件不该再出现在登记表里：删掉那一条',
    );
    final List<String> stale = <String>[
      for (final String path in <String>[
        ..._wrappedPrimitives.keys,
        ..._pending.keys,
        ..._nonModelDownloads.keys,
      ])
        if (!seen.contains(path)) path,
    ];
    expect(stale, isEmpty, reason: '登记过期（已收编、已删或不再下载到盘）：从清单里删掉');
  });

  test('三张登记表互不重叠', () {
    final List<String> all = <String>[
      ..._wrappedPrimitives.keys,
      ..._pending.keys,
      ..._nonModelDownloads.keys,
    ];
    expect(all.toSet().length, all.length);
  });

  test('判据认得出收编前那种自己 getUrl + 写 .part 的模型下载', () {
    const String handRolled = '''
Future<void> _downloadOnce(File part) async {
  final HttpClient client = createAppHttpClient();
  final HttpClientRequest request = await client.getUrl(uri);
  final IOSink sink = part.openWrite();
}
''';
    expect(_downloadsToDisk(handRolled), isTrue);
    expect(_downloadsToDisk('final d = ResumableDownloader(url: u);'), isTrue);
    expect(
      _downloadsToDisk('// client.getUrl(uri); part.openWrite();'),
      isTrue,
    );
    expect(
      _downloadsToDisk(_code('// client.getUrl(uri); f.openWrite();')),
      isFalse,
    );
  });

  test('登记的下载原语确实由 provider 包着', () {
    _wrappedPrimitives.forEach((String primitive, (String, String) entry) {
      final (String provider, String via) = entry;
      final String source = File(provider).readAsStringSync();
      expect(_isProvider(source), isTrue, reason: provider);
      expect(source, contains(via), reason: '$provider 应当经 $via 用 $primitive');
    });
  });

  test('待收编登记的 BUG 文件存在', () {
    final List<String> bugs = Directory('../docs/bugs')
        .listSync()
        .map((FileSystemEntity e) => e.path.replaceAll(r'\', '/'))
        .toList();
    for (final String bug in _pending.values.toSet()) {
      expect(
        bugs.any((String path) => path.contains('/$bug-')),
        isTrue,
        reason: bug,
      );
    }
  });
}
