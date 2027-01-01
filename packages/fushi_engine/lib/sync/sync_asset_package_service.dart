import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:drift/drift.dart';
import 'package:fushi_engine/dictionary/dictionary_edition.dart';
import 'package:fushi_engine/dictionary/dictionary_engine_hooks.dart';
import 'package:fushi_engine/dictionary/dictionary_install.dart';
import 'package:fushi_engine/epub/book_import_landing.dart';
import 'package:fushi_engine/epub/book_title_conflict.dart';
import 'package:fushi_engine/foundation/engine_log.dart';
import 'package:fushi_engine/foundation/managed_file_keeper.dart'
    show discardIntoManagedReclaim;
import 'package:fushi_engine/media/audiobook/audiobook_chapter_manifest.dart';
import 'package:fushi_engine/media/audiobook/standalone_subtitle_book.dart'
    show
        generatedSubtitleBodyRow,
        importGeneratedSubtitleBody,
        rebuildGeneratedSubtitleBody;
import 'package:fushi_engine/media/import/generated_book_language.dart'
    show BookLanguageEvidence, resolveGeneratedBookLanguage;
import 'package:fushi_engine/media/import/epub_backed_srt_book.dart'
    show epubBackedSrtBookUid;
import 'package:fushi_engine/models/local_audio_content_id.dart';
import 'package:fushi_engine/models/local_audio_source_pref.dart';
import 'package:fushi_engine/platform/file_hard_link.dart';
import 'package:fushi_engine/sync/audiobook_partial_package.dart';
import 'package:fushi_engine/sync/audiobook_content_revision.dart'
    show audiobookContentState;
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:fushi_engine/utils/archive/zip_range_archive.dart';
import 'package:fushi_engine/utils/misc/safe_file_name.dart';
import 'package:fushi_audio/fushi_audio_core.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_core/storage/directory_move.dart'
    show moveDirectoryMerging;
import 'package:fushi_dictionary/fushi_dictionary_core.dart'
    show kDictKanjiPartSettingKeys, kanjiPartSettingsIn;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:path/path.dart' as p;

/// [SyncAssetPackageService.importLocalAudioPackage] 的解析结果：已解压到本机
/// staging 目录的 .db 文件 + manifest 携带的配置。注册（拷进库目录 / 写 prefs /
/// 推 native）由调用方（`AppModel.importSyncedLocalAudioDb`）完成。
class LocalAudioPackageContents {
  const LocalAudioPackageContents({
    required this.dbFile,
    required this.displayName,
    required this.enabled,
    required this.sources,
    this.contentId,
  });
  final File dbFile;
  final String displayName;
  final bool enabled;
  final List<LocalAudioSourcePref> sources;

  /// 库的内容身份（拍板 pr3481）。新版本导出的包在 manifest 里带着；旧版本的包
  /// 没有，由 [SyncAssetPackageService.importLocalAudioPackage] 对解出的 .db 现算。
  /// 只有 .db 读不出（损坏 / 不是音频库）时为 null。
  final String? contentId;
}

/// 有声书资产包缺**必需**资源：manifest 的 `resources` 映射里找不到 [sourcePath]
/// 对应的包内文件（源文件在导出端就已经不在磁盘上，导出侧把它记进
/// `manifest.missingResources`）。
///
/// 旧实现在这里静默回退成 `<targetDir>/<basename>`，把一个「看着像样但不存在」的
/// 路径写进 DB（`upsertAudiobook` / `upsertSrtBook`）并报导入成功，用户拿到一本
/// 「有字幕没声音」的书且没有任何报错（BUG-1577）。导入端必须在写 DB **之前**抛出，
/// 让调用方（互联下载 / 同步 pull / 备份恢复）能把失败报出来。
///
/// 为什么不「跳过缺的那个音频、把剩下的导进来」：cue 的 `audioFileIndex` 是**位置
/// 索引**，音频列表少一个元素会让缺口之后的每一条 cue 都对到错误的音轨——静默错位
/// 比明确失败更糟。
class SyncAssetPackageIncompleteException implements Exception {
  const SyncAssetPackageIncompleteException({
    required this.sourcePath,
    this.missingAtExport = const <String>[],
  });

  /// 包里没有登记的必需资源在**导出端**的原路径。
  final String sourcePath;

  /// 导出端记录的完整缺失清单（`manifest.missingResources`）。旧版本产出的包没有
  /// 这个字段 → 空列表（缺键不算错误，见 [_missingAtExport]）。
  final List<String> missingAtExport;

  @override
  String toString() {
    final String extra = missingAtExport.isEmpty
        ? ''
        : '; missing at export: ${missingAtExport.join(', ')}';
    return 'SyncAssetPackageIncompleteException: package carries no resource '
        'for "$sourcePath"$extra';
  }
}

/// [SyncAssetPackageService.importAudioSubtitlePackage] 拒绝「只更新字幕」的原因。
enum AudiobookSubtitleRefreshFailure {
  /// 本机没有这本有声书（没有音频可配）：只更新字幕无从谈起，要走整本下载。
  notLocal,

  /// 本机音频条数与 host 不同：cue 的 `audioFileIndex` 是位置索引，硬搬会整本
  /// 错位，要改走「重新下载有声书」把音频一起换掉。
  audioMismatch,
}

/// 「只更新字幕」在写盘 / 写库之前被拒绝（见 [AudiobookSubtitleRefreshFailure]）。
class AudiobookSubtitleRefreshException implements Exception {
  const AudiobookSubtitleRefreshException(
    this.reason, {
    this.localAudioCount,
    this.remoteAudioCount,
  });

  final AudiobookSubtitleRefreshFailure reason;
  final int? localAudioCount;
  final int? remoteAudioCount;

  @override
  String toString() =>
      'AudiobookSubtitleRefreshException(${reason.name}'
      '${localAudioCount == null ? '' : ', local=$localAudioCount'}'
      '${remoteAudioCount == null ? '' : ', remote=$remoteAudioCount'})';
}

class SyncAssetPackageService {
  SyncAssetPackageService({
    required FushiDatabase db,
    SyncAudiobookPlayback? playback,
  }) : _database = (() => db),
       _injectedPlayback = playback;

  /// 每次操作现取连接的那一种：长活的宿主（互联 host 的库服务）用它，库换代（切档案 / 恢复备份）之后
  /// 不会还攥着启动时的那条连接。
  SyncAssetPackageService.live(FushiDatabase Function() database)
    : _database = database,
      _injectedPlayback = null;

  final FushiDatabase Function() _database;
  FushiDatabase get _db => _database();

  final SyncAudiobookPlayback? _injectedPlayback;

  /// 本机播放器（没注入就用进程级注册的那个，见 [syncAudiobookPlayback]）。
  SyncAudiobookPlayback? get _playback =>
      _injectedPlayback ?? syncAudiobookPlayback;

  /// 会话身份 [sessionBookKey] 的有声书此刻是否装在本机播放器里：这时后台来的安装会被
  /// 拒绝（[AudiobookInUseException]）。
  bool audiobookInUse(String sessionBookKey) =>
      _playback?.holdsAudiobook(sessionBookKey) ?? false;

  Future<File> exportDictionaryPackage({
    required String dictionaryName,
    required Directory dictionaryResourceRoot,
    required File outputFile,
  }) async {
    final DictionaryMetaRow meta = (await _db.getAllDictionaryMetadata())
        .singleWhere((DictionaryMetaRow row) => row.name == dictionaryName);
    final Directory sourceDir = Directory(
      p.join(dictionaryResourceRoot.path, dictionaryName),
    );

    // 主 isolate：收集文件清单（zip 内路径 → 磁盘路径），不读内容。
    final Map<String, String> archivePathToSource = <String, String>{};
    if (await sourceDir.exists()) {
      await for (final FileSystemEntity entity in listTree(
        sourceDir.path,
        followLinks: true,
      )) {
        if (entity is! File) continue;
        final String relativePath = p
            .relative(entity.path, from: sourceDir.path)
            .replaceAll(r'\', '/');
        archivePathToSource['resources/$relativePath'] = entity.path;
      }
    }

    final String manifestJson = jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      'kind': 'dictionary',
      'dictionary': _dictionaryManifest(meta),
    });

