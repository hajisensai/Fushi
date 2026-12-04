// tests-for-changes: docs/bugs/**
// tests-for-changes: fushi/lib/**
// tests-for-changes: packages/*/lib/**
// tests-for-changes: packages/*/*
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
//    下载只能从 provider 的 `install` 走到：其余每个能从外面调的入口（公开顶层声明、
//    别的类、provider 里 `install` 以外的公开成员含 static）连同它经私有名可达的
//    全部声明一起判，下载到盘就红——公开包装转调私有下载流、provider 里另开公开
//    static 下载、别的公开成员调构造接线进私有字段的下载流、同文件里直接调
//    `.install`，都算绕过 `install`。provider 的构造照入口判：参数表、构造体、
//    factory，以及初始化列表里构造时立即求值的部分（调用）；初始化列表里只免检
//    构造时不执行的东西——函数字面量与撕下的私有名（那是给私有字段接线，字段被别的
//    成员调到时连同接进来的下载流一并判）。跨库直调 `install` 由语言层拦：
//    `ModelAsset.install` 与每个覆写都标 `@visibleForOverriding`，库外一调用就是
//    analyzer warning。本守卫核对 lib 里**每个** `ModelAsset` 子类（含经中间类
//    间接继承、implements / with）的 install 覆写都带着它——不论该文件自己下不下载：
//    把下载委托给别处的 provider 一样能被库外按具体类型直调；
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
  'lib/src/ops/settings_flow_ops_font_catalog.dart': '阅读器正文字体（CLI 路由，经字体下载服务）',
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
  // 返回 / 参数类型里的函数类型 `T Function(...)` 先抹成一个类型名，免得把它的
  // 参数表当成声明名后面那个 `(`（`Stream<X> Function() tearOff() => ...`）。
  final String flat = header.replaceAll(
    RegExp(r'\bFunction\s*(?:<[^<>]*>)?\s*\((?:[^()]|\([^()]*\))*\)\??'),
    'Fn',
  );
  final int stop = flat.indexOf(RegExp(r'[(={;]'));
  final String prefix = stop < 0 ? flat : flat.substring(0, stop);
  return RegExp(r'(\w+)\s*(?:<[^<>]*>)?\s*$').firstMatch(prefix)?.group(1);
}

/// provider 类体拆成成员（构造 / 字段 / 方法 / getter，各算一个声明）。
List<_TopLevel> _classMembers(_TopLevel cls) {
  final String skeleton = _DartScrubber(cls.code, blankStrings: true).run();
  final int open = skeleton.indexOf('{');
  final int close = skeleton.lastIndexOf('}');
  if (open < 0 || close <= open) return const <_TopLevel>[];
  return <_TopLevel>[
    for (final _TopLevel m in _topLevelDeclarations(
      cls.code.substring(open + 1, close),
    ))
      if (m.name != null) m,
  ];
}

/// [member] 是不是类 [className] 的构造函数（含命名构造 / factory / const）。
bool _isConstructor(String className, _TopLevel member) => RegExp(
  '^(?:const\\s+|factory\\s+|external\\s+)*$className(?:\\.\\w+)?\\s*\\(',
).hasMatch(member.header);

