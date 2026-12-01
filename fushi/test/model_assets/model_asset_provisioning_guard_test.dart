// 架构重构 I4（审计 model-provisioning-duplicated）对齐守卫：本机模型下载只经
// `ModelAssetManager`。以前「单飞 + 进度 + 失败原因 + 取消」写了好几份，PR #4731
// 复审时又在漫画分镜 / 超分模型里各找到一份没收编的单飞表——靠人盘点会漏，这里
// 让新漏的一处直接红。
//
// 判据按「这一类的全部下载机制」，不按某几个类名：一个文件只要
// - 用了模型专用下载原语（上游 `ModelFileDownloader`、`MangaOcrModelDownloader`、
//   ASR 服务的 `.downloadModel(`），或
// - 既能出站又把字节落盘，
// 就算「下载到盘的文件」。「能出站」按类型和响应特征认，不只认构造调用——注入进来的
// 客户端（host_bindings / asr_host 都经工厂注入）照样认得出：HTTP 客户端 / 下载器
// 类型（`HttpClient` / `http.Client` / `IOClient` / Dio / `ResumableDownloader`，含
// 应用代理出口工厂 `createAppHttpClient` 等）、`.getUrl(` / `.openUrl(` /
// `http.get(`、响应体或响应类型（`bodyBytes` / `HttpClientResponse` /
// `StreamedResponse`），或 import 了 `package:http` / `package:dio`。「落盘」=
// `openWrite(` / `writeAsBytes` / `writeFrom(` / `.download(` / `.pipe(` / 断点续传器。
// 注释（行注释、可嵌套的块注释）不参与判断；字符串里的 `//`（URL）不当注释。
//
// 下载到盘的文件必须在下面四类里恰好落一类：
// 1. 自己就是 `ModelAsset` provider（同文件 `extends ModelAsset`）——而且文件里的
//    下载只能写在 provider 类体、或从它经私有声明可达的私有声明里；公开的顶层函数 /
//    别的类里另写一条下载流就绕过了 `install`，照样红；
// 2. [_wrappedPrimitives]：只定义下载流，由登记的 provider 文件包成 `ModelAsset`
//    （守卫核对 provider 确实 `extends ModelAsset` 且经登记的库拿到它）；
// 3. [_pending]：还没收编的模型下载，写明 BUG 号（BUG 文件须存在）；
// 4. [_nonModelDownloads]：下的不是本机模型（媒体、字典、更新包……），写明是什么。
// 三张登记表的条目数钉死在 [_registryCounts]：加一条必须同时改那个数，扩表在 diff
// 里单独一行可见；[_wrappedPrimitives] / [_pending] 只减不增，过期即红。新写一个
// 下载到盘的文件不登记就红——是模型就写 provider，不是模型就登记进第 4 类并写明下的
// 是什么。
//
// 变异实测：把 `manga_panel_model_service.dart` 换回收编前（develop）的版本——那份
// 自己 `client.getUrl` + `.part.openWrite()`、不 `extends ModelAsset`——本守卫红；
// 新建一个用注入的 `http.Client` `.get` 后 `writeAsBytes(r.bodyBytes)`、或 `.send`
// 后 `stream.pipe(openWrite())` 的文件，本守卫红（判据自测里各有一例）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 模型专用下载原语：出现就算模型下载。
final RegExp _modelPrimitive = RegExp(
  r'ModelFileDownloader\(|MangaOcrModelDownloader\(|\.downloadModel\(',
);

/// 能出站：客户端 / 下载器类型（构造或注入都算）、出站调用、响应体 / 响应类型、
/// HTTP 库的 import。
final RegExp _network = RegExp(
  r'\bResumableDownloader\b|\bHttpClient\b|\bcreateAppHttpClient\(|'
  r'\bcreateAppHttpIoClient\(|\bcreateAppDio\(|\bhttp\.Client\b|\bIOClient\b|'
  r'\bDio\b|\.getUrl\(|\.openUrl\(|\bhttp\.get\(|\bHttpClientResponse\b|'
  r'\bStreamedResponse\b|\.bodyBytes\b|'
  "import\\s+['\"]package:(?:http|dio)/",
);

/// 把字节落盘。
final RegExp _writesFile = RegExp(
  r'openWrite\(|writeAsBytes|writeFrom\(|\.download\(|\.pipe\(|'
  r'\bResumableDownloader\(',
);