    outputFile.parent.createSync(recursive: true);
    // 词典 JSON 可压缩，保留 deflate 省上传体积；词典资源文件较小，单文件入内存可接受。
    await _zipPackageInIsolate(
      outputPath: outputFile.path,
      manifestJson: manifestJson,
      archivePathToSource: archivePathToSource,
      storeResources: false,
    );
    return outputFile;
  }

  /// 把同步包 [packageFile] 装进本机词典库，返回被它换掉的那本的真名（全新的一本为 null）。
  ///
  /// 换掉哪一本由版次定（[DictionaryEdition]），两种：同名的，和这个包的替代记录点名、且
  /// 本机那份的 `index.json` 摘要也对得上的旧版（[DictionaryEdition.mayRemove]，改名更新）。
  /// 名字像、版本号像都不算。换掉的那本的位置、开关、折叠、内容语言、显示名由新的一本继承：
  /// 包里带的是对端自己的设置。
  ///
  /// 先解到暂存目录，再经 [DictionaryInstall.run] 一次切换：旧本在新本完整落地、元数据提交
  /// 之后才删，失败或中途退出都回到旧本。只有切换那一小步释放引擎映射；换掉了旧本（包括
  /// 失败回滚）时引擎是空的，由 [reloadEngine] 装回。
  Future<String?> importDictionaryPackage({
    required File packageFile,
    required Directory dictionaryResourceRoot,
    Future<void> Function()? reloadEngine,
  }) async {
    final String manifestJson = await _readManifestInIsolate(packageFile.path);
    final Map<String, Object?> manifest = _typedMap(jsonDecode(manifestJson));
    if (manifest['kind'] != 'dictionary') {
      throw FormatException('Unexpected package kind: ${manifest['kind']}');
    }
    final Map<String, Object?> dictionary = _mapValue(manifest, 'dictionary');
    final String name = _requireSinglePathSegment(
      _stringValue(dictionary, 'name'),
      'name',
    );
    DictionaryInstall.checkName(name);
    final String metadataJson = _stringValue(dictionary, 'metadataJson');

    final Directory stage = await DictionaryInstall.createStage(
      dictionaryResourceRoot,
    );
    try {
      final Directory staged = Directory(p.join(stage.path, 'dictionary'));
      await staged.create();
      await _extractResourcesInIsolate(
        packagePath: packageFile.path,
        targetDirPath: staged.path,
        prefix: 'resources',
      );
      final DictionaryEdition incoming = DictionaryEdition.fromMetadata(
        name,
        metadataJson,
        indexDigest: await readDictionaryIndexDigest(staged),
      );
      final ({DictionaryMetaRow row, DictionaryEdition edition})? replaced =
          await _dictionaryReplacedBy(incoming, dictionaryResourceRoot);
      if (replaced != null && await staged.list().isEmpty) {
        // 空包（对端丢了词典文件还照样打的包）不能换掉一本好的。
        throw FormatException('Dictionary package carries no files: $name');
      }

      Future<void> install() => DictionaryInstall.run(
        root: dictionaryResourceRoot,
        name: name,
        previous: replaced?.row.name,
        publish: (Directory destination) =>
            moveDirectoryMerging(staged, destination),
        commit: (String stamp, void Function() committed) async {
          await _db.transaction(() async {
            if (replaced != null && replaced.row.name != name) {
              await _db.deleteDictionaryMeta(replaced.row.name);
            }
            await _db.upsertDictionaryMeta(
              _importedDictionaryRow(
                dictionary,
                name: name,
                metadataJson: _installedMetadata(
                  metadataJson,
                  stamp: stamp,
                  lineage: incoming.replacing(<DictionaryEdition>[
                    ?replaced?.edition,
                  ]).supersedesMetadata,
                  settingsFrom: replaced?.row.metadataJson,
                ),
                settings: replaced?.row,
              ),
            );
          });
          committed();
        },
        flushCommits: _db.flushCommitsToDisk,
      );

      if (replaced == null) {
        // 全新的一本：没有被映射的旧文件，引擎不必停。
        await install();
        return null;
      }
      try {
        await withDictionaryMappingsReleased<void>(install);
      } finally {
        await reloadEngine?.call();
      }
      return replaced.row.name;
    } finally {
      try {
        if (await stage.exists()) await stage.delete(recursive: true);
      } on FileSystemException catch (error, stack) {
        engineLog.log('SyncAssetPackage.dictionaryStage', error, stack);
      }
    }
  }

  /// 词典同步包 [archive] 自己声明的版次（清单里的元数据 + 包内 `index.json` 的摘要）；不是
  /// 词典包为 null。只读目录与这两个小条目，云端的包不用整份下载。
  static Future<DictionaryEdition?> readDictionaryPackageEdition(
    ZipRangeArchive archive,
  ) async {
    final Uint8List? manifestBytes = await archive.readEntry('manifest.json');
    if (manifestBytes == null) return null;
    final Object? manifest = jsonDecode(utf8.decode(manifestBytes));
    if (manifest is! Map || manifest['kind'] != 'dictionary') return null;
    final Map<String, Object?> dictionary = _typedMap(manifest['dictionary']);
    final Uint8List? index = await archive.readEntry('resources/index.json');
    return DictionaryEdition.fromMetadata(
      _stringValue(dictionary, 'name'),
      _stringValue(dictionary, 'metadataJson'),
      indexDigest: index == null
          ? null
          : dictionaryIndexDigest(utf8.decode(index, allowMalformed: true)),
    );
  }

  /// [incoming] 装进来要换掉本机的哪一本；没有为 null。改名更新只认替代记录里最近的那一份：
  /// 更早的还在，说明是用户自己留着的。
  Future<({DictionaryMetaRow row, DictionaryEdition edition})?>
  _dictionaryReplacedBy(DictionaryEdition incoming, Directory root) async {
    final Map<String, DictionaryMetaRow> rows = <String, DictionaryMetaRow>{
      for (final DictionaryMetaRow r in await _db.getAllDictionaryMetadata())
        r.name: r,
    };
    for (final String name in <String>{
      incoming.name,
      for (final DictionaryEdition e in incoming.supersedes) e.name,
    }) {
      final DictionaryMetaRow? row = rows[name];
      if (row == null) continue;
      final DictionaryEdition edition = await DictionaryEdition.readInstalled(
        row,
        root,
      );
      if (name == incoming.name || incoming.mayRemove(edition)) {
        return (row: row, edition: edition);
      }
    }
    return null;
  }

  /// 同步包装进来后的元数据：包里的安装事实 + 本机印记 + 替代记录，混合词典汉字部分的开关 /
  /// 位置属于用户设置，取被换掉的那本的（[settingsFrom]）。
  static String _installedMetadata(
    String packaged, {
    required String stamp,
    required String? lineage,
    required String? settingsFrom,
  }) {
    final Map<String, String> settings = <String, String>{};
    if (settingsFrom != null) {
      settings.addAll(kanjiPartSettingsIn(_metadataMap(settingsFrom)));
    }
    return jsonEncode(<String, String>{
      for (final MapEntry<String, String> e in _metadataMap(packaged).entries)
        if (settingsFrom == null || !kDictKanjiPartSettingKeys.contains(e.key))
          e.key: e.value,
      ...settings,
      kDictSupersedesKey: ?lineage,
      DictionaryInstall.stampKey: stamp,
    });
  }

  static Map<String, String> _metadataMap(String json) {
    try {
      final Object? decoded = jsonDecode(json);
      return <String, String>{
        if (decoded is Map)
          for (final MapEntry<Object?, Object?> e in decoded.entries)
            if (e.value is String) '${e.key}': e.value! as String,
      };
    } on FormatException {
      return const <String, String>{};
    }
  }

  /// [settings]：继承设置的那一行（被换掉的旧本）；null 时用包里的。
  static DictionaryMetadataCompanion _importedDictionaryRow(
    Map<String, Object?> dictionary, {
    required String name,
    required String metadataJson,
    required DictionaryMetaRow? settings,
  }) => DictionaryMetadataCompanion.insert(
    name: name,
    formatKey: _stringValue(dictionary, 'formatKey'),
    order: settings?.order ?? _intValue(dictionary, 'order'),
    type: Value(_stringValue(dictionary, 'type')),
    metadataJson: Value(metadataJson),
    hiddenLanguagesJson: Value(
      settings?.hiddenLanguagesJson ??
          _stringValue(dictionary, 'hiddenLanguagesJson'),
    ),
    collapsedLanguagesJson: Value(
      settings?.collapsedLanguagesJson ??
          _stringValue(dictionary, 'collapsedLanguagesJson'),
    ),
    // BUG-2158 新增列。**不能用 _stringValue**：它缺键就抛 FormatException，
    // 而那之前生成的同步包里根本没有这个键。缺键 → '[]' = 全部「继承」。
    expandedLanguagesJson: Value(
      settings?.expandedLanguagesJson ??
          (dictionary['expandedLanguagesJson'] is String
              ? dictionary['expandedLanguagesJson']! as String
              : '[]'),
    ),
    // 包里没有这两项（它们是各设备自己的设置）：有旧本就继承，没有就不写。
    languageOverride: settings == null
        ? const Value<String?>.absent()
        : Value<String?>(settings.languageOverride),
    displayName: settings == null
        ? const Value<String?>.absent()
        : Value<String?>(settings.displayName),
  );

  /// 读 `.fushiaudio` 包 manifest 里的 `contentRevision`（打包时 host 的内容版本，
  /// 见 [exportAudioDatabasePackage]）。旧 host 打的包没有这个键 → null。只读中央
  /// 目录与 manifest，不解压资源。包不是合法 zip / 没有 manifest 时照抛。
  static Future<String?> readAudioPackageContentRevision(
    File packageFile,
  ) async {
    final Object? manifest = jsonDecode(
      await _readManifestInIsolate(packageFile.path),
    );
    if (manifest is! Map) return null;
    final Object? revision = manifest['contentRevision'];
    return revision is String && revision.isNotEmpty ? revision : null;
  }

  /// 打包一本有声书为 `.fushiaudio`。支持两类：
  /// - **srt-backed**（EPUB 配对）：[bookKey] 非空、host 有 Audiobooks 行 → manifest
  ///   带 `audiobook` 段、cue 走 bookKey 命名空间（原行为，逐字节不变）。
  /// - **纯 SRT（standalone）有声书**：无 Audiobooks 行（[bookKey] 省略或空）→
  ///   manifest `audiobook` 段为 null、资源仅取 SrtBook 自身音频/字幕/封面、cue 走
  ///   **uid** 命名空间（SrtBook cue 键）。这样纯 SRT 有声书也能跨设备打包下载。
  ///
  /// [bookKey] 可省略：省略时从 [srtBookUid] 对应 SrtBook 的 bookKey 派生（standalone
  /// 该 bookKey 为空 → 纯 SRT 分支）。
  ///
  /// [relativePaths]：清单里的路径只写包内名字，不写本机绝对路径（要分享给别人的包：绝对路径
  /// 里有系统用户名）。读端只拿它当 `resources` 的键，两种写法都认。
  ///
  /// [omit]：收端已经有的文件内容（增量包，`audiobook_partial_package.dart`）。内容在里面的
  /// 文件不进包，只在清单的 `reuse` 段按内容指明。只能发给认得 `reuse` 的收端。
  Future<File> exportAudioDatabasePackage({
    required String srtBookUid,
    required File outputFile,
    String? bookKey,
    bool relativePaths = false,
    Set<AudiobookPackageFile> omit = const <AudiobookPackageFile>{},
  }) async {
    final SrtBookRow srtBook = (await _db.getSrtBookByUid(srtBookUid))!;
    final String effectiveBookKey = (bookKey != null && bookKey.isNotEmpty)
        ? bookKey
        : srtBook.bookKey;
    // 纯 SRT：无 Audiobooks 行（effectiveBookKey 为空则连查都不查）。
    final AudiobookRow? audiobook = effectiveBookKey.isNotEmpty
        ? await _db.getAudiobookByBookKey(effectiveBookKey)
        : null;
    // cue 命名空间：srt-backed=bookKey（Audiobook cue）；否则是这条 srt 行身份的命名空间
    // （[SrtBookRepository.stateKeyOf]：独立字幕书是 uid，只剩配对行的有声书是正文
    // bookKey——v183 起它的 cue 在那里，按 uid 取会导出空包，v183 I1 复审）。
    final String cueKey = audiobook != null
        ? effectiveBookKey
        : await SrtBookRepository(_db).stateKeyOf(srtBookUid);
    final List<AudioCueRow> cues = await _db.getCuesForBook(cueKey);
    // TODO-1165：SRT 书标签名（标签每设备本地，跨设备按名带进 manifest）。
    final List<BookTagRow> srtTags = await _db.getTagsForSrtBook(srtBook.uid);

    // 音频按「播放器真正会播的那一份」解析（存下来的 audioPathsJson；旧目录模式行
    // 启动时已落表）。没落成表的目录模式行解析不出音频，目录记为缺失（见下）。
    final _EffectiveAudio audiobookAudio = audiobook == null
        ? const _EffectiveAudio.empty()
        : await _resolveEffectiveAudio(
            audiobook.audioPathsJson,
            rootRegistry.tryResolveNullable(audiobook.audioRoot),
          );
    final _EffectiveAudio srtAudio = await _resolveEffectiveAudio(
      srtBook.audioPathsJson,
      rootRegistry.tryResolveNullable(srtBook.audioRoot),
    );
    final List<File> files = _audioPackageFiles(
      audiobook: audiobook,
      srtBook: srtBook,
      audiobookAudioPaths: audiobookAudio.paths,
      srtAudioPaths: srtAudio.paths,
    );

    // 旧目录模式行没落成表（目录不存在 / 一个音频文件都没有）：没有任何 audioPaths 可登记为
    // 缺失，只能把 audioRoot 自己记下来，否则这个空包「空得毫无痕迹」。
    //
    // 它与「某个具体音频文件缺失」**不是同一类失败**，故除了汇进
    // `missingResources`（诊断文案），还单独下发 `unresolvedAudioRoots`：导入端
    // 要能分开判——纯字幕书零音频是合法的，音频根解析失败不是（BUG-2551）。
    final List<String> unresolvedAudioRoots = <String>[
      if (audiobookAudio.missingRoot != null) audiobookAudio.missingRoot!,
      if (srtAudio.missingRoot != null) srtAudio.missingRoot!,
    ];
    // 「包里缺资源」不得伪装成成功：每一个没能进包的源文件都记进
    // `manifest.missingResources` 随包 travel，导入端据此报错/给出诊断，而不是
    // 编一个 basename 路径写进 DB（BUG-1577）。
    final List<String> missingResources = <String>[...unresolvedAudioRoots];

    // 主 isolate：分配唯一文件名，建立 manifest 的 resources 映射（源路径→名）
    // 与 isolate 的 zip 内路径映射（resources/名→源路径）。
    final Map<String, String> resourceNames = <String, String>{}; // src -> name
    final Map<String, String> archivePathToSource = <String, String>{};
    final Set<String> usedNames = <String>{};
    for (final File file in files) {
      if (!await file.exists()) {
        // 源文件已不在磁盘：旧实现只 continue，包里静默少一个资源。
        missingResources.add(file.path);
        continue;
      }
      final String name = _uniqueFileName(file, usedNames);
      resourceNames[file.path] = name;
      archivePathToSource['resources/$name'] = file.path;
    }
    // 逐 token 时间 sidecar 跟着字幕走（与 [exportAudioSubtitlePackage] 同口径）：
    // 只有与字幕**同名不同扩展**才会被读到。此前整包不带它，「重新下载有声书」后
    // 本机要么丢了逐 token 时间、要么留着上一版的旧 sidecar（BUG-3248）。
    final String? srtName =
        resourceNames[rootRegistry.localPathOrEmpty(srtBook.srtPath)];
    final File tokensSidecar = File(
      p.setExtension(
        rootRegistry.localPathOrEmpty(srtBook.srtPath),
        '.tokens.jsonl',
      ),
    );
    if (srtName != null && await tokensSidecar.exists()) {
      final String name = p.setExtension(srtName, '.tokens.jsonl');
      if (usedNames.add(name)) {
        resourceNames[tokensSidecar.path] = name;
        archivePathToSource['resources/$name'] = tokensSidecar.path;
      }
    }

    // 有声书制作台的成品：每章的清单跟着它的音频走，收端才认得出这是按章制作的、能接着
    // 补章（`audiobook_chapter_manifest.dart`）。旧导入端照样解出来，不认识也无妨。
    for (final String audio in <String>{
      ...audiobookAudio.paths,
      ...srtAudio.paths,
    }) {
      final String? audioName = resourceNames[audio];
      if (audioName == null) continue;
      final File chapterManifest = File(audiobookChapterManifestOf(audio));
      if (!await chapterManifest.exists()) continue;
      final String name = audiobookChapterManifestOf(audioName);
      if (!usedNames.add(name)) continue;
      resourceNames[chapterManifest.path] = name;
      archivePathToSource['resources/$name'] = chapterManifest.path;
    }

    final Map<String, Object?> reuse = <String, Object?>{};
    if (omit.isNotEmpty) {
      final Map<String, AudiobookPackageFile> digests =
          await digestAudiobookFiles(resourceNames.keys);
      for (final MapEntry<String, String> e in resourceNames.entries) {
        final AudiobookPackageFile? file = digests[e.key];
        if (file == null || !omit.contains(file)) continue;
        archivePathToSource.remove('resources/${e.value}');
        reuse[e.value] = file.toJson();
      }
    }

    // 这份包是 host 哪一版内容打的（与互联清单的 `contentRevision`、导出缓存的
    // 版本同一个值）。在打包前算：文件若在打包途中又变了，记下的只会比包旧——下载端
    // 最多多提示一次「有更新」，不会漏报。旧导入端忽略未知键。
    final String contentRevision = (await audiobookContentState(
      _db,
      audiobook: audiobook,
      srtBook: srtBook,
    )).revision;
    final Map<String, Object?> manifest = <String, Object?>{
      'schemaVersion': 1,
      'kind': 'audioDatabase',
      'contentRevision': contentRevision,
      // 纯 SRT 有声书无 Audiobooks 行 → audiobook 段为 null，导入端据此走纯 SRT 分支。
      'audiobook': audiobook != null
          ? _audiobookManifest(audiobook, audiobookAudio.paths)
          : null,
      'srtBook': <String, Object?>{
        ..._srtBookManifest(srtBook, srtAudio.paths),
        if (srtTags.isNotEmpty)
          'tags': <String>[for (final BookTagRow t in srtTags) t.name],
      },
      'cues': cues.map(_audioCueManifest).toList(),
      'resources': resourceNames,
      if (reuse.isNotEmpty) kAudiobookPackageReuseKey: reuse,
      // 只在真有缺失时出现：健康包与旧包同形（旧导入端忽略未知键，向后兼容）。
      // 导出**不因部分缺失整包失败**——一本书缺 1 个文件不该让整个备份/同步中断，
      // 拒绝落库的判断留给导入端（它才知道哪些资源是必需的）。
      if (missingResources.isNotEmpty) 'missingResources': missingResources,
      // 旧导入端忽略未知键 → 旧包/新包互通（BUG-2551）。
      if (unresolvedAudioRoots.isNotEmpty)
        'unresolvedAudioRoots': unresolvedAudioRoots,
    };
    final String manifestJson = jsonEncode(
      relativePaths ? _withPackagePaths(manifest, resourceNames) : manifest,
    );

    outputFile.parent.createSync(recursive: true);
    // 音频/字幕/封面已是压缩格式或很小，STORE 既流式（不整大文件入内存）又不浪费 CPU。
    await _zipPackageInIsolate(
      outputPath: outputFile.path,
      manifestJson: manifestJson,
      archivePathToSource: archivePathToSource,
      storeResources: true,
    );
    return outputFile;
  }

  /// 后台同步用的 [importAudioDatabasePackage]：本机这本书已不是 [expected] 那一版、或正装
  /// 在播放器里时**返回**拒绝的原因（本机那份没动，下一轮重新判，不是失败）；装好了返回
  /// null。坏包、断流、磁盘满等真正的失败照旧抛；增量包引用的文件没了
  /// （[AudiobookReuseMissingException]）也抛——那不是「下一轮再说」，是当场改用整包。
  Future<AudiobookInstallRefused?> installAudioDatabasePackageIfUnchanged({
    required File packageFile,
    required Directory audioDatabaseRoot,
    required String bookKeyOverride,
    required AudiobookExpectedContent expected,
  }) async {
    try {
      await importAudioDatabasePackage(
        packageFile: packageFile,
        audioDatabaseRoot: audioDatabaseRoot,
        bookKeyOverride: bookKeyOverride,
        expected: expected,
      );
      return null;
    } on AudiobookReuseMissingException {
      rethrow;
    } on AudiobookInstallRefused catch (refused) {
      return refused;
    }
  }

  /// Imports an audiobook package. [bookKeyOverride] re-keys the imported
  /// audiobook + cues AND the SRT book's bookKey to the importing device's own
  /// book. Cross-device sync needs this because bookKey = sanitized title is
  /// stable across devices, but the override lets the caller bind the package to
  /// the exact local book it resolved.
  ///
  /// 整套切换（BUG-6374）：包先完整解到本书目录下一个全新的版本目录（[_StagedAudiobook]），
  /// 逐个文件核对就绪后，才在一个库事务里把行与 cue 一次换过去；在那之前任何一步失败
  /// （断流、坏包、磁盘满、转码失败、进程被杀），库与旧文件都原样不动，不会新旧混用。
  /// 旧文件在提交之后才回收。
  ///
  /// 播放器正装着这本书时抛 [AudiobookInUseException]；[stopPlayback] 为 true（用户自己
  /// 点的更新）则在新文件就绪之后、切换之前停掉会话。[expected] 非 null 时，切换那一刻
  /// 本机这本书已不是那一版就抛 [AudiobookChangedException]。
  ///
  /// [keepMissing] 只给「放回本机自己打的备份」用：打包时就已经缺的文件照样登记（仍指着原来
  /// 的路径，与备份前一样是缺失），不因为缺一个文件让其余的都放不回去。
  Future<void> importAudioDatabasePackage({
    required File packageFile,
    required Directory audioDatabaseRoot,
    String? bookKeyOverride,
    AudiobookExpectedContent? expected,
    bool stopPlayback = false,
    bool keepMissing = false,
  }) async {
    final String manifestJson = await _readManifestInIsolate(packageFile.path);
    final Map<String, Object?> manifest = _typedMap(jsonDecode(manifestJson));
    if (manifest['kind'] != 'audioDatabase') {
      throw FormatException('Unexpected package kind: ${manifest['kind']}');
    }
    // 纯 SRT 有声书包 audiobook 段为 null（standalone，无 Audiobooks 行）；
    // srt-backed 包才有 audiobook 段。据此分流，纯 SRT 走 uid 身份专用分支。
    final Object? rawAudiobook = manifest['audiobook'];
    final Map<String, Object?> srtBook = _mapValue(manifest, 'srtBook');
    final ({Map<String, Object?>? audiobook, String identity}) target =
        await _resolvePackageTarget(
          audiobook: rawAudiobook is Map ? _typedMap(rawAudiobook) : null,
          srtBook: srtBook,
          identityOverride: bookKeyOverride,
        );
    final Map<String, Object?>? audiobook = target.audiobook;
    final Map<String, Object?> resources = _mapValue(manifest, 'resources');
    // 导出端记的缺失清单，只用于把错误信息说清楚；旧包没有这个键 → 空列表
    // （缺键绝不能让整包导入失败，用户手上有旧包）。
    final List<String> missingAtExport = _missingAtExport(manifest);
    // 导出端声明了 audioRoot 却一个音频都枚举不出来的根（BUG-2551）；旧包无此键。
    final List<String> unresolvedAudioRoots = _unresolvedAudioRoots(manifest);

    if (audiobook == null) {
      // 纯 SRT（standalone）有声书：身份=uid、cue 走 uid 命名空间。
      await _importStandaloneSrtPackage(
        packageFile: packageFile,
        audioDatabaseRoot: audioDatabaseRoot,
        srtBook: srtBook,
        resources: resources,
        missingAtExport: missingAtExport,
        unresolvedAudioRoots: unresolvedAudioRoots,
        cues: _listValue(manifest, 'cues'),
        reuse: manifest[kAudiobookPackageReuseKey],
        expected: expected,
        stopPlayback: stopPlayback,
      );
      return;
    }

    final String bookKey = target.identity;
    // The on-disk directory name must be filesystem-safe: a bookKey (sanitized
    // title) is mostly safe but may still contain spaces/unicode; _safeDirName
    // strips any Windows-invalid chars. The DB still keys rows by [bookKey];
    // only the storage directory name is sanitized.
    final Directory bookDir = _audioBookDir(
      audioDatabaseRoot,
      bookKey,
      'bookKey',
    );
    if (!stopPlayback) _refuseWhilePlaying(bookKey);
    await _StagedAudiobook.use(
      _db,
      bookDir,
      (_StagedAudiobook staged) => _installAudiobook(
        staged: staged,
        packageFile: packageFile,
        manifest: manifest,
        audiobook: audiobook,
        srtBook: srtBook,
        resources: resources,
        missingAtExport: missingAtExport,
        unresolvedAudioRoots: unresolvedAudioRoots,
        bookKey: bookKey,
        expected: expected,
        stopPlayback: stopPlayback,
        keepMissing: keepMissing,
      ),
    );
  }

  /// 这份包落在本机哪个有声书身份上——**唯一判定处**。`audiobook` 非 null = 正文书的有声书
  /// （`identity` 是本机 bookKey），null = 独立字幕书（`identity` 是 uid）；播放器占用、
  /// 覆盖前提、cue、文件目录全用这一个 `identity`。
  ///
  /// 对端只剩配对行（没有 audiobooks 行）的有声书发来的包没有 audiobook 段，长得像独立
  /// 字幕书，身份却是正文书：会话、cue、断点都在正文 bookKey 下，按包里的 uid 判占用会漏掉
  /// 正在播的这本，按独立字幕书落地还会另生成一本正文。对端写明了 `paired`、uid 是配对行的
  /// 规范形，或本机同 uid 的行就绑在正文书上，都按正文书的有声书装：对齐用它自己的字幕。
  ///
  /// [identityOverride] 是调用方认定的身份（URL 上的键、本机 EPUB 的 bookKey）：正文书的
  /// 有声书一律装到它名下（两端 bookKey 可以不同，BUG-414）；独立字幕书的 uid 两端相同，
  /// 对不上就拒绝，不悄悄装到另一本书上。
  Future<({Map<String, Object?>? audiobook, String identity})>
  _resolvePackageTarget({
    required Map<String, Object?>? audiobook,
    required Map<String, Object?> srtBook,
    required String? identityOverride,
  }) async {
    if (audiobook != null) {
      return (
        audiobook: audiobook,
        identity: identityOverride ?? _stringValue(audiobook, 'bookKey'),
      );
    }
    final String uid = _stringValue(srtBook, 'uid');
    final String localBookKey =
        bookKeyOfAudiobookId(
          (await _db.getSrtBookByUid(uid))?.audiobookId ?? '',
        ) ??
        '';
    final String senderBookKey = _nullableString(srtBook, 'bookKey') ?? '';
    final bool paired =
        localBookKey.isNotEmpty ||
        srtBook['paired'] == true ||
        (senderBookKey.isNotEmpty &&
            uid == epubBackedSrtBookUid(senderBookKey));
    final String? override = identityOverride == uid ? null : identityOverride;
    if (!paired) {
      if (override != null) {
        throw FormatException(
          'Package is the subtitle book "$uid", not "$override"',
        );
      }
      return (audiobook: null, identity: uid);
    }
    final String bookKey =
        override ?? (localBookKey.isNotEmpty ? localBookKey : senderBookKey);
    if (bookKey.isEmpty) {
      throw FormatException('Package "$uid" does not say which book it is for');
    }
    return (
      audiobook: <String, Object?>{
        'bookKey': bookKey,
        'audioPaths': srtBook['audioPaths'],
        'alignmentFormat': 'srt',
        'alignmentPath': _stringValue(srtBook, 'srtPath'),
      },
      identity: bookKey,
    );
  }

  /// [importAudioDatabasePackage] 的 EPUB / 漫画有声书分支：解到 [staged]、整套就绪后切换。
  Future<void> _installAudiobook({
    required _StagedAudiobook staged,
    required File packageFile,
    required Map<String, Object?> manifest,
    required Map<String, Object?> audiobook,
    required Map<String, Object?> srtBook,
    required Map<String, Object?> resources,
    required List<String> missingAtExport,
    required List<String> unresolvedAudioRoots,
    required String bookKey,
    required AudiobookExpectedContent? expected,
    required bool stopPlayback,
    required bool keepMissing,
  }) async {
    final Directory targetDir = staged.dir;
    // [keepMissing]：打包时就缺的照旧指着原来那个路径（外接盘接回来还能用）。
    final Set<String> missing = <String>{};
    String resourcePath(String source) {
      if (keepMissing && _resourceName(resources, source) == null) {
        missing.add(source);
        return source;
      }
      return _requiredResourcePath(
        targetDir,
        resources,
        source,
        missingAtExport,
      );
    }

    // 先把**必需**资源（对齐文件 / 音频 / 字幕）解析成落地路径：包里没有登记的
    // 立刻抛 [SyncAssetPackageIncompleteException]，且抛在解压与写 DB **之前**——
    // 既不往 DB 写不存在的路径，也不留下「解压了一半、DB 无行」的残迹。
    final String alignmentPath = resourcePath(
      _stringValue(audiobook, 'alignmentPath'),
    );
    final List<String> audioPaths = _stringList(
      audiobook,
      'audioPaths',
    ).map((String path) => resourcePath(path)).toList();
    // BUG-2551：srt-backed 有声书的不变式是「EPUB + 音频 + 对齐」——零个音频不是
    // 一本安静的书，是一本坏书。上面的必需资源校验是 `.map()` 里的**逐元素**检查，
    // 空列表一次都不执行，于是「导出端一个音频都没解析出来」的包一路静默落库：
    // 对端收到字幕 / 对齐 / 封面、`audioPathsJson` 写成 `[]`、HTTP 200、同步报告
    // 记一次成功。而空列表在书架的断链判据里又恰好算「没问题」（`hasMissingPaths`
    // 对空列表返回 false），连红徽章都不亮——用户只看到「字幕同步了、音频没有」。
    // 更糟的是它是个吸收态：host 一旦有了这行，下一轮 sweep 的 `remoteKeys` 就命中，
    // client 永远不再重推。必须在写 DB 前抛出，让调用方把失败报出来。
    if (audioPaths.isEmpty && !keepMissing) {
      throw SyncAssetPackageIncompleteException(
        sourcePath: unresolvedAudioRoots.isNotEmpty
            ? unresolvedAudioRoots.first
            : 'audiobook:$bookKey/audio',
        missingAtExport: missingAtExport,
      );
    }
    final String srtPath = resourcePath(_stringValue(srtBook, 'srtPath'));
    // 封面是装饰性资源：缺了降级为无封面，不阻断整本书导入。
    final String? coverPath = _optionalResourcePath(
      targetDir,
      resources,
      srtBook,
      'coverPath',
    );

    await _unpackVersion(
      staged: staged,
      packageFile: packageFile,
      reuse: manifest[kAudiobookPackageReuseKey],
      identity: bookKey,
      audioPaths: audioPaths,
    );
    await _requireExtracted(
      targetDir,
      <String>[
        ...audioPaths,
        alignmentPath,
        srtPath,
      ].where((String path) => !missing.contains(path)).toList(),
      missingAtExport,
    );
    // 发送端「引用原文件」导入的 AIFF 书会原样进包；Android 播放器不认 AIFF，落库前
    // 转成 FLAC（与本机复制导入同一条规则，BUG-3312）。
    final List<String> playableAudioPaths = keepMissing
        ? audioPaths
        : await AudiobookStorage.transcodePersistedAiff(audioPaths);

    // 写库段必须原子（BUG-2551）：这三张表是**一本书**，分三次 await 写下去时，
    // 任何一步抛出（磁盘满、标签表冲突、cue 批量写失败）都会把前面写下的行留在库里。
    // 而书架的所有「补拉有声书」入口判据都是「有没有这行」——半成品行一落，占位卡、
    // 书卡菜单、对比弹窗同时消失，用户再也没有第二次下载的入口。判据问磁盘只解决了
    // 一半，写入不原子的话，判据再对也会被半成品骗过去。
    //
    // 解压刻意留在事务外：它是文件操作、耗时长，包进去等于整段持锁；失败时整个版本
    // 目录丢掉（[_StagedAudiobook]），库还指着旧的那一套。
    //
    // 本机已有这本书（host 收到更新推送、client 重新下载 / 拉更新）时，旧行登记的文件
    // 先记下来：写库后新行不再指着的、又落在本书目录里的，交给回收（[discardSupersededFiles]）。
    if (stopPlayback) await _playback?.releaseAudiobook(bookKey);
    final List<String> previousFiles = await registeredFilesOfBook(bookKey);
    final Map<String, String> measured = <String, String>{};
    Future<void> assertReplaceable() async => _assertReplaceable(
      bookKey,
      expected,
      measured,
      audiobook: await _db.getAudiobookByBookKey(bookKey),
      srtBook: await _pairedSrtRowFor(bookKey),
    );
    await assertReplaceable(); // 拿写锁之前先量好盘面。
    await _db.writeLockedTransaction(() async {
      await assertReplaceable();
      await releaseSupersededVersions(staged.bookDir);
      await _db.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: bookKey,
          audioRoot: Value(rootRegistry.toStored(staged.bookDir.path)),
          audioPathsJson: Value<List<StoredPathElement>?>(
            rootRegistry.toStoredAll(playableAudioPaths),
          ),
          alignmentFormat: _stringValue(audiobook, 'alignmentFormat'),
          alignmentPath: rootRegistry.toStored(alignmentPath),
          healthKindRaw: Value(_nullableString(audiobook, 'healthKindRaw')),
          matchRatePct: Value(_nullableInt(audiobook, 'matchRatePct')),
          healthMeasuredAt: Value(_nullableDate(audiobook, 'healthMeasuredAt')),
          healthReason: Value(_nullableString(audiobook, 'healthReason')),
        ),
      );

      // BUG-3098：本机已有这本书的配对行（重新下载有声书、坏包补拉）时必须带上它的
      // `id` 做原位更新——`upsertSrtBook` 的冲突目标是主键 `id`，不带 id 的插入撞的是
      // UNIQUE(uid)，整个事务回滚，「重新下载」永远失败。沿用本机配对行的 uid：书架
      // 条目 / 标签 / 合集都挂在本机 uid 上。
      //
      // 配对行按单一身份 `bk:<bookKey>` 找（v183 I1），本机没有时按本机 bookKey 派生
      // uid（[epubBackedSrtBookUid]），不沿用对端的 uid：对端 uid 是
      // `srtbook_epub_<对端 bookKey>`，带 `bookKeyOverride` 落地时它与本机 bookKey 对不上，
      // 读到这种 uid 的旧版判据（`uid == srtbook_epub_<bookKey>`）都会把它当成别的书。也不按
      // 「同 bookKey 的任一 srt 行」找：那可能是正文恰好是这本书的独立字幕书（另一个
      // 身份），整行覆盖就把它改成了配对行。
      final SrtBookRow? existingSrt = await _pairedSrtRowFor(bookKey);
      final String importedSrtUid =
          existingSrt?.uid ?? epubBackedSrtBookUid(bookKey);
      await _db.upsertSrtBook(
        SrtBooksCompanion.insert(
          id: existingSrt == null
              ? const Value.absent()
              : Value(existingSrt.id),
          uid: importedSrtUid,
          title: _stringValue(srtBook, 'title'),
          author: Value(_nullableString(srtBook, 'author')),
          audioRoot: Value(rootRegistry.toStored(staged.bookDir.path)),
          audioPathsJson: Value<List<StoredPathElement>?>(
            rootRegistry.toStoredAll(playableAudioPaths),
          ),
          srtPath: rootRegistry.toStored(srtPath),
          coverPath: Value(rootRegistry.toStoredNullable(coverPath)),
          importedAt: _intValue(srtBook, 'importedAt'),
          bookKey: Value(bookKey),
        ),
      );
      await _db.inheritPairedSrtCollections(srtUid: importedSrtUid);

      // TODO-1165：按标签名重建 SRT 书标签映射（manifest 按名带来，只增不删）。
      // 缺 'tags' 键（旧包）时安全降级空列表——不能用严格的 _stringList（它对缺键抛）。
      final Object? rawSrtTags = srtBook['tags'];
      final List<String> srtTagNames = rawSrtTags is List
          ? <String>[
              for (final Object? t in rawSrtTags)
                if (t != null && t.toString().isNotEmpty) t.toString(),
            ]
          : const <String>[];
      if (srtTagNames.isNotEmpty) {
        for (final String name in srtTagNames) {
          if (name.isEmpty) continue;
          final int tagId = await _db.getOrCreateTagByName(name);
          await _db.addTagToSrtBook(importedSrtUid, tagId);
        }
      }

      await _replaceCuesKeepingPosition(
        bookKey,
        _listValue(manifest, 'cues').map((Object? raw) {
          final Map<String, Object?> cue = _typedMap(raw);
          return AudioCuesCompanion.insert(
            bookKey: bookKey,
            chapterHref: _stringValue(cue, 'chapterHref'),
            sentenceIndex: _intValue(cue, 'sentenceIndex'),
            textFragmentId: _stringValue(cue, 'textFragmentId'),
            cueText: _stringValue(cue, 'cueText'),
            startMs: _intValue(cue, 'startMs'),
            endMs: _intValue(cue, 'endMs'),
            audioFileIndex: _intValue(cue, 'audioFileIndex'),
            tokenTimingJson: Value(_cueTokenTimingJson(cue)),
          );
        }).toList(),
      );
      _refuseWhilePlaying(bookKey);
    });
    staged.commit();
    await discardSupersededFiles(
      bookDir: staged.bookDir,
      previous: previousFiles,
      current: await registeredFilesOfBook(bookKey),
    );
  }

  /// 导入纯 SRT（standalone）有声书包：无 Audiobooks 行，身份=uid。
  /// 与 srt-backed 分支的差异：不 upsert Audiobooks 行（否则造孤儿脏行）、持久目录
  /// 与 cue 命名空间均用 uid、音频/字幕/封面全取自 srtBook 段（无 audiobook 段）。
  ///
  /// BUG-4197：包里没有正文 EPUB（发端的正文是导入时由 cue 生成的），而阅读器打开
  /// 字幕书必须有正文（bookKey 为空 = 「正文未就绪」打不开）。所以收端按包里同一份
  /// cue 用同一个生成器再生成正文（[importGeneratedSubtitleBody]）；重新下载时本机
  /// 已有正文就按新 cue 就地重建（[rebuildGeneratedSubtitleBody]），不另生一本。
  Future<void> _importStandaloneSrtPackage({
    required File packageFile,
    required Directory audioDatabaseRoot,
    required Map<String, Object?> srtBook,
    required Map<String, Object?> resources,
    required List<String> missingAtExport,
    required List<String> unresolvedAudioRoots,
    required List<Object?> cues,
    required Object? reuse,
    required AudiobookExpectedContent? expected,
    required bool stopPlayback,
  }) async {
    final String uid = _stringValue(srtBook, 'uid');
    // standalone 无 bookKey，持久目录键统一用 uid（与 AudiobookStorage 一致）。
    final Directory bookDir = _audioBookDir(audioDatabaseRoot, uid, 'uid');
    if (!stopPlayback) _refuseWhilePlaying(uid);
    await _StagedAudiobook.use(
      _db,
      bookDir,
      (_StagedAudiobook staged) => _installStandaloneSrt(
        staged: staged,
        packageFile: packageFile,
        srtBook: srtBook,
        resources: resources,
        missingAtExport: missingAtExport,
        unresolvedAudioRoots: unresolvedAudioRoots,
        cues: cues,
        reuse: reuse,
        uid: uid,
        expected: expected,
        stopPlayback: stopPlayback,
      ),
    );
  }

  /// [_importStandaloneSrtPackage] 的本体：解到 [staged]、整套就绪后切换。
  Future<void> _installStandaloneSrt({
    required _StagedAudiobook staged,
    required File packageFile,
    required Map<String, Object?> srtBook,
    required Map<String, Object?> resources,
    required List<String> missingAtExport,
    required List<String> unresolvedAudioRoots,
    required List<Object?> cues,
    required Object? reuse,
    required String uid,
    required AudiobookExpectedContent? expected,
    required bool stopPlayback,
  }) async {
    final Directory targetDir = staged.dir;

    // 同 srt-backed 分支：必需资源先解析（缺则抛），再解压、再写 DB。
    final List<String> audioPaths = _stringList(srtBook, 'audioPaths')
        .map(
          (String path) => _requiredResourcePath(
            targetDir,
            resources,
            path,
            missingAtExport,
          ),
        )
        .toList();
    // BUG-2551：standalone 与 srt-backed 在这里**有意不同**——纯字幕书本来就可以
    // 一个音频都没有（`SrtBooks.audioRoot` / `audioPathsJson` 都是 nullable），
    // 所以不能照搬「空即坏」。坏的是另一件事：导出端**声明了** audioRoot、却一个
    // 音频都枚举不出来（目录被移走 / 已清空），那份声明过的音频真的丢了。
    if (audioPaths.isEmpty && unresolvedAudioRoots.isNotEmpty) {
      throw SyncAssetPackageIncompleteException(
        sourcePath: unresolvedAudioRoots.first,
        missingAtExport: missingAtExport,
      );
    }
    final String srtPath = _requiredResourcePath(
      targetDir,
      resources,
      _stringValue(srtBook, 'srtPath'),
      missingAtExport,
    );
    final String? coverPath = _optionalResourcePath(
      targetDir,
      resources,
      srtBook,
      'coverPath',
    );

    await _unpackVersion(
      staged: staged,
      packageFile: packageFile,
      reuse: reuse,
      identity: uid,
      audioPaths: audioPaths,
    );
    await _requireExtracted(targetDir, <String>[
      ...audioPaths,
      srtPath,
    ], missingAtExport);
    final List<String> playableAudioPaths =
        await AudiobookStorage.transcodePersistedAiff(audioPaths);

    // BUG-4197：正文。本机已有这本字幕书生成的正文（重新下载）→ 沿用并在写库后按
    // 新 cue 重建；否则在写库前生成一本（生成失败整次导入失败，库里不留打不开的
    // 壳行），写库失败再把刚生成的撤掉。EPUB 有声书的配对行不会走到这里
    // （[_resolvePackageTarget] 按身份分流），generatedSubtitleBodyRow 的判据也挡住了它。
    final String title = _stringValue(srtBook, 'title');
    final String? author = _nullableString(srtBook, 'author');
    final List<AudioCue> bodyCues = <AudioCue>[
      for (final Object? raw in cues) _audioCueFromManifest(uid, raw),
    ];
    if (stopPlayback) await _playback?.releaseAudiobook(uid);
    final SrtBookRow? priorSrt = await _db.getSrtBookByUid(uid);
    // 同 srt-backed 分支：旧行登记的文件写库后对比新行再回收（[discardSupersededFiles]）。
    final List<String> previousFiles = _registeredBookFiles(srtBook: priorSrt);
    final EpubBookRow? priorBody = priorSrt == null
        ? null
        : await generatedSubtitleBodyRow(
            _db,
            uid: uid,
            bookKey: priorSrt.bookKey,
          );
    // 包里不带正文语言（只有 cue）：与本机导入同一个判据按 cue 文字定（BUG-6354）。
    final String? bodyLanguage = priorBody != null
        ? null
        : resolveGeneratedBookLanguage(
            BookLanguageEvidence.none,
            sampleText: <String>[for (final AudioCue cue in bodyCues) cue.text],
          );
    final BookImportLanding? landedBody = priorBody != null
        ? null
        : await importGeneratedSubtitleBody(
            db: _db,
            uid: uid,
            title: title,
            author: author,
            language: bodyLanguage,
            cues: bodyCues,
            audioPaths: playableAudioPaths,
            policy: const DuplicatePolicy.suffix(),
          );
    final String bodyKey = priorBody?.bookKey ?? landedBody!.bookKey;

    // 与 srt-backed 分支同纪律：写库段原子（BUG-2551）。半写下的 SrtBooks 行会让
    // 书架上的 standalone 占位卡永久消失，用户再没有第二次下载的入口。
    final Map<String, String> measured = <String, String>{};
    try {
      // 拿写锁之前先量好盘面。
      await _assertReplaceable(
        uid,
        expected,
        measured,
        srtBook: await _db.getSrtBookByUid(uid),
      );
      await _db.writeLockedTransaction(() async {
        // BUG-3098：同 uid 已在本机（重新下载）→ 带 id 原位更新，不撞 UNIQUE(uid)。
        final SrtBookRow? existingSrt = await _db.getSrtBookByUid(uid);
        await _assertReplaceable(uid, expected, measured, srtBook: existingSrt);
        await releaseSupersededVersions(staged.bookDir);
        await _db.upsertSrtBook(
          SrtBooksCompanion.insert(
            id: existingSrt == null
                ? const Value.absent()
                : Value(existingSrt.id),
            uid: uid,
            title: title,
            author: Value(author),
            audioRoot: Value(rootRegistry.toStored(staged.bookDir.path)),
            audioPathsJson: Value<List<StoredPathElement>?>(
              rootRegistry.toStoredAll(playableAudioPaths),
            ),
            srtPath: rootRegistry.toStored(srtPath),
            coverPath: Value(rootRegistry.toStoredNullable(coverPath)),
            importedAt: _intValue(srtBook, 'importedAt'),
            // 身份仍是 uid（没有 Audiobooks 行）；bookKey 指向本机的正文。
            bookKey: Value(bodyKey),
            // 与下面落的 cue 同一组的结论（拍板台 pr4882b）。
            cuesNotSplitFilesJson: Value(_cuesNotSplitFilesJsonOf(srtBook)),
            // 新建的书记下正文的语言；本机已有的行（重新下载）保留用户设过的语言。
            language: existingSrt == null && bodyLanguage != null
                ? Value(bodyLanguage)
                : const Value.absent(),
          ),
        );

        // 标签（manifest 按名带来，只增不删；缺 'tags' 键的旧包安全降级空列表）。
        final Object? rawSrtTags = srtBook['tags'];
        final List<String> srtTagNames = rawSrtTags is List
            ? <String>[
                for (final Object? t in rawSrtTags)
                  if (t != null && t.toString().isNotEmpty) t.toString(),
              ]
            : const <String>[];
        if (srtTagNames.isNotEmpty) {
          for (final String name in srtTagNames) {
            if (name.isEmpty) continue;
            final int tagId = await _db.getOrCreateTagByName(name);
            await _db.addTagToSrtBook(uid, tagId);
          }
        }

        // 走到这里的一定是独立字幕书，cue 命名空间就是 uid（绑在正文书上的配对行在
        // [_resolvePackageTarget] 已分流）。
        await _replaceCuesKeepingPosition(
          uid,
          cues.map((Object? raw) {
            final Map<String, Object?> cue = _typedMap(raw);
            return AudioCuesCompanion.insert(
              bookKey: uid,
              chapterHref: _stringValue(cue, 'chapterHref'),
              sentenceIndex: _intValue(cue, 'sentenceIndex'),
              textFragmentId: _stringValue(cue, 'textFragmentId'),
              cueText: _stringValue(cue, 'cueText'),
              startMs: _intValue(cue, 'startMs'),
              endMs: _intValue(cue, 'endMs'),
              audioFileIndex: _intValue(cue, 'audioFileIndex'),
              tokenTimingJson: Value(_cueTokenTimingJson(cue)),
            );
          }).toList(),
        );
        _refuseWhilePlaying(uid);
      });
    } catch (_) {
      if (landedBody != null) await _rollBackGeneratedBody(landedBody);
      rethrow;
    }
    staged.commit();
    await discardSupersededFiles(
      bookDir: staged.bookDir,
      previous: previousFiles,
      current: _registeredBookFiles(srtBook: await _db.getSrtBookByUid(uid)),
    );
    if (priorBody != null) {
      await rebuildGeneratedSubtitleBody(
        db: _db,
        row: priorBody,
        uid: uid,
        title: title,
        author: author,
        cues: bodyCues,
        audioPaths: playableAudioPaths,
      );
    }
  }

  /// 包里的一条 cue（manifest 形态）→ 正文生成器要的 [AudioCue]（cue 命名空间 [uid]）。
  static AudioCue _audioCueFromManifest(String uid, Object? raw) {
    final Map<String, Object?> cue = _typedMap(raw);
    return AudioCue()
      ..bookKey = uid
      ..chapterHref = _stringValue(cue, 'chapterHref')
      ..sentenceIndex = _intValue(cue, 'sentenceIndex')
      ..textFragmentId = _stringValue(cue, 'textFragmentId')
      ..text = _stringValue(cue, 'cueText')
      ..startMs = _intValue(cue, 'startMs')
      ..endMs = _intValue(cue, 'endMs')
      ..audioFileIndex = _intValue(cue, 'audioFileIndex')
      ..tokenTiming = CueTokenTiming.tryParseJson(_cueTokenTimingJson(cue));
  }

  /// 撤掉一本刚生成、还没被任何 SrtBooks 行引用的正文（只撤本次新建的行；解包目录是这一行的受管文件，
  /// 删行触发器释放引用、由回收器删，BUG-5825）。失败只留痕：调用方正在把原始错误往上抛，
  /// 清理失败不能盖掉它。
  Future<void> _rollBackGeneratedBody(BookImportLanding body) async {
    try {
      await body.rollBack(_db);
    } catch (e, stack) {
      engineLog.log('SyncAssetPackageService.deleteGeneratedBody', e, stack);
    }
  }

  /// 换版的写库事务里、**第一笔写之前**调：把 [bookDir] 里不含 [keep] 文件的旧版本目录
  /// （含上次安装被杀留下的半份）以待删登记给受管文件回收器；与换行同一个事务，回滚就
  /// 一起作废，回收器删之前还会对全库路径列核对。
  ///
  /// 要和改行同一个事务：改行会让库触发器把旧文件逐个释放，目录晚一步登记的话，中间跑的一轮
  /// 回收先删掉文件、刷新目录的修改时刻，目录就被当成「释放后又被写过」作废，里面没登记的
  /// 文件（token sidecar）从此没人删。同一轮里目录先于文件由回收器保证。
  ///
  /// 本机改写同步装来的书（制作台补章入库）换掉安装目录时也用它，纪律相同。
  ///
  /// 不归账本的宿主这里什么都不做（提交前不能真删），由提交后的 [discardSupersededFiles]
  /// 就地删。
  Future<void> releaseSupersededVersions(
    Directory bookDir, {
    List<String> keep = const <String>[],
  }) async {
    for (final Directory version in await _StagedAudiobook.versionsIn(
      bookDir,
    )) {
      final PathContainment inside = PathContainment.local(version.path);
      if (keep.any((String path) => path.isNotEmpty && inside.contains(path))) {
        continue;
      }
      await discardIntoManagedReclaim(_db, version.path, isDir: true);
    }
  }

  /// 新一版写库**之后**，把行不再指着的旧文件交给回收（BUG-6374）。
  ///
  /// [previous] 是写库前读出的旧行文件、[current] 是写库后行登记的全部文件（都是
  /// [_registeredBookFiles]）。处理两类，都**严格落在本书目录 [bookDir] 里**：
  ///
  /// - 整个版本目录（[_StagedAudiobook]）里没有一个 [current] 文件的：整目录回收。上次
  ///   安装中途进程被杀留下的半份版本目录也在这里收掉；正在安装的不碰。
  /// - 其余旧文件（版本目录之前的平铺布局，或版本目录里还有别的文件在用——例如只换了
  ///   字幕）：逐个回收。
  ///
  /// 目录外的是「引用原文件」导入的用户原件或有声书制作台的产物，绝不能删。写库已经
  /// 提交，清理失败不能让这次导入报失败：逐项捕获、记日志，留一个孤儿。
  Future<void> discardSupersededFiles({
    required Directory bookDir,
    required List<String> previous,
    required List<String> current,
  }) async {
    final Set<String> keep = <String>{
      for (final String path in current)
        if (path.isNotEmpty) p.canonicalize(path),
    };
    final List<PathContainment> discardedVersions = <PathContainment>[];
    try {
      for (final Directory version in await _StagedAudiobook.versionsIn(
        bookDir,
      )) {
        final PathContainment inside = PathContainment.local(version.path);
        if (keep.any(inside.contains)) continue;
        await _discardOwned(_db, version);
        discardedVersions.add(inside);
      }
    } catch (e, stack) {
      engineLog.log(
        'SyncAssetPackageService.discardSupersededVersions',
        e,
        stack,
      );
    }
    final PathContainment book = PathContainment.local(bookDir.path);
    final Set<String> handled = <String>{};
    for (final String path in previous) {
      if (path.isEmpty) continue;
      final String key = p.canonicalize(path);
      if (keep.contains(key) || !handled.add(key)) continue;
      if (!book.contains(path)) continue;
      if (discardedVersions.any((PathContainment v) => v.contains(path))) {
        continue;
      }
      try {
        final File file = File(path);
        if (await file.exists()) await _discardOwned(_db, file);
      } catch (e, stack) {
        engineLog.log(
          'SyncAssetPackageService.discardSupersededFiles',
          e,
          stack,
        );
      }
    }
  }

  /// 本机 [bookKey] 这本 EPUB / 漫画有声书的配对行（单一身份 `bk:<bookKey>` 名下的
  /// srt 行；同一身份挂多条时取规范 uid 那条，见 [loadAudiobookIdentityRows]）。
  Future<SrtBookRow?> _pairedSrtRowFor(String bookKey) async =>
      (await loadAudiobookIdentityRows(
        _db,
        audiobookIdForBook(bookKey),
      ))?.srtBook;

  /// 只含**字幕侧**的有声书包（`kind: audioSubtitles`）：对齐文件 + 字幕 + 逐 token
  /// 时间 sidecar（有则带）+ 全部 cue，**不含音频与封面**。
  ///
  /// 用途是 client「只更新字幕」：host 上重新转录 / 重新对齐 / 换了字幕之后，client
  /// 不必为几十 KB 的字幕把几百 MB 的音频重下一遍。manifest 仍带 `audioPaths`
  /// （host 侧的音频清单），导入端只拿它的**条数**核对本机音频——cue 的
  /// `audioFileIndex` 是位置索引，音频条数不同的两份有声书之间搬 cue 会整本错位。
  ///
  /// 身份解析与 [exportAudioDatabasePackage] 相同：[bookKey] 非空且有 Audiobooks 行
  /// 走 srt-backed（cue 在 bookKey 命名空间），否则走纯 SRT（cue 在 uid 命名空间）。
  Future<File> exportAudioSubtitlePackage({
    required String srtBookUid,
    required File outputFile,
    String? bookKey,
  }) async {
    final SrtBookRow srtBook = (await _db.getSrtBookByUid(srtBookUid))!;
    final String effectiveBookKey = (bookKey != null && bookKey.isNotEmpty)
        ? bookKey
        : srtBook.bookKey;
    final AudiobookRow? audiobook = effectiveBookKey.isNotEmpty
        ? await _db.getAudiobookByBookKey(effectiveBookKey)
        : null;
    // cue 命名空间同 [exportAudioDatabasePackage]（身份的命名空间，不按「有没有
    // audiobooks 行」退回 uid）。
    final String cueKey = audiobook != null
        ? effectiveBookKey
        : await SrtBookRepository(_db).stateKeyOf(srtBookUid);
    final List<AudioCueRow> cues = await _db.getCuesForBook(cueKey);
    final _EffectiveAudio audiobookAudio = audiobook == null
        ? const _EffectiveAudio.empty()
        : await _resolveEffectiveAudio(
            audiobook.audioPathsJson,
            rootRegistry.tryResolveNullable(audiobook.audioRoot),
          );
    final _EffectiveAudio srtAudio = await _resolveEffectiveAudio(
      srtBook.audioPathsJson,
      rootRegistry.tryResolveNullable(srtBook.audioRoot),
    );

    final List<String> missingResources = <String>[];
    final Map<String, String> resourceNames = <String, String>{};
    final Map<String, String> archivePathToSource = <String, String>{};
    final Set<String> usedNames = <String>{};
    void addResource(String sourcePath, {String? name}) {
      if (resourceNames.containsKey(sourcePath)) return;
      if (!File(sourcePath).existsSync()) {
        missingResources.add(sourcePath);
        return;
      }
      final String resolved = name != null && usedNames.add(name)
          ? name
          : _uniqueFileName(File(sourcePath), usedNames);
      resourceNames[sourcePath] = resolved;
      archivePathToSource['resources/$resolved'] = sourcePath;
    }

    if (audiobook != null) {
      addResource(rootRegistry.localPathOrEmpty(audiobook.alignmentPath));
    }
    addResource(rootRegistry.localPathOrEmpty(srtBook.srtPath));
    // 逐 token 时间 sidecar 与字幕**同名不同扩展**才会被读到（`<srt>.tokens.jsonl`），
    // 所以落地名跟着字幕在包里的名字走，不能独立去重成 `1-xxx.tokens.jsonl`。
    final String? srtName =
        resourceNames[rootRegistry.localPathOrEmpty(srtBook.srtPath)];
    final String tokensSidecar = p.setExtension(
      rootRegistry.localPathOrEmpty(srtBook.srtPath),
      '.tokens.jsonl',
    );
    if (srtName != null && File(tokensSidecar).existsSync()) {
      addResource(
        tokensSidecar,
        name: p.setExtension(srtName, '.tokens.jsonl'),
      );
    }

    final String manifestJson = jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      'kind': 'audioSubtitles',
      'audiobook': audiobook != null
          ? _audiobookManifest(audiobook, audiobookAudio.paths)
          : null,
      'srtBook': _srtBookManifest(srtBook, srtAudio.paths),
      'cues': cues.map(_audioCueManifest).toList(),
      'resources': resourceNames,
      if (missingResources.isNotEmpty) 'missingResources': missingResources,
    });

    outputFile.parent.createSync(recursive: true);
    await _zipPackageInIsolate(
      outputPath: outputFile.path,
      manifestJson: manifestJson,
      archivePathToSource: archivePathToSource,
      storeResources: false,
    );
    return outputFile;
  }

  /// 导入 [exportAudioSubtitlePackage] 产出的字幕包，**原位**换掉本机这本有声书的
  /// 字幕 / 对齐文件 / cue，音频、封面、标签、阅读进度、听书断点、调轴一概不动。
  ///
  /// [bookKeyOverride] 与 [importAudioDatabasePackage] 同义：把包钉到本机这本书上
  /// （本机 bookKey 可能与 host 不同，BUG-414）。
  ///
  /// 失败一律在写盘 / 写库**之前**抛：
  /// - 本机没有这本有声书 → [AudiobookSubtitleRefreshException] `notLocal`
  ///   （只更新字幕的前提是本机已有音频，没有就该走整本下载）；
  /// - 本机音频条数与 host 不同 → `audioMismatch`（cue 的 `audioFileIndex` 是位置
  ///   索引，硬搬只会整本错位，要用户改走「重新下载有声书」）；
  /// - 包里缺字幕 / 对齐文件 → [SyncAssetPackageIncompleteException]。
  ///
  /// 写库段原子（与整包导入同纪律）：对齐文件路径、字幕路径、cue 三者要么一起换新，
  /// 要么一个都不换——cue 换了、字幕路径没换，播放端会拿新 cue 对旧字幕。
  Future<void> importAudioSubtitlePackage({
    required File packageFile,
    required Directory audioDatabaseRoot,
    String? bookKeyOverride,
  }) async {
    final String manifestJson = await _readManifestInIsolate(packageFile.path);
    final Map<String, Object?> manifest = _typedMap(jsonDecode(manifestJson));
    if (manifest['kind'] != 'audioSubtitles') {
      throw FormatException('Unexpected package kind: ${manifest['kind']}');
    }
    final Object? rawAudiobook = manifest['audiobook'];
    final Map<String, Object?> srtBook = _mapValue(manifest, 'srtBook');
    // 与整包导入同一个身份判定：只剩配对行的有声书换字幕，对齐与 cue 要换在正文书名下。
    final ({Map<String, Object?>? audiobook, String identity}) target =
        await _resolvePackageTarget(
          audiobook: rawAudiobook is Map ? _typedMap(rawAudiobook) : null,
          srtBook: srtBook,
          identityOverride: bookKeyOverride,
        );
    final Map<String, Object?>? audiobook = target.audiobook;
    final Map<String, Object?> resources = _mapValue(manifest, 'resources');
    final List<String> missingAtExport = _missingAtExport(manifest);
    List<AudioCuesCompanion> cueRows(String cueKey) =>
        _listValue(manifest, 'cues').map((Object? raw) {
          final Map<String, Object?> cue = _typedMap(raw);
          return AudioCuesCompanion.insert(
            bookKey: cueKey,
            chapterHref: _stringValue(cue, 'chapterHref'),
            sentenceIndex: _intValue(cue, 'sentenceIndex'),
            textFragmentId: _stringValue(cue, 'textFragmentId'),
            cueText: _stringValue(cue, 'cueText'),
            startMs: _intValue(cue, 'startMs'),
            endMs: _intValue(cue, 'endMs'),
            audioFileIndex: _intValue(cue, 'audioFileIndex'),
            tokenTimingJson: Value(_cueTokenTimingJson(cue)),
          );
        }).toList();

    if (audiobook == null) {
      // 纯 SRT（standalone）：身份 = uid，cue 在 uid 命名空间。
      final String uid = _stringValue(srtBook, 'uid');
      final SrtBookRow? local = await _db.getSrtBookByUid(uid);
      if (local == null) {
        throw const AudiobookSubtitleRefreshException(
          AudiobookSubtitleRefreshFailure.notLocal,
        );
      }
      await _checkSubtitleAudioCount(
        localAudioPathsJson: local.audioPathsJson,
        localAudioRoot: rootRegistry.tryResolveNullable(local.audioRoot),
        remoteCount: _stringList(srtBook, 'audioPaths').length,
      );
      final List<String> previousFiles = _registeredBookFiles(srtBook: local);
      await _StagedAudiobook.use(
        _db,
        _audioBookDir(audioDatabaseRoot, uid, 'uid'),
        (_StagedAudiobook staged) async {
          final String srtPath = _requiredResourcePath(
            staged.dir,
            resources,
            _stringValue(srtBook, 'srtPath'),
            missingAtExport,
          );
          await _extractResourcesInIsolate(
            packagePath: packageFile.path,
            targetDirPath: staged.dir.path,
            prefix: 'resources',
          );
          await _requireExtracted(staged.dir, <String>[
            srtPath,
          ], missingAtExport);
          await _db.writeLockedTransaction(() async {
            await releaseSupersededVersions(
              staged.bookDir,
              keep: _keptBySubtitleRefresh(srtBook: local),
            );
            await (_db.update(
              _db.srtBooks,
            )..where(($SrtBooksTable t) => t.id.equals(local.id))).write(
              SrtBooksCompanion(
                srtPath: Value(rootRegistry.toStored(srtPath)),
                // 换成对端这组 cue，结论也换成对端的（拍板台 pr4882b）。
                cuesNotSplitFilesJson: Value(_cuesNotSplitFilesJsonOf(srtBook)),
              ),
            );
            await _replaceCuesKeepingPosition(uid, cueRows(uid));
          });
          staged.commit();
          await discardSupersededFiles(
            bookDir: staged.bookDir,
            previous: previousFiles,
            current: _registeredBookFiles(
              srtBook: await _db.getSrtBookByUid(uid),
            ),
          );
        },
      );
      // BUG-4197：阅读器按文本相等把 cue 配回正文，换了 cue 就得按新 cue 重建正文
      // （与本机「重新导入字幕」同一个实现）；没有生成的正文（旧书）就不动。
      final EpubBookRow? body = await generatedSubtitleBodyRow(
        _db,
        uid: uid,
        bookKey: local.bookKey,
      );
      if (body != null) {
        await rebuildGeneratedSubtitleBody(
          db: _db,
          row: body,
          uid: uid,
          title: local.title,
          author: local.author,
          cues: <AudioCue>[
            for (final Object? raw in _listValue(manifest, 'cues'))
              _audioCueFromManifest(uid, raw),
          ],
          audioPaths: await resolvePlayableAudiobookAudioPaths(
            local.audioPathsJson,
            rootRegistry.tryResolveNullable(local.audioRoot),
          ),
        );
      }
      return;
    }

    final String bookKey = target.identity;
    // 本机现有的登记走唯一读口（只剩配对行的书，登记在配对行上，照样是本机的有声书）；
    // 不按「有没有 audiobooks 行」判，否则这类书「只更新字幕」一律报不在本机。
    final Audiobook? localRegistration = await AudiobookRepository(
      _db,
    ).registrationForBook(bookKey);
    final SrtBookRow? localSrt = await _pairedSrtRowFor(bookKey);
    if (localRegistration == null || localSrt == null) {
      throw const AudiobookSubtitleRefreshException(
        AudiobookSubtitleRefreshFailure.notLocal,
      );
    }
    await _checkSubtitleAudioCount(
      localAudioPathsJson: localRegistration.storedAudioPaths,
      localAudioRoot: localRegistration.audioRoot,
      remoteCount: _stringList(audiobook, 'audioPaths').length,
    );
    // 落点与整包导入同一个书目录下的新版本目录：旧字幕（无论在本书目录还是用户目录）
    // 都不改写，写库成功后行才指向新副本，本书目录里不再用的那份随后回收。
    final List<String> previousFiles = await registeredFilesOfBook(bookKey);
    await _StagedAudiobook.use(
      _db,
      _audioBookDir(audioDatabaseRoot, bookKey, 'bookKey'),
      (_StagedAudiobook staged) async {
        final Directory targetDir = staged.dir;
        final String alignmentPath = _requiredResourcePath(
          targetDir,
          resources,
          _stringValue(audiobook, 'alignmentPath'),
          missingAtExport,
        );
        final String srtPath = _requiredResourcePath(
          targetDir,
          resources,
          _stringValue(srtBook, 'srtPath'),
          missingAtExport,
        );
        await _extractResourcesInIsolate(
          packagePath: packageFile.path,
          targetDirPath: targetDir.path,
          prefix: 'resources',
        );
        await _requireExtracted(targetDir, <String>[
          alignmentPath,
          srtPath,
        ], missingAtExport);
        await _db.writeLockedTransaction(() async {
          // 只写字幕侧的列：audioRoot / audioPathsJson（用户的本机文件）原样不动。健康度是
          // 对齐质量的度量，跟着新对齐一起换。只剩配对行时先按配对行的登记补回 audiobooks
          // 行（音频照抄），再改字幕侧的列。
          await releaseSupersededVersions(
            staged.bookDir,
            keep: _keptBySubtitleRefresh(
              audiobook: await _db.getAudiobookByBookKey(bookKey),
              srtBook: localSrt,
            ),
          );
          await _db.ensureAudiobookRow(bookKey);
          await _db.patchAudiobook(
            bookKey,
            AudiobooksCompanion(
              alignmentFormat: Value(
                _stringValue(audiobook, 'alignmentFormat'),
              ),
              alignmentPath: Value(rootRegistry.toStored(alignmentPath)),
              healthKindRaw: Value(_nullableString(audiobook, 'healthKindRaw')),
              matchRatePct: Value(_nullableInt(audiobook, 'matchRatePct')),
              healthMeasuredAt: Value(
                _nullableDate(audiobook, 'healthMeasuredAt'),
              ),
              healthReason: Value(_nullableString(audiobook, 'healthReason')),
            ),
          );
          await (_db.update(
            _db.srtBooks,
          )..where(($SrtBooksTable t) => t.id.equals(localSrt.id))).write(
            SrtBooksCompanion(srtPath: Value(rootRegistry.toStored(srtPath))),
          );
          await _replaceCuesKeepingPosition(bookKey, cueRows(bookKey));
        });
        staged.commit();
        await discardSupersededFiles(
          bookDir: staged.bookDir,
          previous: previousFiles,
          current: await registeredFilesOfBook(bookKey),
        );
      },
    );
  }

  /// [sessionBookKey] 正装在播放器里就拒绝安装（[AudiobookInUseException]）。
  void _refuseWhilePlaying(String sessionBookKey) {
    if (audiobookInUse(sessionBookKey)) {
      throw AudiobookInUseException(sessionBookKey);
    }
  }

  /// 切换的最后一关，在写库事务里、第一笔写之前调：解包要几秒到几分钟，这期间用户可能
  /// 开始播这本书，也可能改了它（制作台补章节、换字幕）。两种情况都放弃这次安装。
  /// 「在不在播」在事务末尾再问一次（[_refuseWhilePlaying]）：写几万条 cue 期间用户点了
  /// 播放，会话读的还是旧行，整个事务回滚。
  Future<void> _assertReplaceable(
    String sessionBookKey,
    AudiobookExpectedContent? expected,
    Map<String, String> measured, {
    AudiobookRow? audiobook,
    required SrtBookRow? srtBook,
  }) async {
    _refuseWhilePlaying(sessionBookKey);
    if (expected == null) return;
    final String? current = srtBook == null
        ? null
        : (await audiobookContentState(
            _db,
            files: measured,
            audiobook: audiobook,
            srtBook: srtBook,
          )).revision;
    if (current != expected.revision) {
      throw AudiobookChangedException(sessionBookKey);
    }
  }

  /// 本机 [bookKey] 这本 EPUB / 漫画有声书的行此刻登记的全部文件（[_registeredBookFiles]）。
  Future<List<String>> registeredFilesOfBook(String bookKey) async =>
      _registeredBookFiles(
        audiobook: await _db.getAudiobookByBookKey(bookKey),
        srtBook: await _pairedSrtRowFor(bookKey),
      );

  /// wire 身份为 [identity] 的有声书登记的每个文件的内容身份：路径 → 身份（盘上没有的不在
  /// 里面）。增量包两头都用它：发送方报自己有什么，收端看其中哪些已经有了。
  Future<Map<String, AudiobookPackageFile>> audiobookFileDigests(
    String identity,
  ) async {
    final AudiobookIdentityRows? rows =
        await loadAudiobookIdentityRowsByWireIdentity(_db, identity);
    if (rows == null || !rows.exists) {
      return <String, AudiobookPackageFile>{};
    }
    return digestAudiobookFiles(
      _registeredBookFiles(
        audiobook: rows.audiobooksRow,
        srtBook: rows.srtBook,
      ),
    );
  }

  /// 把一份包的文件全部放进 [staged]：包里带的解出来，[reuse]（清单的 `reuse` 段）指明的从
  /// 本机 [identity] 这本书现有的文件里取。之后 [staged] 自成完整的一套，后面的核对、切换、
  /// 回收都不必知道它是不是增量包。
  ///
  /// 沿用的音频（[audioPaths] 里的）若已在某个版本目录里就硬链接，不占第二份空间：版本目录
  /// 里的文件从不原地改写（[_StagedAudiobook]）。其余一律复制——用户自己目录里的原件随时可能
  /// 被原地编辑，链接过去会跟着变。
  Future<void> _unpackVersion({
    required _StagedAudiobook staged,
    required File packageFile,
    required Object? reuse,
    required String identity,
    required List<String> audioPaths,
  }) async {
    await _extractResourcesInIsolate(
      packagePath: packageFile.path,
      targetDirPath: staged.dir.path,
      prefix: 'resources',
    );
    final Map<String, AudiobookPackageFile> wanted = _reusedFiles(reuse);
    if (wanted.isEmpty) return;
    final Map<AudiobookPackageFile, String> own =
        <AudiobookPackageFile, String>{
          for (final MapEntry<String, AudiobookPackageFile> e
              in (await audiobookFileDigests(identity)).entries)
            e.value: e.key,
        };
    final Set<String> audio = audioPaths.map(p.canonicalize).toSet();
    await staged.dir.create(recursive: true);
    for (final MapEntry<String, AudiobookPackageFile> e in wanted.entries) {
      final String? source = own[e.value];
      if (source == null) throw AudiobookReuseMissingException(identity);
      final String target = p.join(staged.dir.path, e.key);
      // 沿用的文件只放到空位上：包里又带了同名的一份就是坏包，不猜用哪份。
      if (await File(target).exists()) {
        throw FormatException('Package entry ${e.key} is also reused');
      }
      final bool linkable =
          audio.contains(p.canonicalize(target)) &&
          _StagedAudiobook.owns(staged.bookDir, source);
      if (linkable && tryCreateHardLink(source, target)) continue;
      try {
        // 原件可能在随后就回收的旧版本目录里：先落盘，断电也留得住一份。
        await copyFileToDisk(File(source), target);
      } on PathNotFoundException {
        throw AudiobookReuseMissingException(identity);
      }
    }
    carryAudiobookDigests(staged.dir, wanted);
  }

  /// 整组换 cue（整包更新 / 只更新字幕），本机听书断点按**真实时间位置**跟着换编码（BUG-3251，
  /// 与 `AudiobookRepository.saveCues` 同口径，BUG-3197）：全书毫秒按 cue 推出的
  /// 文件时长编码，换字幕不换算，多文件有声书的断点就落到别的文件 / 偏移。
  /// 须在调用方的事务里调：会话监听 cue 表提交通知，通知要晚于换算。
  Future<void> _replaceCuesKeepingPosition(
    String cueKey,
    List<AudioCuesCompanion> rows,
  ) async {
    final AudiobookRepository repo = AudiobookRepository(_db);
    final List<int> before = await repo.fileDurationsOf(cueKey);
    await _db.replaceCuesForBook(cueKey, rows);
    // 本机第一次有这本书的 cue：存着的断点（随书同步来的）已经是这一版的编码。
    if (before.isEmpty) return;
    await repo.rebaseStoredPositionForCueChange(
      positionKey: cueKey,
      oldDurationsMs: before,
      newDurationsMs: await repo.fileDurationsOf(cueKey),
    );
  }

  Future<void> _checkSubtitleAudioCount({
    required List<StoredPathElement>? localAudioPathsJson,
    required String? localAudioRoot,
    required int remoteCount,
  }) async {
    final int localCount = (await _resolveEffectiveAudio(
      localAudioPathsJson,
      localAudioRoot,
    )).paths.length;
    if (localCount != remoteCount) {
      throw AudiobookSubtitleRefreshException(
        AudiobookSubtitleRefreshFailure.audioMismatch,
        localAudioCount: localCount,
        remoteAudioCount: remoteCount,
      );
    }
  }

  /// 打包一个本地音频库：单个 .db（STORE 流式）+ manifest（displayName/enabled/子来源）。
  /// [dbFile] 是该库的本机 .db 主文件（不含 -wal/-shm，导入后由 sqlite 自建）。
  /// [contentId] 是库的内容身份（调用方已解析好就传，省得接收端再扫一遍库）；
  /// 不传时这里现算——接收端按它去重，manifest 里总要带上。
  Future<File> exportLocalAudioPackage({
    required String displayName,
    required bool enabled,
    required List<LocalAudioSourcePref> sources,
    required File dbFile,
    required File outputFile,
    String? contentId,
  }) async {
    final String dbFileName = p.basename(dbFile.path);
    final String? id = isLocalAudioContentId(contentId)
        ? contentId
        : await computeLocalAudioContentIdInBackground(dbFile.path);
    final String manifestJson = jsonEncode(<String, Object?>{
      'schemaVersion': 1,
      'kind': 'localAudio',
      'localAudio': <String, Object?>{
        'displayName': displayName,
        'enabled': enabled,
        'dbFileName': dbFileName,
        'sources': sources.map((LocalAudioSourcePref s) => s.toJson()).toList(),
        'contentId': ?id,
      },
    });
    outputFile.parent.createSync(recursive: true);
    // 发音 DB 可达几百 MB：STORE 走真流式（不整文件入内存），且 sqlite 已是二进制
    // 难压缩，deflate 只是浪费 CPU 还会整文件入内存 OOM。
    await _zipPackageInIsolate(
      outputPath: outputFile.path,
      manifestJson: manifestJson,
      archivePathToSource: <String, String>{
        'resources/$dbFileName': dbFile.path,
      },
      storeResources: true,
    );
    return outputFile;
  }

  /// 解析本地音频包：读 manifest + 把 .db 流式解压到 [stagingDir]，返回内容。
  /// 不写任何 prefs / 不推 native（注册由 AppModel 负责，保持双真相源一致 +
  /// 本机重建 path：远端 manifest 的绝对 path 在本机不存在，绝不能直接复用）。
  Future<LocalAudioPackageContents> importLocalAudioPackage({
    required File packageFile,
    required Directory stagingDir,
  }) async {
    final String manifestJson = await _readManifestInIsolate(packageFile.path);
    final Map<String, Object?> manifest = _typedMap(jsonDecode(manifestJson));
    if (manifest['kind'] != 'localAudio') {
      throw FormatException('Unexpected package kind: ${manifest['kind']}');
    }
    final Map<String, Object?> meta = _mapValue(manifest, 'localAudio');
    final String displayName = _stringValue(meta, 'displayName');
    final String dbFileName = _requireSinglePathSegment(
      _stringValue(meta, 'dbFileName'),
      'dbFileName',
    );
    final bool enabled = _nullableBool(meta, 'enabled') ?? true;
    final List<LocalAudioSourcePref> sources = _listValue(meta, 'sources').map((
      Object? raw,
    ) {
      final Map<String, Object?> m = _typedMap(raw);
      return LocalAudioSourcePref(
        name: _stringValue(m, 'name'),
        enabled: _nullableBool(m, 'enabled') ?? true,
      );
    }).toList();

    await _extractResourcesInIsolate(
      packagePath: packageFile.path,
      targetDirPath: stagingDir.path,
      prefix: 'resources',
    );
    final File dbFile = File(p.join(stagingDir.path, dbFileName));
    // manifest 的身份只当提示：旧版本的包没有，wire 上来的串也可能不合格式，
    // 这两种情况都对解出的 .db 现算，保证登记的身份与库内容一致。
    final Object? manifestId = meta['contentId'];
    final String? contentId =
        manifestId is String && isLocalAudioContentId(manifestId)
        ? manifestId
        : await computeLocalAudioContentIdInBackground(dbFile.path);
    return LocalAudioPackageContents(
      dbFile: dbFile,
      displayName: displayName,
      enabled: enabled,
      sources: sources,
      contentId: contentId,
    );
  }

  Map<String, Object?> _dictionaryManifest(DictionaryMetaRow row) {
    return <String, Object?>{
      'name': row.name,
      'formatKey': row.formatKey,
      'order': row.order,
      'type': row.type,
      'metadataJson': row.metadataJson,
      'hiddenLanguagesJson': row.hiddenLanguagesJson,
      'collapsedLanguagesJson': row.collapsedLanguagesJson,
      'expandedLanguagesJson': row.expandedLanguagesJson,
    };
  }

  /// [audioPaths] 是 [_resolveEffectiveAudio] 解出的**真实音频清单**：manifest 里的
  /// audioPaths 语义是「这个包里带了哪些音频」，导入端对它逐个做必需资源校验。
  Map<String, Object?> _audiobookManifest(
    AudiobookRow row,
    List<String> audioPaths,
  ) {
    return <String, Object?>{
      'bookKey': row.bookKey,
      'audioPaths': audioPaths,
      'alignmentFormat': row.alignmentFormat,
      // 清单里的路径一律是导出端的本机路径（与 `resources` 的键同一口径），导入端按
      // 资源名改写成自己的位置。
      'alignmentPath': rootRegistry.tryResolveNullable(row.alignmentPath),
      'healthKindRaw': row.healthKindRaw,
      'matchRatePct': row.matchRatePct,
      'healthMeasuredAt': row.healthMeasuredAt?.toIso8601String(),
      'healthReason': row.healthReason,
      // 不带 `followAudio`：正文跟随是本机的逐本播放设置（v183 起只在
      // `audiobook_playback_settings`），不随包出境；旧版包里的这个字段读到也不用。
      // wire 变更登记（PR #4803）：删的是只出境、没人读的字段——v182 读端是
      // `_nullableBool(audiobook, 'followAudio')`，缺字段写 null，而 v182 的行为只看
      // 偏好、从不读这一列，所以对旧版读端零影响。
    };
  }

  /// [audioPaths] 同 [_audiobookManifest]：已解析的真实音频清单。
  Map<String, Object?> _srtBookManifest(
    SrtBookRow row,
    List<String> audioPaths,
  ) {
    return <String, Object?>{
      'uid': row.uid,
      'title': row.title,
      'author': row.author,
      'audioPaths': audioPaths,
      'srtPath': rootRegistry.tryResolveNullable(row.srtPath),
      'coverPath': rootRegistry.tryResolveNullable(row.coverPath),
      'importedAt': row.importedAt,
      'bookKey': row.bookKey,
      // 正文书有声书的配对行（没有 audiobook 段时收端据此知道它不是独立字幕书）。
      if (bookKeyOfAudiobookId(row.audiobookId) != null) 'paired': true,
      // 拍板台 pr4882b：包里的 cue 没能分到各音频文件时探不出时长的文件名（没有就不写
      // 键）。它是这组 cue 的属性，cue 原样进包，结论跟着走。旧版读端按键取字段、不认识的
      // 键不读，零影响；旧版发来的包没有这个键 = 没记录（null），与 v187 前的存量同口径。
      if (decodeCuesNotSplitFiles(row.cuesNotSplitFilesJson)
          case final List<String> files)
        'cuesNotSplitFiles': files,
    };
  }

  /// 包里 srtBook 段带的「cue 没能分到各音频文件」文件名（[_srtBookManifest]），落成
  /// `srt_books.cues_not_split_files_json` 的值；缺键 / 坏值 = NULL。
  static String? _cuesNotSplitFilesJsonOf(Map<String, Object?> srtBook) {
    final Object? raw = srtBook['cuesNotSplitFiles'];
    if (raw is! List) return null;
    return encodeCuesNotSplitFiles(<String>[
      for (final Object? f in raw)
        if (f is String && f.isNotEmpty) f,
    ]);
  }

  Map<String, Object?> _audioCueManifest(AudioCueRow row) {
    return <String, Object?>{
      'chapterHref': row.chapterHref,
      'sentenceIndex': row.sentenceIndex,
      'textFragmentId': row.textFragmentId,
      'cueText': row.cueText,
      'startMs': row.startMs,
      'endMs': row.endMs,
      'audioFileIndex': row.audioFileIndex,
      // v160 逐 token 时间随 cue 进包（没有就不写键）：接收端不再重匹配，直接落库
      // 包里的 cue，不带过去对端就永远没有半句命中能用的时间。
      if (row.tokenTimingJson != null) 'tokenTimingJson': row.tokenTimingJson,
    };
  }
}