/// 把构造函数拆成两半：
/// - `fields`：初始化列表里给私有字段赋的值，各算一个以字段名命名的声明——私有字段
///   的「定义」就是这些赋值：别的成员调 `_download(...)` 时，可达闭包里要带上构造里
///   塞给它的下载流；
/// - `entry`：构造时就执行的部分——参数表 + 初始化列表里立即求值的部分（见
///   [_eagerInitializer]）+ 构造体；factory / 无初始化列表的构造就是整段。按入口判。
({List<_TopLevel> fields, String entry}) _splitConstructor(_TopLevel ctor) {
  final String code = ctor.code;
  final String skel = _DartScrubber(code, blankStrings: true).run();
  final int open = skel.indexOf('(');
  if (open < 0) return (fields: const <_TopLevel>[], entry: code);
  int depth = 0;
  int i = open;
  for (; i < skel.length; i++) {
    final String c = skel[i];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') {
      depth--;
      if (depth == 0) break;
    }
  }
  final int colon = skel.indexOf(RegExp(r'\S'), i + 1);
  if (colon < 0 || skel[colon] != ':') {
    return (fields: const <_TopLevel>[], entry: code);
  }
  // 初始化列表到构造体 `{` / 结尾 `;` 为止，按深度 0 的逗号切段。深度 0 的 `{` 前
  // 若是闭包参数表 `(...)`（左括号前不是标识符）或 `async` / `sync*`，算闭包体。
  bool closureBody(int brace) {
    final String before = skel.substring(0, brace).trimRight();
    if (RegExp(r'(?:\basync\*?|\bsync\*)$').hasMatch(before)) return true;
    if (!before.endsWith(')')) return false;
    int d = 0;
    for (int k = before.length - 1; k >= 0; k--) {
      if (before[k] == ')') d++;
      if (before[k] == '(') {
        d--;
        if (d == 0) {
          final String lead = before.substring(0, k).trimRight();
          return lead.isEmpty || !RegExp(r'[\w$>]$').hasMatch(lead);
        }
      }
    }
    return false;
  }

  final List<_TopLevel> out = <_TopLevel>[];
  final List<String> eager = <String>[];
  int start = colon + 1;
  void cut(int end) {
    final String segment = code.substring(start, end);
    final RegExpMatch? m = RegExp(
      r'^\s*(?:this\.)?(_\w+)\s*=(?!=)',
    ).firstMatch(skel.substring(start, end));
    if (m != null) {
      out.add((name: m.group(1), code: segment, header: m.group(0)!.trim()));
    }
    eager.add(_eagerInitializer(segment));
    start = end + 1;
  }

  ({List<_TopLevel> fields, String entry}) done(int bodyStart) => (
    fields: out,
    entry:
        '${code.substring(0, colon)}\n${eager.join(',\n')}\n'
        '${code.substring(bodyStart)}',
  );

  depth = 0;
  for (int k = colon + 1; k < skel.length; k++) {
    final String c = skel[k];
    if (c == '{' && depth == 0 && !closureBody(k)) {
      cut(k);
      return done(k);
    }
    if (c == '(' || c == '[' || c == '{') {
      depth++;
    } else if (c == ')' || c == ']' || c == '}') {
      depth--;
    } else if (depth == 0 && (c == ',' || c == ';')) {
      cut(k);
      if (c == ';') return done(k);
    }
  }
  cut(skel.length);
  return done(skel.length);
}

/// [skel] 里 [open] 处括号的配对下标；配不上返回 -1。
int _matchingBracket(String skel, int open) {
  int depth = 0;
  for (int i = open; i < skel.length; i++) {
    final String c = skel[i];
    if (c == '(' || c == '[' || c == '{') depth++;
    if (c == ')' || c == ']' || c == '}') {
      depth--;
      if (depth == 0) return i;
    }
  }
  return -1;
}

/// 初始化列表的一段（`_x = expr` / `super(...)` / `assert(...)`）里构造时立即求值的
/// 部分：抹掉函数字面量（`(..) => ..` / `(..) {..}`，构造时只造出闭包、不执行）和
/// 不被调用的私有名（赋值左侧、撕下的引用 `_x = _downloadOnce`），剩下的调用
/// （`_x = _grab()`、`super(_grab())`）照入口判。
String _eagerInitializer(String segment) {
  final String skel = _DartScrubber(segment, blankStrings: true).run();
  final List<String> out = segment.split('');
  void blank(int from, int to) {
    for (int k = from; k < to && k < out.length; k++) {
      if (out[k] != '\n') out[k] = ' ';
    }
  }

  for (int i = 0; i < skel.length; i++) {
    if (skel[i] != '(') continue;
    final String lead = skel.substring(0, i).trimRight();
    // `f(` / `f<T>(` 是调用，不是参数表。
    if (RegExp(r'[\w$]$').hasMatch(lead) ||
        (lead.endsWith('>') && !lead.endsWith('=>'))) {
      continue;
    }
    final int close = _matchingBracket(skel, i);
    if (close < 0) break;
    final RegExpMatch? after = RegExp(
      r'^\s*(?:async\*?|sync\*)?\s*(=>|\{)',
    ).firstMatch(skel.substring(close + 1));
    if (after == null) continue;
    int end;
    if (after.group(1) == '{') {
      end = _matchingBracket(skel, close + 1 + after.end - 1) + 1;
      if (end <= 0) end = skel.length;
    } else {
      // 箭头体到同层的 `,` / `;` 或收回外层的右括号为止。
      int depth = 0;
      end = skel.length;
      for (int k = close + 1 + after.end; k < skel.length; k++) {
        final String c = skel[k];
        if (c == '(' || c == '[' || c == '{') depth++;
        if (c == ')' || c == ']' || c == '}') {
          if (depth == 0) {
            end = k;
            break;
          }
          depth--;
        }
        if (depth == 0 && (c == ',' || c == ';')) {
          end = k;
          break;
        }
      }
    }
    blank(i, end);
    i = end - 1;
  }
  return out.join().replaceAllMapped(
    RegExp(r'\b_\w+\b(?!\s*(?:\(|<[^<>;]*>\s*\(|\.|\?\.|!|\[))'),
    (Match m) => ' ' * m.group(0)!.length,
  );
}

