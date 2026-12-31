// tests-for-changes: docs/bugs/**
// tests-for-changes: fushi/lib/**

import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:test/test.dart';

import '../helpers/dart_decl_ast.dart';
import '../helpers/source_corpus.dart';

/// 「界面里的导入 / 导出 / 选文件再做」流程必须进操作目录（CLI / AI / MCP 同一份），
/// 或写明为什么不进（拍板台 PGpPujl99g：CLI 要能做 app 里能点的操作）。
///
/// 扫描对象：`lib/`（`lib/src/ops/` 以外）里公开的 `Future<…> pickAnd*/import*/export*(`
/// 声明——这类函数几乎都是一个用户能点的「把东西搬进 / 搬出 app」的动作。它的名字
/// 在 `lib/src/ops/` 里出现过（路由直接调它）就算接上了；否则必须在 [_notRouted]
/// 登记一条，值以下列前缀之一开头：
/// - `covered:` 路由用别的入口做了同一件事（写明 CLI 命令）；
/// - `ui-only:` 只能由界面完成（写明为什么）；
/// - `internal:` 不是用户动作（同步 / 迁移 / 平台管线内部调用）；
/// - `pending <bug slug>:` 还没接，已登记待补（`docs/bugs/BUG-*-<slug>.md` 必须存在；
///   用 slug 不用号：撞号时 settle 会改号，slug 不变）。
///
/// 同名声明在不止一个文件里出现（`importFile`、`exportPackage`、接口与实现成对……）
/// 时，名字本身分不出是哪一个：`ops/` 里出现了这个名字，只能说明其中某一个接上了。
/// 这类名字按文件判：某个 `ops/` 文件既提到这个名字、又 import 了声明它的文件，才算
/// 那个文件里的接上了；其余的必须按 `'<lib/… 路径>#<名字>'` 逐个登记，裸名字登记不算
/// （否则一条 `internal:` 会把以后别处新写的同名用户流程一起放过）。
///
/// 新写这样一个流程却没接路由也没登记，这里就红：要么同时接 ctl 路由 + CLI 命令 +
/// 操作描述，要么在这里写明理由。接上之后把条目删掉（留着也会红）。
const Map<String, String> _notRouted = <String, String>{
  // ── 已由别的路由覆盖 ──────────────────────────────────────────────────
  'exportProfileToJson':
      'covered: fushi_cli profile export（/api/admin/profiles/:id/export）',
  'importProfileFromJson':
      'covered: fushi_cli profile import（/api/admin/profiles/import）',
  'importAndSwitchProfile':
      'covered: fushi_cli profile import + profile activate',
  'pickAndOpenMangaAudioPackageImport':
      'covered: fushi_cli tts import-package（tts.manga.import-package，界面版只多一步选文件再开导入页）',
  'exportReceivedBackup':
      'covered: fushi_cli backup received-export（backup.received.export，同一份 zip 经 ReceivedDeviceBackups.copyArchiveTo；界面版只多一步另存为 / 分享面板）',
  'importFromDirectory':
      'covered: fushi_cli dict import（/api/admin/dictionaries/import）',
  'importFromFile':
      'covered: fushi_cli dict import（/api/admin/dictionaries/import）',
  'lib/src/models/local_audio_manager.dart#importFile':
      'covered: 设置动作的 CLI 入口（settings/audio_sources_cli.dart，fushi_cli config run）；设置页与 CLI 都直接调它',
  'importShaderFile':
      'covered: 设置动作的 CLI 入口（media/video/video_settings_cli.dart）',
  'importLuaScriptFile':
      'covered: 设置列表项 video.player.mpv_lua_scripts_list 的 cliList（fushi_cli config items）',
  'importFolder':
      'covered: fushi_cli library import <路径…>（ctl_library_import.dart）',
  'importFromInbox': 'covered: fushi_cli library import <路径…>（收件箱只是界面上的一个默认目录）',
  'importInboxDirectory': 'covered: fushi_cli library import <路径…>',
  'importLocalFolderOnce': 'covered: fushi_cli library import <目录>',
  'importLocalFolderOnceAt':
      'covered: fushi_cli library import <目录> / library source add + scan',
  'importBatchPaths': 'covered: fushi_cli library import --kind manga <路径…>',
  'importMangaBatchFolder':
      'covered: fushi_cli library import --kind manga <目录>',
  'importMangaBatchPaths':
      'covered: fushi_cli library import --kind manga <路径…>',
  'importMangaFromPdf': 'covered: fushi_cli library import --kind manga <pdf>',
  'importMangaAudioManifest':
      'covered: fushi_cli tts import（tts.manga.import，共用 checkMangaAudioManifest）',
  'pickAndImportMangaAudio': 'covered: fushi_cli tts import（tts.manga.import）',
  'importRemoteBookFolder':
      'internal: 云同步拉书时由 sync_orchestrator 调用（fushi_cli sync run）',
  'importRemoteBooks':
      'internal: 云同步拉书时由 sync_orchestrator 调用（fushi_cli sync run）',
  'lib/src/reader/font_download_service.dart#importFile':
      'covered: 自定义字体导入的底层，CustomFontLibrary.importFile 经 fushi_cli config fonts 路由调用',
  'importVideoSubtitleCopy':
      'covered: fushi_cli video sub-import 经 VideoPlayerRemoteControl.importSubtitle 进入播放页，与界面共用 _copyImportedSubtitleIntoLibrary',
  'lib/src/pages/implementations/video_fushi/playback_remote.part.dart#importSubtitle':
      'covered: VideoPlayerRemoteControl.importSubtitle 的实现，fushi_cli video 字幕导入经接口调到这里',
  'lib/src/pages/implementations/video_fushi/playback_driver.part.dart#importSubtitleFile':
      'covered: 播放页拖放 / 面板导入外挂字幕按画面来源的分流（_importExternalSubtitle 调），fushi_cli video 字幕导入经 importSubtitleFromRemote',
  'lib/src/pages/implementations/video_fushi/web_source.part.dart#importSubtitleFile':
      'covered: 网页档的外挂字幕导入（_WebVideoPlaybackController 对 _VideoPlaybackDriver.importSubtitleFile 的实现）',
  'lib/src/pages/implementations/video_fushi/playback_driver.part.dart#importSubtitleFromRemote':
      'covered: VideoPlayerRemoteControl.importSubtitle 按画面来源的分流，fushi_cli video 字幕导入经接口调到这里',
  'lib/src/pages/implementations/video_fushi/web_source.part.dart#importSubtitleFromRemote':
      'covered: 网页档对 _VideoPlaybackDriver.importSubtitleFromRemote 的实现，fushi_cli video 字幕导入',
  'lib/src/pages/implementations/video_fushi/playback_driver.part.dart#exportClip':
      'covered: 播放页片段导出按画面来源的分流（_VideoPlaybackDriver.exportClip），fushi_cli video clip 经 VideoPlayerRemoteControl.startClipExport 调到这里',
  'pickAndImportPrimary':
      'covered: 字幕面板「导入字幕文件」行按字幕路线的分流（_VideoSubtitleRoute，界面版只多一步系统选文件），fushi_cli video 字幕导入经 VideoPlayerRemoteControl.importSubtitle',
  // ── 不是用户动作 ──────────────────────────────────────────────────────
  'importPackageSeries':
      'internal: 有声书包 / 有声漫画包导入里合并系列档案的一步（audiobook.package.import、tts.manga.import-package）',
  'lib/src/media/tracking/plugin/tracking_plugin_manager.dart#exportPackage':
      'internal: 追踪插件经互联共享时打包（interconnect_source_share_*）',
  'lib/src/sync/shared_plugin_store.dart#exportPackage':
      'internal: 互联共享源 / 插件时的打包端口',
  'lib/src/restricted/music_plugin_ui_feature.dart#pickAndInstall':
      'covered: 登记槽的接口声明，实现是 pickAndInstallMusicPlugin，fushi_cli music plugin-install',
  'lib/src/restricted/full/music_plugin_install.dart#pickAndInstall':
      'covered: 登记槽的实现，转调 pickAndInstallMusicPlugin，fushi_cli music plugin-install',
  'lib/src/media/music/plugin/music_shared_plugin_store.dart#exportPackage':
      'internal: 上面这个端口的音乐插件实现',
  'lib/src/media/tracking/plugin/tracking_shared_plugin_store.dart#exportPackage':
      'internal: 上面这个端口的追踪插件实现',
  'exportPresetIconToFile': 'internal: 应用图标换肤的平台管线（main.dart / app_icon_apply）',
  'importLogin': 'internal: Bangumi 旧 token 迁移到插件追踪器',
  'lib/src/models/app_model.dart#importSyncedLocalAudioDb':
      'internal: 同步拉下本地音频库后的落地',
  'lib/src/sync/sync_host_assembly.dart#importSyncedLocalAudioDb':
      'internal: SyncHostContext 窄接口上的同一个落地钩子（实现是 AppModel 那一份）',
  'importMediaServerProgress':
      'internal: 媒体服务器作品入库（MediaServerVideoLibrary.addToLibrary）里把服务器观看状态补进新入库行的一步（BUG-5455），不是单独的用户动作',
  'lib/src/media/music/music_audio_intake_port.dart#importAudioFiles':
      'internal: 音乐导入端口给视频侧的纯音频入口（用户入口 importMusicFiles 另行登记）',
  'lib/src/media/music/music_audio_intake.dart#importAudioFiles':
      'internal: 音乐导入端口的底层实现（用户入口 importMusicFiles 另行登记）',
  'importBook':
      'internal: 来源扫描引擎（fushi_engine）的 PdfImportPort 在 app 上的实现（source_library_scanner 的 _AppPdfImport），扫描 / 重扫时由引擎调用；用户入口是 fushi_cli library import <pdf> 与 library.source.add（登记来源即扫描）',
  'importManga':
      'internal: 来源扫描引擎（fushi_engine）的 PdfImportPort 在 app 上的实现（source_library_scanner 的 _AppPdfImport），扫描 / 重扫时由引擎调用；用户入口是 fushi_cli library import --kind manga <pdf> 与 library.source.add（登记来源即扫描）',
  'importLnReaderLegacySnapshot':
      'internal: v183 宿主步骤 m2/lnreader_import 把旧 LNReader 状态文件一次性导入专用表（LnReaderLegacyImportStep），是迁移内部一步，不是用户动作',
  'importLegacyMainDatabase':
      'internal: 复习库换代迁移的前置一步（SrsGen4MigrationController 在换代迁移之前调，把主库里协议 1 的 srs_* 表导成协议 3 库），是迁移内部一步，不是单独的用户动作',
  'importModels':
      'ui-only: 仅安装设备上经用户文件选择器授权的离线 ONNX 模型；远端调用不能授予本地文件权限或替换当前设备的模型。',
  'exportBatch': 'ui-only: 旧版只读后的一次性迁移向导（migration_page），不是日常操作',
  'importPastedTextBook':
      'ui-only: 输入是剪贴板粘贴的文本；CLI 等价做法是存成 .txt 后 fushi_cli library import',
  'lib/src/media/music/music_audio_intake_port.dart#importMusicFiles':
      'covered: 端口接口声明；实现 MusicAudioIntake.importMusicFiles 经 fushi_cli music import 调用',
  'importMusicFolder':
      'covered: 音乐页「添加文件夹」，与 music.source.add 同走 addLocalFolderAsSource（登记即扫描）；已登记的目录对应 music.scan',
  'importIptvChannels':
      'covered: fushi_cli video iptv-import（经 importLoadedIptvPlaylist 落库，界面与路由共用）',
  'pickAndApplyVideoFrameCover':
      'covered: fushi_cli video cover-frame（界面版多一步滑动选帧，换封面同一函数）',
  'exportTranscribedSrt':
      'covered: fushi_cli audiobook export-transcript（没挂到书上的转录结果，同取 preferredTranscriptExportPath；已挂到书上的用 export-srt）',
  'exportWindowRecording':
      'internal: 制卡管线内部取录制帧拼片段（gal_hook_mining_coordinator），用户入口是 fushi_cli game mine',
  'exportAudiobookM4b':
      'covered: fushi_cli audiobook export-m4b（管线本体，exportTtsAudiobookM4b 读库后调它）',
  'lib/src/media/manga/reader/page/manga_read_aloud_support.dart#exportClip':
      'covered: fushi_cli tts clip（MangaReadAloud.exportClip 与它同走 exportMangaLineClipVideo）',
  'importSyncedBookFile':
      'covered: fushi_cli peer book-download（书架页下载与它同走 RemoteBookDownloader；云同步对比那条是 config run sync.compare_apply）',
};

