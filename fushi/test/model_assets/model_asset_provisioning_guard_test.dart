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

import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/ast_receiver.dart';
import '../helpers/dart_decl_ast.dart';
import '../helpers/product_source_roots.dart';
import '../helpers/source_corpus.dart';

/// 模型专用下载原语：出现就算模型下载。
final RegExp _modelPrimitive = RegExp(
  r'ModelFileDownloader\(|MangaOcrModelDownloader\(|\.downloadModel\(',
);

/// 能出站：客户端 / 下载器类型（构造或注入都算）、出站调用、响应体 / 响应类型、
/// HTTP 库的 import。
final RegExp _network = RegExp(
  r'\bResumableDownloader\b|\bHttpClient\b|\bcreateTrustedHttpClient\(|'
  r'\bcreateAppHttpClient\(|'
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
  pending: 8,
  nonModel: 52,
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
  '../packages/fushi_engine/lib/tts/providers/fish_audio_tts_provider.dart':
      'Fish Audio 云端合成出来的音频',
  '../packages/fushi_engine/lib/utils/misc/resumable_downloader.dart':
      '断点续传原语本身（谁构造它由本守卫逐文件分类）',
  'lib/src/creator/enhancements/local_audio_enhancement.dart': '制卡单词音频',
  'lib/src/media/audiobook/remote/audiobookshelf_stream_service.dart':
      'Audiobookshelf 有声书封面（注入的 http.Client，bodyBytes 落盘）',
  'lib/src/media/manga/mihon/desktop_mihon_runtime.dart': 'Mihon 扩展 / 漫画图片',
  'lib/src/media/manga/online/mokuro_moe_volume_downloader.dart': '在线漫画卷',
  'lib/src/media/metadata/book_art_scrape_service.dart':
      '书 / 漫画 / 游戏的封面与横幅图片（含 AniList 横幅回落，#5062）',
  'lib/src/media/music/plugin_client/music_plugin_download.dart': '音乐插件曲目',
  'lib/src/media/music/server/music_server_downloads.dart': '音乐服务器曲目',
  'lib/src/media/novel/online/lnreader_online_book.dart': '在线轻小说章节 / 整本 EPUB',
  'lib/src/media/novel/web/web_novel_library.dart': '网络小说章节 / 插图',
  'lib/src/media/source_library/source_file_system.dart': '来源库远端媒体文件',
  'lib/src/media/video/bluray_java_runtime.dart': '蓝光 BD-J 的 Java 运行时（播放依赖）',
  'lib/src/media/video/anime_episode_downloader.dart': '在线番剧整集',
  'lib/src/media/video/online/anime_source_video_client.dart': '视频源扩展整集',
  'lib/src/media/video/url_stream_video.dart': '串流视频的字幕 / 附件',
  'lib/src/media/video/video_shader_downloader.dart': 'mpv 着色器',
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

bool _isProvider(String code) =>
    RegExp(r'\bextends\s+ModelAsset\b').hasMatch(code);

typedef _Unit = ({String name, String code});

/// 初始化列表项里构造时立即求值的部分（AST 版）：抹掉所有函数字面量（构造时只建闭包、
/// 不执行），以及不被调用 / 不作为接收者的私有标识符（给私有字段接线、撕下引用）。
String _eagerInitializerCode(DartSource parsed, ConstructorInitializer init) {
  final AstNode root = init is ConstructorFieldInitializer
      ? init.expression
      : init;
  final List<String> chars = parsed.code(root).split('');
  final int base = root.offset;
  void blank(AstNode node) {
    final int from = node.offset - base;
    final int to = node.end - base;
    for (int k = from; k < to && k < chars.length; k++) {
      if (k >= 0 && chars[k] != '\n') chars[k] = ' ';
    }
  }

  for (final FunctionExpression fn in nodesOf<FunctionExpression>(root)) {
    blank(fn);
  }
  for (final SimpleIdentifier id in nodesOf<SimpleIdentifier>(root)) {
    if (!id.name.startsWith('_')) continue;
    final AstNode? parent = id.parent;
    final bool isInvokedOrDereferenced =
        (parent is MethodInvocation &&
            (parent.methodName == id || receiverOf(parent) == id)) ||
        (parent is FunctionExpressionInvocation && parent.function == id) ||
        (parent is PropertyAccess && receiverOf(parent) == id) ||
        (parent is PrefixedIdentifier && parent.prefix == id) ||
        (parent is IndexExpression && receiverOf(parent) == id) ||
        (parent is PostfixExpression &&
            parent.operand == id &&
            parent.operator.lexeme == '!');
    if (!isInvokedOrDereferenced) blank(id);
  }
  return chars.join();
}

/// provider 文件里绕过 `install` 的下载入口：返回下载到盘的入口名。
List<String> _bypassDownloads(String source) {
  final DartSource parsed = DartSource(source);
  final List<_Unit> units = <_Unit>[];
  final Set<_Unit> roots = <_Unit>{};
  final List<_Unit> installs = <_Unit>[];
  final List<_Unit> constructorEntries = <_Unit>[];

  for (final CompilationUnitMember d in parsed.unit.declarations) {
    if (d is ClassDeclaration &&
        d.extendsClause?.superclass.name.lexeme == 'ModelAsset') {
      final String className = d.namePart.typeName.lexeme;
      for (final ClassMember m in nodesOf<ClassMember>(d)) {
        switch (m) {
          case ConstructorDeclaration():
            final List<String> eagerParts = <String>[
              parsed.code(m.parameters),
              for (final ConstructorInitializer init in m.initializers)
                _eagerInitializerCode(parsed, init),
              parsed.code(m.body),
            ];
            for (final ConstructorFieldInitializer init
                in m.initializers.whereType<ConstructorFieldInitializer>()) {
              if (init.fieldName.name.startsWith('_')) {
                units.add((
                  name: init.fieldName.name,
                  code: parsed.code(init.expression),
                ));
              }
            }
            final String ctorName = m.name == null
                ? className
                : '$className.${m.name!.lexeme}';
            constructorEntries.add((
              name: ctorName,
              code: eagerParts.join('\n'),
            ));
          case MethodDeclaration():
            final _Unit u = (name: m.name.lexeme, code: parsed.code(m));
            units.add(u);
            if (m.name.lexeme == 'install' && !m.isStatic) {
              roots.add(u);
              installs.add(u);
            }
          case FieldDeclaration():
            for (final VariableDeclaration v in m.fields.variables) {
              units.add((name: v.name.lexeme, code: parsed.code(v)));
            }
          case PrimaryConstructorBody():
            break;
        }
      }
      continue;
    }
    switch (d) {
      case FunctionDeclaration():
        units.add((name: d.name.lexeme, code: parsed.code(d)));
      case TopLevelVariableDeclaration():
        for (final VariableDeclaration v in d.variables.variables) {
          units.add((name: v.name.lexeme, code: parsed.code(v)));
        }
      case ClassDeclaration():
        units.add((name: d.namePart.typeName.lexeme, code: parsed.code(d)));
      case MixinDeclaration():
        units.add((name: d.name.lexeme, code: parsed.code(d)));
      case EnumDeclaration():
        units.add((name: d.namePart.typeName.lexeme, code: parsed.code(d)));
      case ExtensionDeclaration() when d.name != null:
        units.add((name: d.name!.lexeme, code: parsed.code(d)));
      case ExtensionTypeDeclaration():
        units.add((name: d.namePart.typeName.lexeme, code: parsed.code(d)));
      case TypeAlias():
        units.add((name: d.name.lexeme, code: parsed.code(d)));
      default:
        break;
    }
  }

  final Map<String, List<_Unit>> privates = <String, List<_Unit>>{};
  for (final _Unit u in units) {
    if (u.name.startsWith('_')) {
      (privates[u.name] ??= <_Unit>[]).add(u);
    }
  }
  final RegExp installCall = RegExp(r'\.install\b');
  String closure(_Unit entry) {
    final Set<_Unit> reached = <_Unit>{entry};
    final List<_Unit> frontier = <_Unit>[entry];
    while (frontier.isNotEmpty) {
      final _Unit d = frontier.removeLast();
      for (final RegExpMatch m in RegExp(r'\b_\w+').allMatches(d.code)) {
        for (final _Unit target in privates[m.group(0)] ?? const <_Unit>[]) {
          if (reached.add(target)) frontier.add(target);
        }
      }
      if (installCall.hasMatch(d.code)) {
        for (final _Unit target in installs) {
          if (reached.add(target)) frontier.add(target);
        }
      }
    }
    return reached.map((_Unit d) => d.code).join('\n');
  }

  return <String>[
    for (final _Unit c in constructorEntries)
      if (_downloadsToDisk(closure(c))) c.name,
    for (final _Unit u in units)
      if (!u.name.startsWith('_') &&
          !roots.contains(u) &&
          _downloadsToDisk(closure(u)))
        u.name,
  ];
}

/// 没标 `@visibleForOverriding` 的 `install` 覆写：返回 `路径 类名`。
List<String> _openInstalls(Map<String, String> sources) {
  final List<({String path, String name, AstNode node, Set<String> supers})>
  types = <({String path, String name, AstNode node, Set<String> supers})>[];
  for (final MapEntry<String, String> file in sources.entries) {
    if (!file.value.contains('class ') && !file.value.contains('mixin ')) {
      continue;
    }
    final DartSource parsed = DartSource(file.value);
    for (final CompilationUnitMember d in parsed.unit.declarations) {
      switch (d) {
        case ClassDeclaration():
          types.add((
            path: file.key,
            name: d.namePart.typeName.lexeme,
            node: d,
            supers: <String>{
              if (d.extendsClause != null)
                d.extendsClause!.superclass.name.lexeme,
              for (final NamedType t
                  in d.withClause?.mixinTypes ?? const <NamedType>[])
                t.name.lexeme,
              for (final NamedType t
                  in d.implementsClause?.interfaces ?? const <NamedType>[])
                t.name.lexeme,
            },
          ));
        case MixinDeclaration():
          types.add((
            path: file.key,
            name: d.name.lexeme,
            node: d,
            supers: <String>{
              for (final NamedType t
                  in d.onClause?.superclassConstraints ?? const <NamedType>[])
                t.name.lexeme,
              for (final NamedType t
                  in d.implementsClause?.interfaces ?? const <NamedType>[])
                t.name.lexeme,
            },
          ));
        default:
          break;
      }
    }
  }
  final Set<String> assets = <String>{'ModelAsset'};
  for (bool grew = true; grew;) {
    grew = false;
    for (final ({String path, String name, AstNode node, Set<String> supers}) t
        in types) {
      if (t.supers.any(assets.contains) && assets.add(t.name)) {
        grew = true;
      }
    }
  }
  return <String>[
    for (final ({String path, String name, AstNode node, Set<String> supers}) t
        in types)
      if (t.supers.any(assets.contains))
        for (final MethodDeclaration m in nodesOf<MethodDeclaration>(t.node))
          if (m.name.lexeme == 'install' &&
              !m.isStatic &&
              !m.metadata.any(
                (Annotation a) => a.name.name == 'visibleForOverriding',
              ))
            '${t.path} ${t.name}',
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
      for (final SourceFile f in productDartSources()) f.path: f.text,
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