/// 构造的显示名：`Class` / `Class.named`。
String _constructorName(String className, _TopLevel ctor) =>
    RegExp(
      '^(?:const\\s+|factory\\s+|external\\s+)*($className(?:\\.\\w+)?)',
    ).firstMatch(ctor.header)?.group(1) ??
    className;

/// provider 的 `install` 覆写带不带 `@visibleForOverriding`（库外直调靠它报警）。
bool _installMarkedVisibleForOverriding(_TopLevel member) => RegExp(
  r'@visibleForOverriding\b[^;{]*?\binstall\s*\(',
).hasMatch(member.code);

/// provider 文件里绕过 `install` 的下载入口：返回下载到盘的入口名。
///
/// 一个 provider 文件里，下载唯一的合法入口是 `extends ModelAsset` 类的 `install`
/// 成员（管理器经 `ensure` 调它，单飞 / 进度 / 取消都在那一层）。provider 的构造
/// 在构造时就执行，按入口判；只有初始化列表里给私有字段接线的部分（函数字面量、
/// 撕下的引用）免检——字段的初始化单独成一个声明，别的成员调那个字段时一并判
/// （见 [_splitConstructor]）。其余能从外面调到的声明都是入口：公开的顶层声明、
/// 别的类整体、provider 类里除 `install` / 构造以外的公开成员（含 static）。
/// 每个入口连同它经私有名（顶层私有声明、provider 类的私有成员）
/// 能走到的全部声明一起判——公开函数转调 `install` 也在用的私有下载流、provider
/// 类里另开一个公开 static 自己下载，都算绕过。
List<String> _bypassDownloads(String source) {
  final List<_TopLevel> units = <_TopLevel>[];
  final Set<_TopLevel> roots = <_TopLevel>{};
  final List<_TopLevel> installs = <_TopLevel>[];
  // 构造体 / factory：构造时就执行，不论公开私有都按入口判（私有构造由同文件的
  // 公开入口调到，而 `Class._(` 不是 `_name` 形式，闭包走不到它）。
  final List<_TopLevel> constructorEntries = <_TopLevel>[];
  for (final _TopLevel d in _topLevelDeclarations(source)) {
    if (d.name == null) continue;
    if (!_providerClass.hasMatch(d.header)) {
      units.add(d);
      continue;
    }
    for (final _TopLevel m in _classMembers(d)) {
      if (_isConstructor(d.name!, m)) {
        final ({List<_TopLevel> fields, String entry}) parts =
            _splitConstructor(m);
        units.addAll(parts.fields);
        constructorEntries.add((
          name: _constructorName(d.name!, m),
          code: parts.entry,
          header: m.header,
        ));
        continue;
      }
      units.add(m);
      if (m.name == 'install' && !m.header.startsWith('static')) {
        roots.add(m);
        installs.add(m);
      }
    }
  }
  final Map<String, List<_TopLevel>> privates = <String, List<_TopLevel>>{};
  for (final _TopLevel u in units) {
    if (u.name!.startsWith('_')) {
      (privates[u.name!] ??= <_TopLevel>[]).add(u);
    }
  }
  // 同文件里直接调（或撕下）`.install`：install 是公开名，按私有名展开走不到它，
  // 这里显式接上 provider 的 install。
  final RegExp installCall = RegExp(r'\.install\b');
  String closure(_TopLevel entry) {
    final Set<_TopLevel> reached = <_TopLevel>{entry};
    final List<_TopLevel> frontier = <_TopLevel>[entry];
    while (frontier.isNotEmpty) {
      final _TopLevel d = frontier.removeLast();
      for (final RegExpMatch m in RegExp(r'\b_\w+').allMatches(d.code)) {
        for (final _TopLevel target
            in privates[m.group(0)] ?? const <_TopLevel>[]) {
          if (reached.add(target)) frontier.add(target);
        }
      }
      if (installCall.hasMatch(d.code)) {
        for (final _TopLevel target in installs) {
          if (reached.add(target)) frontier.add(target);
        }
      }
    }
    return reached.map((_TopLevel d) => d.code).join('\n');
  }

  return <String>[
    for (final _TopLevel c in constructorEntries)
      if (_downloadsToDisk(closure(c))) c.name!,
    for (final _TopLevel u in units)
      if (!u.name!.startsWith('_') &&
          !roots.contains(u) &&
          _downloadsToDisk(closure(u)))
        u.name!,
  ];
}