const Set<String> _validReasonPrefixes = <String>{
  'covered',
  'ui-only',
  'internal',
};

final RegExp _pendingSlugPattern = RegExp(r'^[a-z0-9-]+$');

bool _isFlowName(String name) {
  for (final String prefix in const <String>['pickAnd', 'import', 'export']) {
    if (name.startsWith(prefix) && name.length > prefix.length) {
      final int next = name.codeUnitAt(prefix.length);
      return next >= 0x41 && next <= 0x5A;
    }
  }
  return false;
}

bool _isFutureReturnType(TypeAnnotation? type) =>
    type is NamedType &&
    type.name.lexeme == 'Future' &&
    type.typeArguments != null &&
    type.question == null;

List<String> _declaredFlowsIn(String source) {
  if (!source.contains('Future<')) return const <String>[];
  if (!source.contains('pickAnd') &&
      !source.contains('import') &&
      !source.contains('export')) {
    return const <String>[];
  }
  final CompilationUnit unit = parseString(
    content: source,
    throwIfDiagnostics: false,
  ).unit;
  final List<String> names = <String>[];
  for (final FunctionDeclaration f in nodesOf<FunctionDeclaration>(unit)) {
    if (f.isGetter || f.isSetter) continue;
    if (f.functionExpression.typeParameters != null) continue;
    if (_isFutureReturnType(f.returnType) && _isFlowName(f.name.lexeme)) {
      names.add(f.name.lexeme);
    }
  }
  for (final MethodDeclaration m in nodesOf<MethodDeclaration>(unit)) {
    if (m.isGetter || m.isSetter || m.isOperator) continue;
    if (m.typeParameters != null) continue;
    if (_isFutureReturnType(m.returnType) && _isFlowName(m.name.lexeme)) {
      names.add(m.name.lexeme);
    }
  }
  return names;
}