/// manifest 里一条 cue 的逐 token 时间（v160 起导出端写；旧包没有这个键 = null）。
/// 先过一遍 [CueTokenTiming.tryParseJson]：坏数据不落库。
String? _cueTokenTimingJson(Map<String, Object?> cue) =>
    CueTokenTiming.tryParseJson(
      _nullableString(cue, 'tokenTimingJson'),
    )?.toJson();

/// Sanitizes a logical id into a filesystem-safe directory name (replaces the
/// Windows-invalid `\ / : * ? " < > |` and control chars with `_`).
/// Filesystem-safe inputs (e.g. `ttu-42`) pass through unchanged.
String _safeDirName(String id) => safeWindowsFileName(id);

/// 有声书包的持久目录 `<audioDatabaseRoot>/<安全名>`。
///
/// [id]（bookKey / uid）来自对端 manifest 或调用方覆盖值，是外来数据。
/// [_safeDirName] 只替换分隔符与 Windows 非法字符，**不拒 `.` / `..`**：uid 写成
/// `..` 时目录落到数据根的上一级，`...` 在 Windows 上剥掉段尾点后就是数据根本身，
/// 整包会被解压进去。这里在安全化之后再要求单个路径段、拒掉只剩点与空格的名字，
/// 最后按根目录做 `isWithin`，任何一道不过都直接 [FormatException]，不改写成
/// 别的名字（目录名要与 DB 行的 bookKey / uid 对得上）。
Directory _audioBookDir(Directory root, String id, String field) {
  final String name = _requireSinglePathSegment(_safeDirName(id), field);
  if (name.replaceAll(RegExp(r'[. ]+$'), '').isEmpty) {
    throw FormatException('Invalid package $field: $id');
  }
  if (!PathContainment.local(root.path).contains(p.join(root.path, name))) {
    throw FormatException('Invalid package $field: $id');
  }
  return Directory(p.join(root.path, name));
}