/// 类声明头里的超类型名（`extends` / `with` / `implements` / `on` 之后，去掉泛型实参）。
Set<String> _superTypes(String header) {
  String head = header;
  final int brace = head.indexOf('{');
  if (brace >= 0) head = head.substring(0, brace);
  for (String prev = ''; prev != head;) {
    prev = head;
    head = head.replaceAll(RegExp(r'<[^<>]*>'), '');
  }
  final RegExpMatch? clause = RegExp(
    r'\b(?:extends|with|implements|on)\b',
  ).firstMatch(head);
  if (clause == null) return const <String>{};
  return <String>{
    for (final RegExpMatch m in RegExp(
      r'\b\w+\b',
    ).allMatches(head.substring(clause.start)))
      if (!const <String>{
        'extends',
        'with',
        'implements',
        'on',
      }.contains(m.group(0)))
        m.group(0)!,
  };
}

/// 没标 `@visibleForOverriding` 的 `install` 覆写：返回 `路径 类名`。
///
/// 范围是 [sources] 里**全部** `ModelAsset` 子类型——直接或经中间类间接
/// `extends` / `with` / `implements`（跨文件按类名求闭包）——不只本文件自己下载到盘
/// 的 provider：把下载委托出去的 provider 一样能被库外拿具体类型直调 install，而
/// analyzer 只看被调元素自己的注解。
List<String> _openInstalls(Map<String, String> sources) {
  final List<({String path, _TopLevel cls, Set<String> supers})>
  types = <({String path, _TopLevel cls, Set<String> supers})>[
    for (final MapEntry<String, String> file in sources.entries)
      for (final _TopLevel d in _topLevelDeclarations(file.value))
        if (d.name != null &&
            RegExp(
              r'^(?:abstract\s+|base\s+|final\s+|sealed\s+|interface\s+|mixin\s+)*'
              r'(?:class|mixin)\s',
            ).hasMatch(d.header))
          (path: file.key, cls: d, supers: _superTypes(d.header)),
  ];
  final Set<String> assets = <String>{'ModelAsset'};
  for (bool grew = true; grew;) {
    grew = false;
    for (final ({String path, _TopLevel cls, Set<String> supers}) t in types) {
      if (t.supers.any(assets.contains) && assets.add(t.cls.name!)) {
        grew = true;
      }
    }
  }
  return <String>[
    for (final ({String path, _TopLevel cls, Set<String> supers}) t in types)
      if (t.supers.any(assets.contains))
        for (final _TopLevel m in _classMembers(t.cls))
          if (m.name == 'install' &&
              !m.header.startsWith('static') &&
              !_installMarkedVisibleForOverriding(m))
            '${t.path} ${t.cls.name}',
  ];
}