/// 三张登记表的条目数。往表里加一条必须同时改这里——扩表在 diff 里单独可见，
/// 审查据此核对新条目的说明是否属实（尤其不许把模型下载登记成「非模型」）。
const ({int wrapped, int pending, int nonModel}) _registryCounts = (
  wrapped: 4,
  pending: 9,
  nonModel: 55,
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

/// 下载到盘、但下的不是本机模型的文件 → 下的是什么。
const Map<String, String> _nonModelDownloads = <String, String>{
  '../packages/fushi_engine/lib/utils/misc/resumable_downloader.dart':
      '断点续传原语本身（谁构造它由本守卫逐文件分类）',
  'lib/src/creator/enhancements/local_audio_enhancement.dart': '制卡单词音频',
  'lib/src/media/audiobook/remote/audiobookshelf_stream_service.dart':
      'Audiobookshelf 有声书封面（注入的 http.Client，bodyBytes 落盘）',
  'lib/src/media/manga/mihon/desktop_mihon_runtime.dart': 'Mihon 扩展 / 漫画图片',
  'lib/src/media/manga/online/mokuro_moe_volume_downloader.dart': '在线漫画卷',
  'lib/src/media/music/plugin/music_plugin_download.dart': '音乐插件曲目',
  'lib/src/media/music/server/music_server_downloads.dart': '音乐服务器曲目',
  'lib/src/media/novel/online/lnreader_online_book.dart': '在线轻小说章节 / 整本 EPUB',
  'lib/src/media/novel/web/web_novel_library.dart': '网络小说章节 / 插图',
  'lib/src/media/source_library/source_file_system.dart': '来源库远端媒体文件',
  'lib/src/media/torrent/anime_download_subscription.dart': '番剧订阅种子文件',
  'lib/src/media/torrent/anime_download_subtitle_resolver.dart': '番剧下载配套的字幕文件',
  'lib/src/media/video/bluray_java_runtime.dart': '蓝光 BD-J 的 Java 运行时（播放依赖）',
  'lib/src/media/video/online/anime_episode_downloader.dart': '在线番剧整集',
  'lib/src/media/video/online/anime_source_video_client.dart': '视频源扩展整集',
  'lib/src/media/video/url_stream_video.dart': '串流视频的字幕 / 附件',
  'lib/src/media/video/video_shader_downloader.dart': 'mpv 着色器',
  'lib/src/models/app_model.dart': '媒体 / 种子下载的出站客户端',
  'lib/src/onboarding/recommended_pack.dart': '新手推荐字典包',
  'lib/src/onboarding/recommended_pack_download_controller.dart':
      '新手推荐字典包（下载控制器，Dio）',
  'lib/src/ops/ctl_library_manage_routes.dart': '按 URL 导入媒体',
  'lib/src/ops/ctl_settings_body_fonts.dart': '阅读器正文字体（CLI 路由，经字体下载服务）',
  'lib/src/pages/implementations/subtitle_collection_panel.dart': '在线字幕',
  'lib/src/pages/implementations/subtitle_search_panel.dart': '在线字幕',
  'lib/src/pages/implementations/custom_fonts_page.dart': '自定义字体（经字体下载服务）',
  'lib/src/platform/widget_snapshot_source.dart': '桌面小组件封面',
  'lib/src/reader/font_download_service.dart': '阅读器字体',
  'lib/src/reader/custom_font_library.dart': '自定义字体（经字体下载服务）',
  'lib/src/srs/srs_remote_store_client.dart': 'SRS 远端卡库的卡片媒体文件',
  'lib/src/sync/fushi_remote_lookup_client.dart': '远程查词的发音音频缓存',
  'lib/src/sync/interconnect_job_client.dart': '互联设备上跑完的任务产物文件',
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
  '../packages/fushi_engine/lib/media/video/metadata/video_source_scrape_coordinator.dart':
      '视频刮削的海报 / 剧照等图片',
  '../packages/fushi_engine/lib/leaderboard/leaderboard_client.dart':
      '排行榜（不落盘：上传书架封面时把文件流 `.pipe` 进请求体，判据按写法认到）',
  '../packages/fushi_engine/lib/srs/starter/srs_starter_packs.dart': 'SRS 入门卡包',
  '../packages/fushi_engine/lib/sync/fushi_sync_server/video.part.dart':
      '同步服务端视频中转',
  '../packages/fushi_engine/lib/tts/providers/tts_http.dart': '在线 TTS 合成音频',
  '../packages/fushi_engine/lib/tts/providers/custom_http_tts_provider.dart':
      '自定义 HTTP TTS 合成音频',
  '../packages/fushi_engine/lib/tts/providers/edge_tts_provider.dart':
      'Edge 在线 TTS 合成音频',
  '../packages/fushi_engine/lib/tts/providers/google_cloud_tts_provider.dart':
      'Google Cloud TTS 合成音频',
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

/// Dart 源码的极简词法扫描：注释（行注释、可嵌套的块注释）抹成空格；
/// [blankStrings] 时字符串字面量的内容也抹成空格（引号与插值 `${…}` 里的代码保留）。
/// 换行原样保留，输出与输入等长——两种抹法的结果按下标一一对应。
class _DartScrubber {
  _DartScrubber(this._src, {required bool blankStrings})
    : _blankStrings = blankStrings;

  final String _src;
  final bool _blankStrings;
  final StringBuffer _out = StringBuffer();
  int _i = 0;

  String run() {
    _code(untilBrace: false);
    return _out.toString();
  }

  bool _at(String s) => _src.startsWith(s, _i);

  void _blank(String c) => _out.write(c == '\n' ? '\n' : ' ');

  static bool _isIdent(String c) => RegExp(r'[A-Za-z0-9_$]').hasMatch(c);

  /// 代码，直到文件尾；[untilBrace] 时直到收住字符串插值的那个 `}`（不吃掉它）。
  void _code({required bool untilBrace}) {
    int depth = 0;
    while (_i < _src.length) {
      final String c = _src[_i];
      if (_at('//')) {
        while (_i < _src.length && _src[_i] != '\n') {
          _blank(_src[_i++]);
        }
        continue;
      }
      if (_at('/*')) {
        _blockComment();
        continue;
      }
      if (c == "'" || c == '"') {
        _string(raw: false);
        continue;
      }
      if (c == 'r' &&
          _i + 1 < _src.length &&
          (_src[_i + 1] == "'" || _src[_i + 1] == '"') &&
          (_i == 0 || !_isIdent(_src[_i - 1]))) {
        _out.write(c);
        _i++;
        _string(raw: true);
        continue;
      }
      if (untilBrace) {
        if (c == '{') {
          depth++;
        } else if (c == '}') {
          if (depth == 0) return;
          depth--;
        }
      }
      _out.write(c);
      _i++;
    }
  }

  void _blockComment() {
    int depth = 0;
    while (_i < _src.length) {
      if (_at('/*')) {
        depth++;
        _blank(_src[_i++]);
        _blank(_src[_i++]);
      } else if (_at('*/')) {
        depth--;
        _blank(_src[_i++]);
        _blank(_src[_i++]);
        if (depth == 0) return;
      } else {
        _blank(_src[_i++]);
      }
    }
  }

  void _string({required bool raw}) {
    final String quote = _src[_i];
    final String close = _at(quote * 3) ? quote * 3 : quote;
    _out.write(close);
    _i += close.length;
    while (_i < _src.length) {
      if (_at(close)) {
        _out.write(close);
        _i += close.length;
        return;
      }
      final String c = _src[_i];
      if (close.length == 1 && c == '\n') return;
      if (!raw && c == r'\' && _i + 1 < _src.length) {
        _keepOrBlank(_src[_i++]);
        _keepOrBlank(_src[_i++]);
        continue;
      }
      if (!raw && _at(r'${')) {
        _out.write(r'${');
        _i += 2;
        _code(untilBrace: true);
        if (_i < _src.length) {
          _out.write('}');
          _i++;
        }
        continue;
      }
      _keepOrBlank(_src[_i++]);
    }
  }

  void _keepOrBlank(String c) => _blankStrings ? _blank(c) : _out.write(c);
}

/// 去掉注释（行 / 块，含 `///`），免得注释里提到的写法被当成代码；字符串原样保留。
String _code(String source) => _DartScrubber(source, blankStrings: false).run();

/// 这份代码把网络上的东西下载到盘（见文件头的判据）。
bool _downloadsToDisk(String code) =>
    _modelPrimitive.hasMatch(code) ||
    (_network.hasMatch(code) && _writesFile.hasMatch(code));

final RegExp _providerClass = RegExp(
  r'^(?:abstract\s+|base\s+|final\s+|sealed\s+|interface\s+)*class\s+\w+'
  r'[^{]*\bextends\s+ModelAsset\b',
);

bool _isProvider(String code) =>
    RegExp(r'\bextends\s+ModelAsset\b').hasMatch(code);

/// 一个顶层声明：[name] 为 null 表示指令（import 等）或认不出名字的声明。
typedef _TopLevel = ({String? name, String code, String header});

/// 把（已抹掉注释的）源码切成顶层声明：在括号深度 0 处的 `;` 或收回深度 0 的 `}`
/// 处断开。切分看抹掉字符串内容的骨架，免得字符串里的括号干扰。
List<_TopLevel> _topLevelDeclarations(String source) {
  final String code = _code(source);
  final String skeleton = _DartScrubber(source, blankStrings: true).run();
  final List<_TopLevel> out = <_TopLevel>[];
  int depth = 0;
  int start = 0;
  void cut(int end) {
    final String header = skeleton
        .substring(start, end)
        .trim()
        .replaceFirst(RegExp(r'^(?:@[\w.]+(?:\([^)]*\))?\s*)+'), '');
    if (header.isNotEmpty) {
      out.add((
        name: _declarationName(header),
        code: code.substring(start, end),
        header: header,
      ));
    }
    start = end;
  }

  for (int i = 0; i < skeleton.length; i++) {
    final String c = skeleton[i];
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
      if (depth == 0 && c == '}') {
        // `}` 后紧跟 `;`（集合字面量收尾）的留给那个 `;` 一起断。
        final int next = skeleton.indexOf(RegExp(r'\S'), i + 1);
        if (next < 0 || skeleton[next] != ';') cut(i + 1);
      }
    } else if (c == ';' && depth == 0) {
      cut(i + 1);
    }
  }
  cut(skeleton.length);
  return out;
}

String? _declarationName(String header) {
  if (RegExp(r'^(?:import|export|part|library)\b').hasMatch(header)) {
    return null;
  }
  final RegExpMatch? type = RegExp(
    r'^(?:abstract\s+|base\s+|final\s+|sealed\s+|interface\s+)*'
    r'(?:class|mixin|enum|typedef|extension(?:\s+type)?)\s+(\w+)',
  ).firstMatch(header);
  if (type != null) return type.group(1);
  final int stop = header.indexOf(RegExp(r'[(={;]'));
  final String prefix = stop < 0 ? header : header.substring(0, stop);
  return RegExp(r'(\w+)\s*(?:<[^<>]*>)?\s*$').firstMatch(prefix)?.group(1);
}

/// provider 文件里不归 provider 管的代码：除 `extends ModelAsset` 的类体、以及从它们
/// 经私有声明可达的私有声明以外的全部顶层声明（指令除外）。这里要是还下载到盘，
/// 就有一条下载流绕过了 `install`。
String _codeOutsideProviders(String source) {
  final List<_TopLevel> decls = _topLevelDeclarations(source);
  final Map<String, _TopLevel> privates = <String, _TopLevel>{
    for (final _TopLevel d in decls)
      if (d.name != null && d.name!.startsWith('_')) d.name!: d,
  };
  final Set<_TopLevel> owned = <_TopLevel>{
    for (final _TopLevel d in decls)
      if (_providerClass.hasMatch(d.header)) d,
  };
  final List<_TopLevel> frontier = owned.toList();
  while (frontier.isNotEmpty) {
    final _TopLevel d = frontier.removeLast();
    for (final RegExpMatch m in RegExp(r'\b_\w+').allMatches(d.code)) {
      final _TopLevel? target = privates[m.group(0)];
      if (target != null && owned.add(target)) frontier.add(target);
    }
  }
  return <String>[
    for (final _TopLevel d in decls)
      if (d.name != null && !owned.contains(d)) d.code,
  ].join('\n');
}

void main() {
  test('下载到盘的文件都分了类：provider / 包着的原语 / 待收编 / 非模型', () {
    expect(Directory('lib/src/model_assets').existsSync(), isTrue);
    final List<String> offenders = <String>[];
    final List<String> providerLeaks = <String>[];
    final List<String> providersStillRegistered = <String>[];
    final Set<String> seen = <String>{};
    for (final String root in _libRoots()) {
      for (final String path in _dartFiles(root)) {
        final String source = File(path).readAsStringSync();
        final String code = _code(source);
        if (!_downloadsToDisk(code)) continue;
        seen.add(path);
        final bool registered =
            _wrappedPrimitives.containsKey(path) ||
            _pending.containsKey(path) ||
            _nonModelDownloads.containsKey(path);
        if (_isProvider(code)) {
          if (registered) providersStillRegistered.add(path);
          if (_downloadsToDisk(_codeOutsideProviders(source))) {
            providerLeaks.add(path);
          }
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
      providerLeaks,
      isEmpty,
      reason:
          'provider 文件里有不经 install 的下载：下载只能写在 `extends ModelAsset` '
          '的类体、或从它可达的私有声明里，公开函数 / 别的类另起的下载流绕过了管理器',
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

  test('三张登记表互不重叠，条目数与 _registryCounts 一致', () {
    final List<String> all = <String>[
      ..._wrappedPrimitives.keys,
      ..._pending.keys,
      ..._nonModelDownloads.keys,
    ];
    expect(all.toSet().length, all.length);
    expect(
      (
        wrapped: _wrappedPrimitives.length,
        pending: _pending.length,
        nonModel: _nonModelDownloads.length,
      ),
      _registryCounts,
      reason: '改了登记表就同步改 _registryCounts（扩表要在 diff 里可见）',
    );
  });

  group('判据自测', () {
    test('收编前那种自己 getUrl + 写 .part 的模型下载', () {
      const String handRolled = '''
Future<void> _downloadOnce(File part) async {
  final HttpClient client = createAppHttpClient();
  final HttpClientRequest request = await client.getUrl(uri);
  final IOSink sink = part.openWrite();
}
''';
      expect(_downloadsToDisk(handRolled), isTrue);
      expect(
        _downloadsToDisk('final d = ResumableDownloader(url: u);'),
        isTrue,
      );
    });

    test('注入的 http.Client：.get + writeAsBytes(bodyBytes)', () {
      const String injectedGet = '''
Future<void> fetchModel(Client client, File dest) async {
  final Response r = await client.get(Uri.parse('https://huggingface.co/m.onnx'));
  await dest.writeAsBytes(r.bodyBytes);
}
''';
      expect(_downloadsToDisk(_code(injectedGet)), isTrue);
    });

    test('注入的 http.Client：.send + stream.pipe(openWrite())', () {
      const String injectedSend = '''
Future<void> fetchModel(http.Client client, File dest) async {
  final StreamedResponse r = await client.send(Request('GET', uri));
  await r.stream.pipe(dest.openWrite());
}
''';
      expect(_downloadsToDisk(_code(injectedSend)), isTrue);
    });

    test('注释不参与判断，字符串里的 // 不当注释', () {
      expect(
        _downloadsToDisk(_code('// client.getUrl(uri); f.openWrite();')),
        isFalse,
      );
      expect(
        _downloadsToDisk(_code('/* client.getUrl(uri);\n f.openWrite(); */')),
        isFalse,
      );
      expect(
        _downloadsToDisk(
          _code('/* a /* nested */ client.getUrl(u); */ f.openWrite();'),
        ),
        isFalse,
      );
      expect(
        _downloadsToDisk(
          _code("final u = 'https://x/y'; client.getUrl(u); f.openWrite();"),
        ),
        isTrue,
      );
    });

    test('provider 文件：下载写在类体 / 可达私有函数里算归 provider；另起的公开下载流不算', () {
      const String owned = '''
import 'dart:io';
class PanelAsset extends ModelAsset {
  Stream<int> install() => _downloadOnce(HttpClient());
}
Stream<int> _downloadOnce(HttpClient c) async* {
  final r = await (await c.getUrl(u)).close();
  await r.pipe(File('\${dir}/m.part').openWrite());
}
Stream<int> startPanelDownload() => modelAssets.ensure(PanelAsset());
''';
      expect(_downloadsToDisk(_codeOutsideProviders(owned)), isFalse);
      const String bypass =
          '''
$owned
Future<void> quickDownload(HttpClient c) async {
  final r = await (await c.getUrl(u)).close();
  await r.pipe(File('m.onnx').openWrite());
}
''';
      expect(_downloadsToDisk(_codeOutsideProviders(bypass)), isTrue);
    });
  });

  test('登记的下载原语确实由 provider 包着', () {
    _wrappedPrimitives.forEach((String primitive, (String, String) entry) {
      final (String provider, String via) = entry;
      final String source = File(provider).readAsStringSync();
      expect(_isProvider(_code(source)), isTrue, reason: provider);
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