/// manifest 里拿来拼落地路径的名字（词典名、音频库 db 文件名）必须是**单个路径段**。
///
/// 包来自对端，manifest 是外来数据：`../../x` 或绝对路径一旦进了 `p.join`，
/// [_extractResourcesInIsolate] 的 `isWithin` 校验是以**已被篡改的根目录**为基准的，
/// 挡不住（BUG-3748）。这里不改写成安全名而是直接拒：词典名同时是 DB 主键，
/// 改写会让资源目录与 DB 行对不上。
String _requireSinglePathSegment(String value, String field) {
  if (value.isEmpty ||
      value == '.' ||
      hasParentSegment(value) ||
      value.contains('/') ||
      value.contains(r'\') ||
      value.contains('\u0000') ||
      p.isAbsolute(value) ||
      p.windows.isAbsolute(value) ||
      p.basename(value) != value) {
    throw FormatException('Invalid package $field: $value');
  }
  return value;
}

/// 一本书要进包的全部资源文件（按路径去重）。
///
/// 音频取已解析的 [audiobookAudioPaths] / [srtAudioPaths]（见 [_resolveEffectiveAudio]，
/// 与播放端同一口径）。
List<File> _audioPackageFiles({
  required AudiobookRow? audiobook,
  required SrtBookRow srtBook,
  required List<String> audiobookAudioPaths,
  required List<String> srtAudioPaths,
}) {
  final List<String> paths = <String>[
    // 纯 SRT 无 Audiobooks 行：不含 audiobook 音频/对齐文件，仅取 SrtBook 自身资源。
    ...audiobookAudioPaths,
    if (audiobook != null)
      rootRegistry.localPathOrEmpty(audiobook.alignmentPath),
    ...srtAudioPaths,
    rootRegistry.localPathOrEmpty(srtBook.srtPath),
    if (srtBook.coverPath != null)
      rootRegistry.localPathOrEmpty(srtBook.coverPath!),
  ];
  return paths.toSet().map(File.new).toList();
}

/// 一本书**真正会播**的音频清单（[paths]）+ 旧目录模式行没有文件列表时的目录路径
/// （[missingRoot]，导出侧据此记 `manifest.missingResources`）。
class _EffectiveAudio {
  const _EffectiveAudio(this.paths, this.missingRoot);
  const _EffectiveAudio.empty() : paths = const <String>[], missingRoot = null;

  final List<String> paths;

  /// 只有 `audioRoot`、没有文件列表的旧目录模式行（[materializeLegacyAudioRoots]
  /// 落不成表：目录不在 / 没有音频）的 `audioRoot`；其余情况为 null。
  final String? missingRoot;
}

/// 与播放端同一份解析：只认存下来的 `audioPathsJson`。
///
/// 只有 [audioRoot] 的旧目录模式行由 [materializeLegacyAudioRoots] 在启动时落表，
/// 落表的清单与旧版读取时现排的逐个一致，所以内容版本（按解析出的路径签名）落表
/// 前后不变。落不成表的行（目录不在，本来也没有音频）= 没有音频，目录记为缺失资源。
/// 读的时候不再现扫目录：那个目录里加一个、删一个文件，整本书的顺序就悄悄挪位。
///
/// 顺序必须与播放端一致：cue 的 `audioFileIndex` 是位置索引，两端顺序不同就整本错位。
Future<List<String>> resolvePlayableAudiobookAudioPaths(
  List<StoredPathElement>? audioPathsJson,
  String? audioRoot,
) async => (await _resolveEffectiveAudio(audioPathsJson, audioRoot)).paths;

/// [resolvePlayableAudiobookAudioPaths] 的完整结果（多带没落成表的目录）。
Future<_EffectiveAudio> _resolveEffectiveAudio(
  List<StoredPathElement>? audioPathsJson,
  String? audioRoot,
) async {
  // 下标不变（cue 的 `audioFileIndex` 按它排）：本机解析不了的登记路径是空串，按缺失文件算。
  final List<String> declared = rootRegistry.localPathsOrEmpty(
    audioPathsJson ?? const <StoredPathElement>[],
  );
  if (declared.isNotEmpty) return _EffectiveAudio(declared, null);
  if (audioRoot == null || audioRoot.isEmpty) {
    return const _EffectiveAudio.empty();
  }
  return _EffectiveAudio(const <String>[], audioRoot);
}

String _uniqueFileName(File file, Set<String> usedNames) {
  final String basename = p.basename(file.path);
  if (usedNames.add(basename)) return basename;
  String candidate = basename;
  int index = 1;
  while (!usedNames.add(candidate)) {
    candidate = '$index-$basename';
    index++;
  }
  return candidate;
}

/// [manifest] 里的本机路径换成包内名字（[names]：路径 → 名字）；没进包的文件写成
/// `missing/<文件名>`，不会与包里别的资源重名。
Map<String, Object?> _withPackagePaths(
  Map<String, Object?> manifest,
  Map<String, String> names,
) {
  Object? label(Object? path) => path is String && path.isNotEmpty
      ? names[path] ?? 'missing/${p.basename(path)}'
      : path;
  Object? labels(Object? paths) =>
      paths is List ? <Object?>[for (final Object? e in paths) label(e)] : null;
  Object? section(Object? raw) => raw is! Map
      ? raw
      : <String, Object?>{
          for (final MapEntry<Object?, Object?> e in raw.entries)
            '${e.key}': switch (e.key) {
              'audioPaths' => labels(e.value),
              'alignmentPath' || 'srtPath' || 'coverPath' => label(e.value),
              _ => e.value,
            },
        };
  return <String, Object?>{
    for (final MapEntry<String, Object?> e in manifest.entries)
      e.key: switch (e.key) {
        'audiobook' || 'srtBook' => section(e.value),
        'resources' => <String, Object?>{
          for (final String name in names.values) name: name,
        },
        'missingResources' || 'unresolvedAudioRoots' => labels(e.value),
        _ => e.value,
      },
  };
}

/// manifest `resources` 里登记的包内文件名；没登记返回 null。
///
/// **绝不回退成 `p.basename(sourcePath)`**：包里根本没有这个文件，编出来的
/// `<targetDir>/<basename>` 是一个「看着像样但不存在」的路径（BUG-1577）。
String? _resourceName(Map<String, Object?> resources, String sourcePath) {
  final Object? name = resources[sourcePath];
  return name is String ? name : null;
}

/// 清单的 `reuse` 段：包内文件名 → 内容身份；没有这一段（整包）→ 空。对端数据，文件名必须是
/// 单个路径段。
Map<String, AudiobookPackageFile> _reusedFiles(Object? raw) {
  if (raw == null) return const <String, AudiobookPackageFile>{};
  if (raw is! Map || raw.length > kAudiobookPartialMaxFiles) {
    throw const FormatException('Invalid package field: reuse');
  }
  return <String, AudiobookPackageFile>{
    for (final MapEntry<Object?, Object?> e in raw.entries)
      _requireSinglePathSegment('${e.key}', 'reuse'):
          AudiobookPackageFile.fromJson(e.value),
  };
}

/// 解包之后、写库之前核对：[paths]（必需资源的落地路径）每一个都真的在盘上。manifest 的
/// `resources` 登记了、zip 里却没有这一条的包，走到这里才看得出来。
///
/// 只认落在 [stagingDir]（这次解包的目录）里的文件：盘上别处恰好有一个同路径的文件，不是
/// 这个包带来的。
Future<void> _requireExtracted(
  Directory stagingDir,
  List<String> paths,
  List<String> missingAtExport,
) async {
  final PathContainment staging = PathContainment.local(stagingDir.path);
  for (final String path in paths) {
    if (staging.contains(path) && await File(path).exists()) continue;
    throw SyncAssetPackageIncompleteException(
      sourcePath: path,
      missingAtExport: missingAtExport,
    );
  }
}

/// 删掉本书目录里一个归本服务所有的文件 / 目录：落在受管区域里的交给唯一的回收器
/// （BUG-5825：已登记的旧路径写库时已被触发器释放，这里不动它；没登记的以待删入账，
/// 回收器删前对全库路径列做权威核对）；宿主没把有声书目录登记成受管区域时就地删。
Future<void> _discardOwned(FushiDatabase db, FileSystemEntity entity) async {
  final bool isDir = entity is Directory;
  if (await discardIntoManagedReclaim(db, entity.path, isDir: isDir)) return;
  await entity.delete(recursive: isDir);
}

/// 一本有声书的一次安装：`<本书目录>/rev-<唯一后缀>/`。
///
/// 每一版自成一个目录，从不往已有文件上写：旧的一套在新的一套整套就绪、库提交之前
/// 一直可用（播放、导出都还指着它），也就没有「新旧混在一起」的中间态。没提交就结束的
/// 版本目录当场丢掉；进程被杀留下的由下一次安装收掉
/// （[SyncAssetPackageService.discardSupersededFiles]），或随本书目录一起删。
///
/// 行的 `audioRoot` 仍记本书目录 [bookDir]：受管文件账本据它认领整棵目录。
class _StagedAudiobook {
  _StagedAudiobook._(this.bookDir, this.dir);

  static const String _prefix = kAudiobookVersionDirPrefix;

  /// 本进程里正在安装的版本目录：清理旧版本时不碰它们。
  static final Set<String> _active = <String>{};
  static int _sequence = 0;

  final Directory bookDir;
  final Directory dir;
  bool _committed = false;

  /// 库已经指向 [dir]。
  void commit() => _committed = true;

  /// 建一个版本目录、跑 [body]；[body] 没走到 [commit] 就结束（抛错）时丢掉这个目录。
  static Future<void> use(
    FushiDatabase db,
    Directory bookDir,
    Future<void> Function(_StagedAudiobook staged) body,
  ) async {
    final String name =
        '$_prefix${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}'
        '-${(_sequence++).toRadixString(36)}';
    final _StagedAudiobook staged = _StagedAudiobook._(
      bookDir,
      Directory(p.join(bookDir.path, name)),
    );
    final String key = p.canonicalize(staged.dir.path);
    _active.add(key);
    try {
      // 目录由解包建：清单校验没过的包一个目录都不留下。
      await body(staged);
    } finally {
      if (!staged._committed) {
        try {
          if (await staged.dir.exists()) await _discardOwned(db, staged.dir);
        } catch (e, stack) {
          // 清理失败不能盖掉正在往上抛的原始错误。
          engineLog.log('SyncAssetPackageService.discardStaged', e, stack);
        }
      }
      _active.remove(key);
    }
  }

  /// [path] 是不是 [bookDir] 某个版本目录里的文件（只由安装写下、之后不改）。
  static bool owns(Directory bookDir, String path) {
    final Directory version = File(path).parent;
    return p.basename(version.path).startsWith(_prefix) &&
        p.equals(version.parent.path, bookDir.path);
  }

  /// [bookDir] 里已有的版本目录，不含正在安装的。
  static Future<List<Directory>> versionsIn(Directory bookDir) async {
    if (!await bookDir.exists()) return const <Directory>[];
    return <Directory>[
      await for (final FileSystemEntity e in bookDir.list(followLinks: false))
        if (e is Directory &&
            p.basename(e.path).startsWith(_prefix) &&
            !_active.contains(p.canonicalize(e.path)))
          e,
    ];
  }
}

/// 这组登记音频是不是同步安装落下的：每个文件都在 [audioRoot] 的某个版本目录
/// （[_StagedAudiobook]）里。行上的 `audio_root` 平时意味着「清单来自扫描用户的目录」，同步
/// 安装借它记本书目录（账本据此认领），两者靠这里分开。
bool isInstalledAudiobookAudio({
  required String? audioRoot,
  required List<String> audioPaths,
}) =>
    audioRoot != null &&
    audioRoot.isNotEmpty &&
    audioPaths.isNotEmpty &&
    audioPaths.every(
      (String path) =>
          path.isNotEmpty &&
          p.basename(p.dirname(path)).startsWith(_StagedAudiobook._prefix) &&
          p.canonicalize(p.dirname(p.dirname(path))) ==
              p.canonicalize(audioRoot),
    );

/// 字幕 [srtPath] 的逐 token 时间 sidecar（同名不同扩展，消费端只认这个名字）。
String _tokenSidecarOf(String srtPath) =>
    p.setExtension(srtPath, '.tokens.jsonl');

/// 一本书的行**登记过**的全部本机文件：音频（两行各自的 `audioPathsJson`）、对齐文件、
/// 字幕及其 token sidecar、封面、制作成品的章清单（派生名，不一定在）。解析不了的登记路径是空串，由调用方跳过。
List<String> _registeredBookFiles({
  AudiobookRow? audiobook,
  required SrtBookRow? srtBook,
}) {
  final List<String> files = <String>[];
  void addAudio(List<StoredPathElement>? stored) {
    for (final String path in rootRegistry.localPathsOrEmpty(
      stored ?? const <StoredPathElement>[],
    )) {
      files.add(path);
      if (path.isNotEmpty) files.add(audiobookChapterManifestOf(path));
    }
  }

  if (audiobook != null) {
    addAudio(audiobook.audioPathsJson);
    files.add(rootRegistry.localPathOrEmpty(audiobook.alignmentPath));
  }
  if (srtBook != null) {
    final String srtPath = rootRegistry.localPathOrEmpty(srtBook.srtPath);
    addAudio(srtBook.audioPathsJson);
    files.add(srtPath);
    if (srtPath.isNotEmpty) files.add(_tokenSidecarOf(srtPath));
    if (srtBook.coverPath != null) {
      files.add(rootRegistry.localPathOrEmpty(srtBook.coverPath!));
    }
  }
  return files;
}

/// 「只更新字幕」之后仍在用的旧文件：音频与封面。
List<String> _keptBySubtitleRefresh({
  AudiobookRow? audiobook,
  required SrtBookRow srtBook,
}) => <String>[
  for (final List<StoredPathElement>? paths in <List<StoredPathElement>?>[
    audiobook?.audioPathsJson,
    srtBook.audioPathsJson,
  ])
    ...rootRegistry.localPathsOrEmpty(paths ?? const <StoredPathElement>[]),
  if (srtBook.coverPath case final StoredPath cover)
    rootRegistry.localPathOrEmpty(cover),
];

/// 必需资源（音频 / 字幕 / 对齐文件）在 [targetDir] 下的落地路径。
/// 包里没有登记 → 抛 [SyncAssetPackageIncompleteException]（调用方必须在写 DB 前调用）。
String _requiredResourcePath(
  Directory targetDir,
  Map<String, Object?> resources,
  String sourcePath,
  List<String> missingAtExport,
) {
  final String? name = _resourceName(resources, sourcePath);
  if (name == null) {
    throw SyncAssetPackageIncompleteException(
      sourcePath: sourcePath,
      missingAtExport: missingAtExport,
    );
  }
  return _resourceTarget(targetDir, name);
}

/// 可选资源（封面）在 [targetDir] 下的落地路径；字段本身为 null 或包里没登记都
/// 返回 null——封面是装饰，缺了降级为无封面，但同样不编造路径。
String? _optionalResourcePath(
  Directory targetDir,
  Map<String, Object?> resources,
  Map<String, Object?> map,
  String key,
) {
  final String? value = _nullableString(map, key);
  if (value == null) return null;
  final String? name = _resourceName(resources, value);
  if (name == null) return null;
  return _resourceTarget(targetDir, name);
}

/// 包内资源名 [name]（对端 manifest 的 `resources`，不可信）在 [targetDir] 下的落点。导出端
/// 只写单个文件名（[_uniqueFileName]）；`../` 、绝对路径、子目录一律 [FormatException]——
/// 直接拼接的话，行就会指到（之后还会被当成本书的文件回收）目录外的任意文件。
String _resourceTarget(Directory targetDir, String name) {
  final String segment = _requireSinglePathSegment(name, 'resource name');
  if (PathContainment.local(targetDir.path).untrustedTarget(segment) == null) {
    throw FormatException('Invalid package resource name: $name');
  }
  return p.join(targetDir.path, segment);
}

/// 导出端记录的缺失资源清单（`manifest.missingResources`）。
/// 旧版本产出的包没有这个键 → 空列表：**缺键不是错误**，否则用户手上的旧包全废。
List<String> _missingAtExport(Map<String, Object?> manifest) =>
    _stringListFrom(manifest['missingResources']);

/// 导出端声明了 audioRoot 却一个音频都枚举不出来的根（`unresolvedAudioRoots`）。
/// 与 [_missingAtExport] 同样的旧包契约：缺键 → 空列表，不是错误（BUG-2551）。
List<String> _unresolvedAudioRoots(Map<String, Object?> manifest) =>
    _stringListFrom(manifest['unresolvedAudioRoots']);

List<String> _stringListFrom(Object? raw) {
  if (raw is! List) return const <String>[];
  return <String>[
    for (final Object? value in raw)
      if (value != null) value.toString(),
  ];
}

/// 一本有声书**当前登记的**音频清单（存下来的 `audioPathsJson`，顺序与播放端一致；
/// 只有 [audioRoot] 的旧目录模式行见 [resolvePlayableAudiobookAudioPaths]）。
///
/// 导出打包、host 清单的音频能力位、client sweep 的「本端到底有没有这本的音频」
/// 都必须用同一份解析，否则三处各自推导必然漂开（BUG-2551）。
Future<List<String>> resolveAudiobookAudioFiles({
  required List<StoredPathElement>? audioPathsJson,
  required String? audioRoot,
}) async => (await _resolveEffectiveAudio(audioPathsJson, audioRoot)).paths;

/// 这本有声书的音频是否**完好**：至少解析出一个音频文件，且每一个都还在磁盘上。
///
/// 「有 Audiobooks 行」不等于「有音频」：零音频行（BUG-2551 的坏包落地）与引用
/// 导入后原文件被移走的断链行，在 DB 里都长得像一本正常的有声书。同步的存在性
/// 判据必须问磁盘，不能只问表。
Future<bool> audiobookAudioIsIntact({
  required List<StoredPathElement>? audioPathsJson,
  required String? audioRoot,
}) async {
  final List<String> paths = await resolveAudiobookAudioFiles(
    audioPathsJson: audioPathsJson,
    audioRoot: audioRoot,
  );
  if (paths.isEmpty) return false;
  for (final String path in paths) {
    if (!await File(path).exists()) return false;
  }
  return true;
}

Map<String, Object?> _mapValue(Map<String, Object?> map, String key) {
  return _typedMap(map[key]);
}

List<Object?> _listValue(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is List) return value;
  throw FormatException('Expected list value for $key');
}