void main() {
  test('下载到盘的文件都分了类：provider / 包着的原语 / 待收编 / 非模型', () {
    expect(Directory('lib/src/model_assets').existsSync(), isTrue);
    final List<String> offenders = <String>[];
    final List<String> providerLeaks = <String>[];
    final List<String> providersStillRegistered = <String>[];
    final Set<String> seen = <String>{};
    final Map<String, String> sources = <String, String>{
      for (final String root in _libRoots())
        for (final String path in _dartFiles(root))
          path: File(path).readAsStringSync(),
    };
    // 注解核对不依附「本文件下载到盘」：委托出去下载的 provider 也要核。
    final List<String> installsCallable = _openInstalls(sources);
    for (final MapEntry<String, String> file in sources.entries) {
      final String path = file.key;
      final String source = file.value;
      final String code = _code(source);
      if (!_downloadsToDisk(code)) continue;
      seen.add(path);
      final bool registered =
          _wrappedPrimitives.containsKey(path) ||
          _pending.containsKey(path) ||
          _nonModelDownloads.containsKey(path);
      if (_isProvider(code)) {
        if (registered) providersStillRegistered.add(path);
        final List<String> bypass = _bypassDownloads(source);
        if (bypass.isNotEmpty) {
          providerLeaks.add('$path ${bypass.join(', ')}');
        }
        continue;
      }
      if (!registered) offenders.add(path);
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
          'provider 文件里有不经 install 的下载入口：下载只能从 `extends ModelAsset` '
          '类的 install 走到；公开函数 / 别的类 / provider 里别的公开成员（含 static）/'
          '构造体 / factory 自己下载、转调 install 用的私有下载流或直接调 .install，'
          '都绕过了管理器',
    );
    expect(
      installsCallable,
      isEmpty,
      reason:
          '`ModelAsset` 子类（含间接继承、委托出去下载的）的 install 覆写要标 '
          '`@visibleForOverriding`：analyzer 只看被调用的那个元素自己的注解，覆写不标'
          '的话库外拿具体类型直调 install 不报警',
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

    test('provider 文件：只有 install 走得到的下载算归 provider，其余入口下载即绕过', () {
      const String owned = '''
import 'dart:io';
class PanelAsset extends ModelAsset {
  PanelAsset(this._dir);
  final String _dir;
  @override
  String get id => 'panel';
  @override
  Stream<ModelAssetItemProgress> install() => _downloadOnce(HttpClient(), _dir);
}
Stream<int> _downloadOnce(HttpClient c, String dir) async* {
  final r = await (await c.getUrl(u)).close();
  await r.pipe(File('\${dir}/m.part').openWrite());
}
Stream<int> startPanelDownload() => modelAssets.ensure(PanelAsset('d'));
''';
      expect(_bypassDownloads(owned), isEmpty);
      // 另起一条公开下载流。
      expect(
        _bypassDownloads('''
$owned
Future<void> quickDownload(HttpClient c) async {
  final r = await (await c.getUrl(u)).close();
  await r.pipe(File('m.onnx').openWrite());
}
'''),
        <String>['quickDownload'],
      );
      // 公开包装转调 install 也在用的私有下载流（自身代码里没有下载特征）。
      expect(
        _bypassDownloads('''
$owned
Stream<int> downloadPanelMut(HttpClient c, String d) => _downloadOnce(c, d);
'''),
        <String>['downloadPanelMut'],
      );
      // provider 类体里另开公开 static 自己下载。
      expect(
        _bypassDownloads(
          owned.replaceFirst('  @override\n  String get id', '''
  static Future<void> grabMut(File dest) async {
    final r = await (await HttpClient().getUrl(u)).close();
    await r.pipe(dest.openWrite());
  }
  @override
  String get id'''),
        ),
        <String>['grabMut'],
      );
      // provider 类里别的公开成员转调私有下载流。
      expect(
        _bypassDownloads(
          owned.replaceFirst(
            '  @override\n  String get id',
            '  Stream<int> warm() => _downloadOnce(HttpClient(), _dir);\n'
                '  @override\n  String get id',
          ),
        ),
        <String>['warm'],
      );
    });

    test('provider 构造把下载流接进私有字段不算入口；别的公开成员调那个字段算绕过', () {
      const String wired = '''
class UpscaleAsset extends ModelAsset {
  UpscaleAsset({required this.dir, Fetch? fetch})
    : _fetch = fetch ?? ((String d) => _downloadOnce(HttpClient(), d)),
      _label = 'x';
  UpscaleAsset.named(String d) : this(dir: d);
  final String dir;
  final Fetch _fetch;
  final String _label;
  @override
  String get id => _label;
  @override
  Stream<ModelAssetItemProgress> install() => _fetch(dir);
}
Stream<int> _downloadOnce(HttpClient c, String dir) async* {
  final r = await (await c.getUrl(u)).close();
  await r.pipe(File('m.part').openWrite());
}
''';
      expect(_bypassDownloads(wired), isEmpty);
      expect(
        _bypassDownloads(
          wired.replaceFirst(
            '  @override\n  String get id',
            '  Stream<int> warm() => _fetch(dir);\n  @override\n  String get id',
          ),
        ),
        <String>['warm'],
      );
      // 初始化列表里立即求值的调用在构造时就跑：私有字段赋值右侧、super 实参里
      // 调到下载都算绕过；撕下引用（接线）照旧免检。
      expect(
        _bypassDownloads(
          wired.replaceFirst(
            "      _label = 'x';",
            "      _label = 'x',\n      _eager = _downloadOnce(HttpClient(), dir);",
          ),
        ),
        <String>['UpscaleAsset'],
      );
      expect(
        _bypassDownloads(
          wired.replaceFirst(
            "      _label = 'x';",
            "      _label = 'x',\n      super(_downloadOnce(HttpClient(), dir));",
          ),
        ),
        <String>['UpscaleAsset'],
      );
      expect(
        _bypassDownloads(
          wired.replaceFirst(
            "      _label = 'x';",
            "      _label = 'x',\n      _wired = _downloadOnce,\n"
                "      _lazy = (() async* { yield* _downloadOnce(HttpClient(), ''); });",
          ),
        ),
        isEmpty,
      );
      // 构造体在构造时就跑：体里自己起下载即绕过。
      expect(
        _bypassDownloads(
          wired.replaceFirst(
            "      _label = 'x';",
            "      _label = 'x' {\n"
                '    unawaited(_downloadOnce(HttpClient(), dir).drain());\n'
                '  }',
          ),
        ),
        <String>['UpscaleAsset'],
      );
      // 构造体经私有字段调到初始化列表接进来的下载流，同样算。
      expect(
        _bypassDownloads(
          wired.replaceFirst(
            "      _label = 'x';",
            "      _label = 'x' {\n    _fetch(dir).drain();\n  }",
          ),
        ),
        <String>['UpscaleAsset'],
      );
      // factory 自己下载。
      expect(
        _bypassDownloads(
          wired.replaceFirst('  final String dir;', '''
  factory UpscaleAsset.eager(String d) {
    unawaited(_downloadOnce(HttpClient(), d).drain());
    return UpscaleAsset(dir: d);
  }
  final String dir;'''),
        ),
        <String>['UpscaleAsset.eager'],
      );
      // 私有构造体下载也算（`Class._(` 不是 `_name`，闭包走不到它，构造一律按入口）。
      expect(
        _bypassDownloads(
          wired.replaceFirst('  final String dir;', '''
  UpscaleAsset._eager(this.dir) : _fetch = _noop, _label = '' {
    _downloadOnce(HttpClient(), dir).drain();
  }
  final String dir;'''),
        ),
        <String>['UpscaleAsset._eager'],
      );
    });

    test('同文件里直接调 install 绕过管理器', () {
      const String owned = '''
class PanelAsset extends ModelAsset {
  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() => _downloadOnce(HttpClient());
}
Stream<int> _downloadOnce(HttpClient c) async* {
  final r = await (await c.getUrl(u)).close();
  await r.pipe(File('m.part').openWrite());
}
''';
      expect(_bypassDownloads(owned), isEmpty);
      expect(
        _bypassDownloads('''
$owned
Future<void> quick() => PanelAsset().install().drain<void>();
'''),
        <String>['quick'],
      );
      expect(
        _bypassDownloads('''
$owned
Stream<ModelAssetItemProgress> Function() tearOff() => PanelAsset().install;
'''),
        <String>['tearOff'],
      );
      expect(_openInstalls(<String, String>{'a.dart': owned}), isEmpty);
      expect(
        _openInstalls(<String, String>{
          'a.dart': owned.replaceFirst('  @visibleForOverriding\n', ''),
        }),
        <String>['a.dart PanelAsset'],
      );
    });

    test('install 注解核对不依附下载特征：委托式 provider、间接子类都核', () {
      // install 委托给别处下载，本文件没有任何下载特征。
      const String delegating = '''
class MossAsset extends ModelAsset {
  @override
  @visibleForOverriding
  Stream<ModelAssetItemProgress> install() => ensureMoss(backend);
}
''';
      expect(_downloadsToDisk(_code(delegating)), isFalse);
      expect(_openInstalls(<String, String>{'a.dart': delegating}), isEmpty);
      final String bare = delegating.replaceFirst(
        '  @visibleForOverriding\n',
        '',
      );
      expect(_openInstalls(<String, String>{'a.dart': bare}), <String>[
        'a.dart MossAsset',
      ]);
      // 另一个文件经中间类（带泛型、implements）间接继承，覆写不标同样红。
      const String sub = '''
abstract class BaseAsset<T> extends ModelAsset {}
final class LiteMoss extends BaseAsset<int> implements Comparable<int> {
  @override
  Stream<ModelAssetItemProgress> install() => const Stream.empty();
}
class FakeAsset implements MossAsset {
  @override
  Stream<ModelAssetItemProgress> install() => const Stream.empty();
}
class Unrelated {
  Stream<int> install() => const Stream.empty();
}
''';
      expect(
        _openInstalls(<String, String>{'a.dart': delegating, 'b.dart': sub}),
        <String>['b.dart LiteMoss', 'b.dart FakeAsset'],
      );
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