/// 校验登记理由的格式；通过时返回 `pending` 指向的 BUG slug（非 pending 返回 null），
/// 格式不对时抛出断言失败。
String? _parseReasonOrFail(String key, String reason) {
  final int colon = reason.indexOf(':');
  final bool hasBody =
      colon > 0 &&
      colon + 2 < reason.length &&
      reason[colon + 1] == ' ' &&
      reason[colon + 2].trim().isNotEmpty;
  expect(hasBody, isTrue, reason: '$key：$reason');
  final String head = reason.substring(0, colon);
  if (_validReasonPrefixes.contains(head)) return null;
  const String pendingPrefix = 'pending ';
  expect(head.startsWith(pendingPrefix), isTrue, reason: '$key：$reason');
  final String slug = head.substring(pendingPrefix.length);
  expect(_pendingSlugPattern.hasMatch(slug), isTrue, reason: '$key：$reason');
  return slug;
}

/// [file]（`lib/…` 路径）被别的文件 import 时写的 URI。
String _packageUri(String file) => 'package:fushi/${file.substring(4)}';

void main() {
  final Map<String, String> sources = <String, String>{
    for (final SourceFile src in dartSourcesUnder('lib')) src.path: src.text,
  };
  bool isOps(String path) => path.startsWith('lib/src/ops/');
  final Map<String, String> opsSources = <String, String>{
    for (final MapEntry<String, String> e in sources.entries)
      if (isOps(e.key)) e.key: e.value,
  };

  /// 流程名 → 声明它的文件（`ops/` 以外）。
  final Map<String, Set<String>> flows = <String, Set<String>>{};
  for (final MapEntry<String, String> e in sources.entries) {
    if (isOps(e.key)) continue;
    for (final String name in _declaredFlowsIn(e.value)) {
      flows.putIfAbsent(name, () => <String>{}).add(e.key);
    }
  }
  bool ambiguous(String name) => flows[name]!.length > 1;

  /// [file] 里声明的 [name] 有没有接上路由：唯一声明时 `ops/` 提到名字即可；同名
  /// 声明不止一处时，提到名字的 `ops/` 文件还必须 import [file]。
  bool routed(String name, String file) {
    final RegExp mention = RegExp('\\b$name\\b');
    final String uri = _packageUri(file);
    return opsSources.values.any(
      (String text) =>
          mention.hasMatch(text) && (!ambiguous(name) || text.contains(uri)),
    );
  }

  /// [file] 里的 [name] 对应的登记键；没有登记为 null。
  String? registrationOf(String name, String file) {
    if (!ambiguous(name)) return _notRouted.containsKey(name) ? name : null;
    final String key = '$file#$name';
    return _notRouted.containsKey(key) ? key : null;
  }

  // 手动导入已迁到 fushi_engine，扫描 app 的 lib/ 不再能从函数声明发现它。
  test('歌单导入命令和音乐页使用同一个手动快照入口', () {
    const String entry = 'importMusicPlaylistFileManually';
    final route = DartSource(
      opsSources['lib/src/ops/ctl_music_playlist_routes.dart']!,
    );
    final binding =
        nodesOf<MethodInvocation>(
          route.body('_buildPlaylistEditOps'),
        ).singleWhere(
          (call) =>
              call.methodName.name == 'write' &&
              call.argumentList.arguments.first.toSource() ==
                  'MusicPlaylistOps.importFile',
        );
    expect(callsNamed(binding.argumentList.arguments[1], entry), hasLength(1));
    final page = DartSource(
      sources['lib/src/pages/implementations/music/music_playlist_actions.dart']!,
    );
    expect(
      callsNamed(page.body('musicImportPlaylistFile'), entry),
      hasLength(1),
    );
  });

  test('扫描器自检：已接路由的流程与登记的流程都扫得到', () {
    expect(flows, contains('importMangaAudioManifest'));
    expect(
      flows.values.fold<int>(0, (int n, Set<String> files) => n + files.length),
      greaterThan(_notRouted.length),
    );
    expect(
      flows.entries.where(
        (MapEntry<String, Set<String>> e) =>
            e.value.any((String f) => routed(e.key, f)),
      ),
      isNotEmpty,
    );
    // 同名多处声明的自检：字体库的 importFile 接了路由，本地音频库的同名函数没接，
    // 两者必须被分开判断（按名字判就会互相掩护）。
    expect(ambiguous('importFile'), isTrue);
    expect(
      routed('importFile', 'lib/src/reader/custom_font_library.dart'),
      isTrue,
    );
    expect(
      routed('importFile', 'lib/src/models/local_audio_manager.dart'),
      isFalse,
    );
  });

  test('video sub-import 的本地、远端和网页档都走界面的字幕副本导入', () {
    final DartSource route = DartSource(
      sources['lib/src/ops/ctl_video_player_routes.dart']!,
    );
    expect(
      callsNamed(route.body('importSubtitle'), 'importSubtitle'),
      isNotEmpty,
    );
    final DartSource player = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    void forwards(String method, String callee, {String? owner}) {
      expect(
        callsNamed(player.body(method, owner: owner), callee),
        isNotEmpty,
        reason: '$method 应转交 $callee',
      );
    }

    forwards('importSubtitle', 'importSubtitleFromRemote');
    forwards(
      'importSubtitleFromRemote',
      '_importSubtitleIntoPlayer',
      owner: '_PlayerVideoPlaybackDriver',
    );
    forwards('_importSubtitleIntoPlayer', 'remoteControlImport');
    forwards(
      'remoteControlImport',
      '_importLibrarySubtitle',
      owner: '_LibrarySubtitleRoute',
    );
    forwards('_importLibrarySubtitle', '_importExternalSubtitle');
    forwards('_importExternalSubtitle', 'importSubtitleFile');
    forwards(
      'importSubtitleFile',
      '_importExternalSubtitleInner',
      owner: '_PlayerVideoPlaybackDriver',
    );
    forwards(
      'remoteControlImport',
      '_importRemoteSubtitle',
      owner: '_RemoteSubtitleRoute',
    );
    forwards('_importRemoteSubtitle', '_importRemoteSubtitleFile');
    forwards('_importRemoteSubtitle', '_importRemoteSecondarySubtitleFile');
    forwards(
      'importSubtitleFromRemote',
      '_importWebSubtitleFile',
      owner: '_WebVideoPlaybackController',
    );
    for (final String method in <String>[
      '_importExternalSubtitleInner',
      '_importRemoteSubtitleFile',
      '_importRemoteSecondarySubtitleFile',
      '_importWebSubtitleFile',
    ]) {
      forwards(method, '_copyImportedSubtitleIntoLibrary');
    }
    forwards('_copyImportedSubtitleIntoLibrary', 'importVideoSubtitleCopy');
  });

  test('导入 / 导出 / 选文件流程要么接了路由，要么登记了理由', () {
    final List<String> missing = <String>[
      for (final MapEntry<String, Set<String>> e in flows.entries)
        for (final String file in e.value)
          if (!routed(e.key, file) && registrationOf(e.key, file) == null)
            ambiguous(e.key)
                ? '$file#${e.key}（同名声明不止一处，按「路径#名字」登记）'
                : '${e.key}（$file）',
    ];
    expect(
      missing,
      isEmpty,
      reason:
          '新的界面流程没进操作目录：接 ctl 路由 + CLI 命令 + op 描述，'
          '或在 _notRouted 写明理由。\n${missing.join('\n')}',
    );
  });

  test('登记表没有过期条目（接上路由或删掉函数后要删登记）', () {
    for (final String key in _notRouted.keys) {
      final int hash = key.indexOf('#');
      final String name = hash < 0 ? key : key.substring(hash + 1);
      final String? file = hash < 0 ? null : key.substring(0, hash);
      expect(flows.containsKey(name), isTrue, reason: '$key 已不存在，删掉登记');
      final Set<String> declared = flows[name]!;
      if (file == null) {
        expect(
          declared,
          hasLength(1),
          reason:
              '$name 在 ${declared.join('、')} 都有声明，裸名字登记分不出是哪个：改按「路径#名字」逐个登记',
        );
        expect(
          routed(name, declared.single),
          isFalse,
          reason: '$name 已接路由，删掉登记',
        );
      } else {
        expect(declared, contains(file), reason: '$key：$file 里已没有 $name，删掉登记');
        expect(
          declared.length,
          greaterThan(1),
          reason: '$name 只剩 $file 一处声明，改用裸名字登记',
        );
        expect(routed(name, file), isFalse, reason: '$key 已接路由，删掉登记');
      }
    }
  });

  test('理由格式正确；pending 指向的 BUG 文件存在', () {
    final List<String> bugFiles = <String>[
      for (final FileSystemEntity e in Directory('../docs/bugs').listSync())
        e.uri.pathSegments.last,
    ];
    for (final MapEntry<String, String> e in _notRouted.entries) {
      final String? bug = _parseReasonOrFail(e.key, e.value);
      if (bug != null) {
        expect(
          bugFiles.any(
            (String f) => RegExp('^BUG-\\d+-$bug\\.md\$').hasMatch(f),
          ),
          isTrue,
          reason: '${e.key} 指向的 $bug 没有 docs/bugs/BUG-*-$bug.md',
        );
      }
    }
  });
}