Map<String, Object?> _typedMap(Object? value) {
  if (value is! Map) throw const FormatException('Expected object value');
  return value.map((Object? key, Object? value) {
    if (key is! String) throw const FormatException('Expected string key');
    return MapEntry<String, Object?>(key, value);
  });
}

String _stringValue(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is String) return value;
  throw FormatException('Expected string value for $key');
}

int _intValue(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value is int) return value;
  if (value is num) return value.toInt();
  throw FormatException('Expected int value for $key');
}

List<String> _stringList(Map<String, Object?> map, String key) {
  return _listValue(map, key).map((Object? value) => value.toString()).toList();
}

String? _nullableString(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value == null) return null;
  if (value is String) return value;
  throw FormatException('Expected nullable string value for $key');
}

int? _nullableInt(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value == null) return null;
  if (value is int) return value;
  if (value is num) return value.toInt();
  throw FormatException('Expected nullable int value for $key');
}

bool? _nullableBool(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value == null) return null;
  if (value is bool) return value;
  throw FormatException('Expected nullable bool value for $key');
}

DateTime? _nullableDate(Map<String, Object?> map, String key) {
  final Object? value = map[key];
  if (value == null) return null;
  if (value is String) return DateTime.parse(value);
  throw FormatException('Expected nullable date value for $key');
}

// ── 打包辅助（跑在后台 isolate，纯文件→文件，不依赖 DB / Flutter）─────────
//
// OOM 根因修复：旧实现把整个资源文件读进内存、整个 zip 在内存里编解码，且整条
// 编解码链跑在 UI isolate。这里整体放进 runIsolateWithRoots（deflate/inflate 的 CPU 与
// 磁盘 IO 都离开 UI isolate），不再整 zip 入内存，并按包类型选择压缩策略：
//
// - 音频包用 STORE（[storeResources]=true）：走 [addFileStored]——Rust ffcCrc32
//   分块读文件算 CRC，再交给 archive 的 `ArchiveFile.stream` STORE 分支真流式拷贝
//   （writeInputStream 直接转发，不 toUint8List），单个几百 MB 的音频/封面文件不会
//   整入内存；音频/图片本就是压缩格式，deflate 也只是浪费 CPU。
// - 词典包用 deflate（[storeResources]=false）：词典 JSON 可压缩省上传体积。走
//   [addFileNativeDeflate]：原生 zlib 分块读文件压缩，内存峰值 = 压缩后体积；
//   不用 archive 的 GZIP 档（纯 Dart `Deflate`，且先整文件 `toUint8List()`）。
// - 导入走 [writeZipEntryStreaming]：STORE 分块拷贝、DEFLATE 原生 zlib 分块解压，
//   逐块落盘、无整文件入内存。

/// 把 [archivePathToSource]（zip 内路径 → 磁盘绝对路径）的每个文件写入
/// [outputPath]，并把 [manifestJson] 作为 `manifest.json` 写入。
/// [storeResources]=true 用 STORE（流式、不整文件入内存），false 用原生 zlib
/// deflate（详见上方说明）。
Future<void> _zipPackageInIsolate({
  required String outputPath,
  required String manifestJson,
  required Map<String, String> archivePathToSource,
  required bool storeResources,
}) async {
  await runIsolateWithRoots(() async {
    final ZipFileEncoder encoder = ZipFileEncoder();
    encoder.create(outputPath);
    try {
      final List<int> manifestBytes = utf8.encode(manifestJson);
      encoder.addArchiveFile(
        nativeDeflatedArchiveFile('manifest.json', manifestBytes),
      );
      for (final MapEntry<String, String> entry
          in archivePathToSource.entries) {
        final File file = File(entry.value);
        if (!file.existsSync()) continue;
        if (storeResources) {
          addFileStored(encoder, file, entry.key);
        } else {
          addFileNativeDeflate(encoder, file, entry.key);
        }
      }
      encoder.closeSync();
    } catch (_) {
      // 释放底层 OutputFileStream 句柄；旧的 writeAsBytes(flush:true) 是原子的，
      // 不留半截 zip——流式化后必须手动删掉中途失败留下的半截包，避免被当成有效包。
      encoder.closeSync();
      try {
        final File partial = File(outputPath);
        if (partial.existsSync()) partial.deleteSync();
      } catch (_) {
        // best-effort：删半截包失败不掩盖原始导出异常，rethrow 才是真错。
      }
      rethrow;
    }
  });
}

/// 只读取包内 `manifest.json`（小，进内存）。decodeBuffer 只读中央目录 + 惰性流，
/// 不解压全部条目，因此很轻。
Future<String> _readManifestInIsolate(String packagePath) async {
  return runIsolateWithRoots(() {
    final InputFileStream input = InputFileStream(packagePath);
    try {
      final Archive archive = ZipDecoder().decodeBuffer(input);
      final ArchiveFile? manifestFile = archive.findFile('manifest.json');
      if (manifestFile == null) {
        throw const FormatException('Package manifest is missing');
      }
      return utf8.decode(manifestFile.content as List<int>);
    } finally {
      input.closeSync();
    }
  });
}

/// 把 [prefix]/ 下的资源解压到 [targetDirPath]。保留 zip-slip 路径安全校验
/// （与旧 _extractArchivePrefix 等价），每个文件经 [_streamArchiveFileTo] 逐块落盘
/// （STORE 分块拷贝、DEFLATE 原生 zlib 分块解压，均不整文件入内存）。
Future<void> _extractResourcesInIsolate({
  required String packagePath,
  required String targetDirPath,
  required String prefix,
}) async {
  await runIsolateWithRoots(() {
    final InputFileStream input = InputFileStream(packagePath);
    try {
      final Archive archive = ZipDecoder().decodeBuffer(input);
      final PathContainment target = PathContainment.local(targetDirPath);
      for (final ArchiveFile file in archive.files) {
        if (!file.isFile) continue;
        final String rawName = file.name.replaceAll(r'\', '/');
        final String? relativePath = slashPathUnder(prefix, rawName);
        if (relativePath == null) continue;
        final String? targetPath = target.untrustedTarget(relativePath);
        if (targetPath == null) {
          throw FormatException('Invalid package path: ${file.name}');
        }
        File(targetPath).parent.createSync(recursive: true);
        final OutputFileStream out = OutputFileStream(targetPath);
        try {
          _streamArchiveFileTo(file, out);
        } finally {
          out.closeSync();
        }
        // 传输截断 / 坏包：条目写短了就当场失败，不让半截文件被当成就绪。
        final int written = File(targetPath).lengthSync();
        if (written != file.size) {
          throw FormatException(
            'Package entry ${file.name} is $written bytes, expected ${file.size}',
          );
        }
      }
    } finally {
      input.closeSync();
    }
  });
}

/// 把 `decodeBuffer` 出来的 [file] 流式写入 [out]，不整文件入内存。
///
/// 不能用 `ArchiveFile.decompress(out)`（对 `ZipDecoder` 解出的条目是 no-op、写出
/// 0 字节），也不能用 `writeContent(out)`（先把整条目解压进内存，正是导入侧 OOM
/// 源）。[writeZipEntryStreaming] 直接消费原始压缩窗口：STORE 分块拷贝、DEFLATE
/// 原生 zlib 分块解压（archive 自带的 `Inflate.stream` 写文件实测 1.13 MB/s）。
void _streamArchiveFileTo(ArchiveFile file, OutputFileStream out) {
  writeZipEntryStreaming(file, out);
}
