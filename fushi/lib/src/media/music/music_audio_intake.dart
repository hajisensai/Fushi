/// 纯音频改由音乐库收（用户 2026-11-06 拍板，反馈 QAondMh4M5）：视频侧的入口（视频
/// 来源扫描、视频页拖放、音频 CD 抓轨、旧版「无画面视频」存量迁移）扫到 / 收到纯音频
/// 时一律交到这里，这里**只做装配**——登记音乐来源或「仅此一次」导入，入库本身仍是
/// 音乐模块现有的那条路径（[SourceLibraryScanner] → `MusicLibraryScanner` → Rust
/// `native/fushi_music` 扫描），视频侧不另造一份音乐入库逻辑。
///
/// - 视频来源里的纯音频（[adoptVideoSourceAudio]）：按 `music_audio_roots.dart` 的规则
///   登记**常驻**音乐来源（之后增删由音乐来源自己的重扫对账）；已被音乐来源覆盖的目录
///   不重复登记；与视频同目录的音频（外挂音轨）不收。登记的来源记下归属（v145
///   `auto_owner_source_id`）：视频来源扫描完整成功后按正面证据撤掉不再成立的自动来源
///   （[ownedMusicRootsToRetire]），删视频来源时连带移除（`removeSourceLibrary`），用户
///   单独删掉的不再登记回来（`music_auto_source_dismissals`）。新发现的目录登记之前先按
///   「视频来源里发现音乐时」的设置（[MusicAdoptMode]）：默认只记成待答的询问
///   （[MusicAdoptOffers]），用户答「加入」才登记（[acceptOffers]）。
/// - 指名的几个文件（[importAudioFiles] 只收纯音频，给视频侧入口；[importMusicFiles]
///   另收 MV 视频容器，给音乐页自己的拖放 / 选文件与视频库「加入收听」）：已被音乐来源覆盖的，重扫那个来源；
///   其余逐个「仅此一次」导入（Rust 扫描器接受单文件根，只收这一个文件），不登记常驻来源。
///
/// - 网络视频来源（SFTP / WebDAV / AList）里的纯音频（[adoptRemoteVideoSourceAudio]）：同一套
///   规划规则（`p.url` 路径语义，条目与视频行同一命名空间），登记**同一台服务器上的**
///   常驻网络音乐来源（连接参数照抄视频来源、凭据复制一份到新来源名下），之后由音乐来源
///   自己的远程扫描对账。已被同一台服务器上的音乐来源覆盖的目录不重复登记——两个来源
///   重叠时同一首曲目（uid 含路径）会在两次扫描间来回换 `sourceId`、被对方软删。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/media_extensions.dart'
    show isAudioOnlyMediaPath, isMusicLibraryMediaPath;
import 'package:fushi_engine/media/music/music_audio_roots.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';
import 'package:path/path.dart' as p;

import 'package:drift/drift.dart' show Value;

import 'package:fushi/src/media/music/music_adopt_offers.dart';
import 'package:fushi/src/media/music/music_audio_intake_port.dart';
import 'package:fushi/src/media/source_library/add_local_folder_source.dart';
import 'package:fushi/src/media/source_library/source_library_removal.dart';
import 'package:fushi/src/media/source_library/sftp_stream_source.dart';
import 'package:fushi/src/media/source_library/source_library_credential_store.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';

export 'package:fushi/src/media/music/music_audio_intake_port.dart';

/// 登记一个常驻音乐来源并扫描（真 app = [addLocalFolderAsSource]，记下 owner 视频来源
/// [ownerSourceId]）。返回扫描错误摘要。
typedef MusicSourceRegistrar =
    Future<String?> Function({
      required String rootPath,
      required bool recursive,
      required int ownerSourceId,
    });

/// 在视频来源 [videoSource] 所在的服务器上登记一个常驻网络音乐来源并扫描（真 app =
/// [MusicAudioIntake] 内部：照抄连接参数、复制凭据，归属记为 [videoSource]）。[rootPath]
/// 是传输原生的来源根（SFTP 远端路径 / WebDAV·AList 地址）。返回扫描错误摘要。
typedef RemoteMusicSourceRegistrar =
    Future<String?> Function({
      required SourceLibraryRow videoSource,
      required String rootPath,
      required bool recursive,
    });

/// 「仅此一次」把一个音频文件 / 目录导入曲库（真 app = [importLocalFolderOnceAt]）。
/// 返回扫描错误摘要。
typedef MusicFileImporter =
    Future<String?> Function(String path, {bool recursive});

/// 重扫一个已有的音乐来源（真 app = [SourceLibraryScanner.scan]）。返回扫描错误摘要。
typedef MusicSourceRescanner =
    Future<String?> Function(SourceLibraryRow source);

/// 撤掉一组自动登记的音乐来源（真 app = [retireMusicSources]）。
typedef MusicSourceRetirer = Future<void> Function(Set<int> sourceIds);

/// [MusicAudioIntake.importMusicFolder] 的结果：归一化后的目录、是否已由现有来源收着
/// （只重扫、没新登记）、扫描错误摘要。
typedef MusicFolderImport = ({
  String rootPath,
  bool alreadyCovered,
  String? error,
});

class MusicAudioIntake implements MusicAudioIntakePort {
  MusicAudioIntake(
    this._db, {
    MusicSourceRegistrar? registerSource,
    MusicFileImporter? importFile,
    MusicSourceRescanner? rescanSource,
    MusicSourceRetirer? retireSources,
    RemoteMusicSourceRegistrar? registerRemoteSource,
    bool Function(String path)? fileExists,
    bool Function(String path)? dirExists,
  }) : _registerSource = registerSource,
       _registerRemoteSource = registerRemoteSource,
       _importFile = importFile,
       _rescanSource = rescanSource,
       _retireSources = retireSources,
       _fileExists = fileExists ?? ((String path) => File(path).existsSync()),
       _dirExists =
           dirExists ?? ((String path) => Directory(path).existsSync());

  /// 所有交接串行执行：视频来源扫描与启动时的存量迁移可能同时想登记同一个目录，
  /// 「查重 → 插入」不串行就会插出两条一样的音乐来源。
  static Future<void> _tail = Future<void>.value();

  static Future<T> _serial<T>(Future<T> Function() body) {
    final Future<T> run = _tail.then((_) => body());
    _tail = run.then<void>((_) {}, onError: (Object _) {});
    return run;
  }

  final FushiDatabase _db;
  final MusicSourceRegistrar? _registerSource;
  final MusicFileImporter? _importFile;
  final MusicSourceRescanner? _rescanSource;
  final MusicSourceRetirer? _retireSources;
  final RemoteMusicSourceRegistrar? _registerRemoteSource;
  final bool Function(String path) _fileExists;
  final bool Function(String path) _dirExists;

  Future<String?> _registerRemote({
    required SourceLibraryRow videoSource,
    required String rootPath,
    required bool recursive,
  }) async {
    final RemoteMusicSourceRegistrar? injected = _registerRemoteSource;
    if (injected != null) {
      return injected(
        videoSource: videoSource,
        rootPath: rootPath,
        recursive: recursive,
      );
    }
    final String root = normalizeSourceRootPath(
      rootPath,
      transport: videoSource.transport,
    );
    final List<SourceLibraryRow> existing = await _db.getMediaSourcesByKind(
      SourceLibraryKind.music.dbValue,
    );
    final int sortOrder = existing.isEmpty
        ? 0
        : existing
                  .map((SourceLibraryRow r) => r.sortOrder)
                  .reduce((int a, int b) => a > b ? a : b) +
              1;
    final int id = await _db.insertMediaSource(
      MediaSourcesCompanion(
        label: Value(
          defaultLabelFromRoot(root, transport: videoSource.transport),
        ),
        mediaKind: Value(SourceLibraryKind.music.dbValue),
        transport: Value(videoSource.transport),
        rootPath: Value(root),
        configJson: Value(videoSource.configJson),
        recursive: Value(recursive),
        autoOwnerSourceId: Value<int?>(videoSource.id),
        sortOrder: Value(sortOrder),
        createdAt: Value(DateTime.now().millisecondsSinceEpoch),
      ),
    );
    // 凭据红线不变：只活在凭据存储里，按新来源 id 另存一份（不进 configJson）。
    final SourceLibraryCredentialStore secrets = SourceLibraryCredentialStore(
      _db,
    );
    final SourceLibrarySecret secret = await secrets.readSecret(videoSource.id);
    await secrets.saveSecret(
      id,
      password: secret.password,
      privateKey: secret.privateKey,
    );
    final SourceLibraryRow? fresh = await _db.getMediaSourceById(id);
    if (fresh == null) return null;
    return _rescan(fresh);
  }

  Future<String?> _register({
    required String rootPath,
    required bool recursive,
    required int ownerSourceId,
  }) async {
    final MusicSourceRegistrar? injected = _registerSource;
    if (injected != null) {
      return injected(
        rootPath: rootPath,
        recursive: recursive,
        ownerSourceId: ownerSourceId,
      );
    }
    final AddLocalFolderResult r = await addLocalFolderAsSource(
      db: _db,
      // 音乐来源不扫书，没有有声书要转录。
      transcribeAudiobook: null,
      kind: SourceLibraryKind.music,
      path: rootPath,
      recursive: recursive,
      autoOwnerSourceId: ownerSourceId,
    );
    if (r.outcome != AddLocalFolderOutcome.added || r.sourceId == null) {
      return null;
    }
    return (await _db.getMediaSourceById(r.sourceId!))?.lastScanError;
  }

  Future<String?> _import(String path, {bool recursive = false}) async {
    final MusicFileImporter? injected = _importFile;
    if (injected != null) return injected(path, recursive: recursive);
    final SourceScanSummary? summary = await importLocalFolderOnceAt(
      db: _db,
      transcribeAudiobook: null,
      kind: SourceLibraryKind.music,
      path: path,
      recursive: recursive,
    );
    return summary?.error;
  }

  Future<String?> _rescan(SourceLibraryRow source) async {
    final MusicSourceRescanner? injected = _rescanSource;
    if (injected != null) return injected(source);
    return (await SourceLibraryScanner(
      _db,
      transcribeAudiobook: null,
    ).scan(source)).error;
  }

  Future<void> _retire(Set<int> ids) async {
    if (ids.isEmpty) return;
    final MusicSourceRetirer? injected = _retireSources;
    if (injected != null) return injected(ids);
    await retireMusicSources(database: _db, sourceIds: ids);
  }

  Future<List<SourceLibraryRow>> _localMusicSources() async =>
      <SourceLibraryRow>[
        for (final SourceLibraryRow s in await _db.getMediaSourcesByKind(
          SourceLibraryKind.music.dbValue,
        ))
          if (s.transport == 'local') s,
      ];

  /// 视频来源 [owner]（本地）扫描时扫到的纯音频 [audioPaths] 交给音乐库。
  /// [videoMediaDirs] 是本次被视频库认领的媒体所在目录（视频 / 播放列表文件的父目录、
  /// 原盘根），用来判「与视频同目录」与「往上爬的边界」；[videoFilePaths] 是其中的视频
  /// 文件本身，用来认子目录里的外挂音轨（`Show/Audio/ep01.jpn.mka`，见
  /// `music_audio_roots.dart` 规则 2b）。
  ///
  /// - 规划（[planMusicRootsForVideoSourceAudio]）：别的音乐来源（手动、别的视频来源
  ///   登记的）算覆盖；本视频来源自己登记过的不算（否则规划永远是空，也就没法对账）；
  ///   用户删掉过的（「不再登记」清单）按递归来源算覆盖。
  /// - 规划出、还没登记的根：登记并记下 owner；已登记但「含子文件夹」变了的：改了重扫。
  /// - [consent]：新发现的根要不要先问（已登记的来源怎么对账与它无关）。
  /// - [reconcile]：调用方保证这次是**完整成功**的扫描（[audioPaths] / [videoMediaDirs]
  ///   是视频根下的全貌，哪怕一个纯音频都没有）时才撤掉不再成立的自动来源
  ///   （[ownedMusicRootsToRetire]，只凭正面证据）。存量迁移只交来几个文件，不对账。
  /// - [oneShot]：owner 是「导入文件夹（仅此一次）」的临时行，扫完就删：规划出的根改为
  ///   「仅此一次」导入，不登记常驻来源（否则留下 owner 已不存在的孤儿来源）。
  @override
  Future<MusicAudioIntakeResult> adoptVideoSourceAudio({
    required MusicAdoptConsent consent,
    required SourceLibraryRow owner,
    required List<String> audioPaths,
    required Iterable<String> videoMediaDirs,
    Iterable<String> videoFilePaths = const <String>[],
    bool reconcile = false,
    bool oneShot = false,
  }) => _serial(
    () => _adopt(
      consent: consent,
      owner: owner,
      audioPaths: audioPaths,
      videoMediaDirs: videoMediaDirs.toList(),
      videoFilePaths: videoFilePaths.toList(),
      reconcile: reconcile && !oneShot,
      oneShot: oneShot,
    ),
  );

  Future<MusicAudioIntakeResult> _adopt({
    required MusicAdoptConsent consent,
    required SourceLibraryRow owner,
    required List<String> audioPaths,
    required List<String> videoMediaDirs,
    required List<String> videoFilePaths,
    required bool reconcile,
    required bool oneShot,
  }) async {
    final List<String> audio = <String>[
      for (final String a in audioPaths)
        if (isAudioOnlyMediaPath(a)) a,
    ];
    if (audio.isEmpty && !reconcile) return const MusicAudioIntakeResult();
    final List<SourceLibraryRow> music = await _localMusicSources();
    final Map<String, SourceLibraryRow> ownedByKey = <String, SourceLibraryRow>{
      for (final SourceLibraryRow s in music)
        if (s.autoOwnerSourceId == owner.id) musicTrackPathKey(s.rootPath): s,
    };
    final List<String> dismissed = oneShot
        ? const <String>[]
        : await _db.musicAutoSourceDismissalsOf(owner.id);
    final MusicAudioRootPlan plan = planMusicRootsForVideoSourceAudio(
      videoRoot: owner.rootPath,
      audioPaths: audio,
      videoMediaDirs: videoMediaDirs,
      videoFilePaths: videoFilePaths,
      musicSources: <MusicSourceRoot>[
        for (final SourceLibraryRow s in music)
          if (s.autoOwnerSourceId != owner.id)
            (rootPath: s.rootPath, recursive: s.recursive),
        for (final String d in dismissed) (rootPath: d, recursive: true),
      ],
    );
    final List<String> errors = <String>[];
    final List<PlannedMusicRoot> registered = <PlannedMusicRoot>[];
    final List<int> updated = <int>[];
    final MusicAdoptMode mode = await _modeFor(consent);
    final List<MusicAdoptOffer> offers = <MusicAdoptOffer>[];
    final List<PlannedMusicRoot> offered = <PlannedMusicRoot>[];
    for (final PlannedMusicRoot root in plan.roots) {
      final SourceLibraryRow? mine =
          ownedByKey[musicTrackPathKey(root.rootPath)];
      if (mine != null) {
        if (mine.recursive != root.recursive) {
          await _db.updateMediaSourceRecursive(mine.id, root.recursive);
          final SourceLibraryRow? fresh = await _db.getMediaSourceById(mine.id);
          if (fresh != null) {
            final String? error = await _rescan(fresh);
            if (error != null) errors.add('${root.rootPath}: $error');
          }
          updated.add(mine.id);
        }
        continue;
      }
      if (mode != MusicAdoptMode.always) {
        if (mode == MusicAdoptMode.never) continue;
        offered.add(root);
        offers.add(
          MusicAdoptOffer(
            ownerSourceId: owner.id,
            ownerLabel: owner.label,
            rootPath: root.rootPath,
            recursive: root.recursive,
            trackCount: audio
                .where((String a) => _rootHolds(root, a, p.context))
                .length,
            oneShot: oneShot,
          ),
        );
        continue;
      }
      final String? error = oneShot
          ? await _import(root.rootPath, recursive: root.recursive)
          : await _register(
              rootPath: root.rootPath,
              recursive: root.recursive,
              ownerSourceId: owner.id,
            );
      registered.add(root);
      if (error != null) errors.add('${root.rootPath}: $error');
    }
    MusicAdoptOffers.of(_db).report(owner.id, offers, complete: reconcile);
    Map<int, OwnedMusicRootRetireReason> retired =
        const <int, OwnedMusicRootRetireReason>{};
    if (reconcile) {
      // 新登记的来源也算进来：它可能覆盖了以前登记的下层来源。
      final List<SourceLibraryRow> now = await _localMusicSources();
      retired = ownedMusicRootsToRetire(
        videoRoot: owner.rootPath,
        owned: <OwnedMusicRoot>[
          for (final SourceLibraryRow s in now)
            if (s.autoOwnerSourceId == owner.id)
              (id: s.id, rootPath: s.rootPath, recursive: s.recursive),
        ],
        others: <MusicSourceRoot>[
          for (final SourceLibraryRow s in now)
            if (s.autoOwnerSourceId != owner.id)
              (rootPath: s.rootPath, recursive: s.recursive),
        ],
        videoMediaDirs: videoMediaDirs,
        dirExists: _dirExists,
      );
      await _retire(retired.keys.toSet());
    }
    return MusicAudioIntakeResult(
      registeredRoots: registered,
      offeredRoots: offered,
      retiredSourceIds: retired,
      updatedSourceIds: updated,
      skippedPaths: <String>[
        ...plan.besideVideoAudioPaths,
        ...plan.videoTrackAudioPaths,
      ],
      errors: errors,
    );
  }

  /// 网络视频来源 [videoSource] 扫描时扫到的纯音频交给音乐库。[scanRoot] / [audioPaths] /
  /// [videoMediaDirs] 都是库内命名空间的地址（SFTP 为 `sftp://…`，与视频行同一口径）。
  ///
  /// [videoFilePaths] 是其中的视频文件本身（认子目录里的外挂音轨，规则 2b，与本地同口径）。
  /// 用户删掉过的自动来源（「不再登记」清单）按递归来源算覆盖。
  ///
  /// 不对账：网络目录没有同步的「还在不在」可查，撤销自动来源只凭正面证据，网络来源
  /// 登记的自动来源只随视频来源一起移除（`removeSourceLibrary`）。
  ///
  /// [rescanCoveringSources]：已被同一台服务器上现有音乐来源覆盖的音频，顺手重扫覆盖它的
  /// 来源（每个来源一次）。视频扫描不需要（音乐来源自己的重扫会对账）；旧版存量迁移需要
  /// ——它只在文件已是在库曲目之后才删视频行，覆盖来源可能还没扫到这个文件。
  @override
  Future<MusicAudioIntakeResult> adoptRemoteVideoSourceAudio({
    required MusicAdoptConsent consent,
    required SourceLibraryRow videoSource,
    required String scanRoot,
    required List<String> audioPaths,
    required Iterable<String> videoMediaDirs,
    Iterable<String> videoFilePaths = const <String>[],
    bool rescanCoveringSources = false,
  }) => _serial(
    () => _adoptRemote(
      consent: consent,
      videoSource: videoSource,
      scanRoot: scanRoot,
      audioPaths: audioPaths,
      videoMediaDirs: videoMediaDirs.toList(),
      videoFilePaths: videoFilePaths.toList(),
      rescanCoveringSources: rescanCoveringSources,
    ),
  );

  Future<MusicAudioIntakeResult> _adoptRemote({
    required MusicAdoptConsent consent,
    required SourceLibraryRow videoSource,
    required String scanRoot,
    required List<String> audioPaths,
    required List<String> videoMediaDirs,
    required List<String> videoFilePaths,
    required bool rescanCoveringSources,
  }) async {
    final List<String> audio = <String>[
      for (final String a in audioPaths)
        if (isAudioOnlyMediaPath(a)) a,
    ];
    if (audio.isEmpty) return const MusicAudioIntakeResult();
    final Map<String, Object?> cfg = decodeSourceConfig(videoSource.configJson);
    final String? sftpRoot = videoSource.transport == 'sftp'
        ? sftpSourceUrlRootForConfig(cfg)
        : null;
    String namespaced(String nativeRoot) =>
        sftpRoot == null ? nativeRoot : sftpSourceUrlOf(nativeRoot, sftpRoot);
    String native(String namespacedRoot) => sftpRoot == null
        ? namespacedRoot
        : (sftpRemotePathOf(namespacedRoot, sftpRoot) ?? namespacedRoot);
    final List<SourceLibraryRow> sameServerSources = <SourceLibraryRow>[
      for (final SourceLibraryRow s in await _db.getMediaSourcesByKind(
        SourceLibraryKind.music.dbValue,
      ))
        if (s.transport == videoSource.transport &&
            sameRemoteServer(decodeSourceConfig(s.configJson), cfg))
          s,
    ];
    final List<MusicSourceRoot> sameServer = <MusicSourceRoot>[
      for (final SourceLibraryRow s in sameServerSources)
        (rootPath: namespaced(s.rootPath), recursive: s.recursive),
      for (final String d in await _db.musicAutoSourceDismissalsOf(
        videoSource.id,
      ))
        (rootPath: namespaced(d), recursive: true),
    ];
    final MusicAudioRootPlan plan = planMusicRootsForVideoSourceAudio(
      videoRoot: scanRoot,
      audioPaths: audio,
      videoMediaDirs: videoMediaDirs,
      videoFilePaths: videoFilePaths,
      musicSources: sameServer,
      context: p.url,
    );
    final List<String> errors = <String>[];
    final MusicAdoptMode mode = await _modeFor(consent);
    if (mode == MusicAdoptMode.ask) {
      MusicAdoptOffers.of(_db).report(
        videoSource.id,
        <MusicAdoptOffer>[
          for (final PlannedMusicRoot root in plan.roots)
            MusicAdoptOffer(
              ownerSourceId: videoSource.id,
              ownerLabel: videoSource.label,
              rootPath: native(root.rootPath),
              recursive: root.recursive,
              trackCount: audio
                  .where((String a) => _rootHolds(root, a, p.url))
                  .length,
              remote: true,
            ),
        ],
        // 网络目录可能没列全，「这次没看到」不算证据。
        complete: false,
      );
    }
    final List<PlannedMusicRoot> toRegister = mode == MusicAdoptMode.always
        ? plan.roots
        : const <PlannedMusicRoot>[];
    for (final PlannedMusicRoot root in toRegister) {
      final String? error = await _registerRemote(
        videoSource: videoSource,
        rootPath: native(root.rootPath),
        recursive: root.recursive,
      );
      if (error != null) errors.add('${root.rootPath}: $error');
    }
    final Map<int, SourceLibraryRow> toRescan = <int, SourceLibraryRow>{};
    if (rescanCoveringSources) {
      for (final String path in plan.coveredAudioPaths) {
        final String dir = p.url.dirname(path);
        for (final SourceLibraryRow s in sameServerSources) {
          final String root = namespaced(s.rootPath);
          if (p.url.equals(root, dir) ||
              (s.recursive && p.url.isWithin(root, dir))) {
            toRescan[s.id] = s;
            break;
          }
        }
      }
    }
    for (final SourceLibraryRow s in toRescan.values) {
      final String? error = await _rescan(s);
      if (error != null) errors.add('${s.rootPath}: $error');
    }
    return MusicAudioIntakeResult(
      registeredRoots: toRegister,
      offeredRoots: mode == MusicAdoptMode.ask
          ? plan.roots
          : const <PlannedMusicRoot>[],
      rescannedSourceIds: toRescan.keys.toList(),
      skippedPaths: <String>[
        ...plan.besideVideoAudioPaths,
        ...plan.videoTrackAudioPaths,
      ],
      errors: errors,
    );
  }

  Future<MusicAdoptMode> _modeFor(MusicAdoptConsent consent) async =>
      switch (consent) {
        MusicAdoptConsent.given => MusicAdoptMode.always,
        MusicAdoptConsent.byPreference => await MusicAdoptMode.read(_db),
      };

  static bool _rootHolds(PlannedMusicRoot root, String path, p.Context ctx) {
    final String dir = ctx.dirname(path);
    return ctx.equals(root.rootPath, dir) ||
        (root.recursive && ctx.isWithin(root.rootPath, dir));
  }

  /// 用户答应把 [offers] 收进音乐库：登记常驻来源并扫描（一次性导入来的则一次性导入）。
  /// 问和答之间视频来源可能已经删了、目录可能已经由别的路径登记了：前者不收，后者不重复
  /// 登记。返回扫描错误摘要。
  Future<List<String>> acceptOffers(List<MusicAdoptOffer> offers) =>
      _serial(() async {
        final List<String> errors = <String>[];
        for (final MusicAdoptOffer o in offers) {
          final String? error = await _accept(o);
          if (error != null) errors.add('${o.rootPath}: $error');
          MusicAdoptOffers.of(_db).settle(<MusicAdoptOffer>[o]);
        }
        return errors;
      });

  Future<String?> _accept(MusicAdoptOffer o) async {
    if (o.oneShot) return _import(o.rootPath, recursive: o.recursive);
    final SourceLibraryRow? owner = await _db.getMediaSourceById(
      o.ownerSourceId,
    );
    if (owner == null) return null;
    if (!o.remote) {
      return _register(
        rootPath: o.rootPath,
        recursive: o.recursive,
        ownerSourceId: owner.id,
      );
    }
    final Map<String, Object?> cfg = decodeSourceConfig(owner.configJson);
    final String root = normalizeSourceRootPath(
      o.rootPath,
      transport: owner.transport,
    );
    final bool registered =
        (await _db.getMediaSourcesByKind(SourceLibraryKind.music.dbValue)).any(
          (SourceLibraryRow s) =>
              s.transport == owner.transport &&
              s.rootPath == root &&
              sameRemoteServer(decodeSourceConfig(s.configJson), cfg),
        );
    if (registered) return null;
    return _registerRemote(
      videoSource: owner,
      rootPath: o.rootPath,
      recursive: o.recursive,
    );
  }

  /// 用户不要 [offers]。[remember] = 这是「以后都不加入」：选择记在偏好里，不逐个写
  /// 「不再登记」——之后在设置里改回来，这些目录还能收。
  Future<void> declineOffers(
    List<MusicAdoptOffer> offers, {
    required bool remember,
  }) => _serial(() async {
    if (!remember) {
      for (final MusicAdoptOffer o in offers) {
        // 一次性导入的临时来源行已经删掉，没有可挂的归属。
        final SourceLibraryRow? owner = o.oneShot
            ? null
            : await _db.getMediaSourceById(o.ownerSourceId);
        if (owner == null) continue;
        // 与来源行同一种写法：手动添加同一目录时按它解除（claimLocalSourceRootAsManual）。
        await _db.addMusicAutoSourceDismissal(
          owner.id,
          normalizeSourceRootPath(o.rootPath, transport: owner.transport),
        );
      }
    }
    MusicAdoptOffers.of(_db).settle(offers);
  });

  /// 指名的几个纯音频文件（视频页拖入、旧版存量迁移）收进曲库。
  ///
  /// 已被本地音乐来源覆盖（根 = 所在目录，或递归来源包含它）的，重扫覆盖它的来源——
  /// 文件可能是来源上次扫描之后才放进去的；同一个来源只扫一次。其余逐个「仅此一次」
  /// 导入。不是本地纯音频 / 文件不存在的，原样放进 [MusicAudioIntakeResult.skippedPaths]。
  @override
  Future<MusicAudioIntakeResult> importAudioFiles(Iterable<String> paths) =>
      _serial(
        () => _importFiles(paths.toList(), accepts: isAudioOnlyMediaPath),
      );

  /// 音乐页自己的入口（拖进音乐页、「添加音频文件」）收的曲目文件：纯音频 + MV 视频
  /// 容器（[isMusicLibraryMediaPath]，与音乐来源扫描同口径，拍板台 left3568）。其余规则
  /// 与 [importAudioFiles] 相同。视频库「加入收听」（拍板台 oo_8_5z6Aw）也走这里：用户明确
  /// 要把视频当 MV 收进曲库，与音乐页入口同口径。
  @override
  Future<MusicAudioIntakeResult> importMusicFiles(Iterable<String> paths) =>
      _serial(
        () => _importFiles(paths.toList(), accepts: isMusicLibraryMediaPath),
      );

  /// 覆盖目录 [dir] 的本地音乐来源：根 = [dir]，或递归来源包含它；有好几个时取根最深的
  /// （扫描范围最小）。
  static SourceLibraryRow? _coveringSource(
    List<SourceLibraryRow> sources,
    String dir,
  ) {
    SourceLibraryRow? best;
    for (final SourceLibraryRow s in sources) {
      if (!p.equals(s.rootPath, dir) &&
          !(s.recursive && p.isWithin(s.rootPath, dir))) {
        continue;
      }
      if (best == null || p.isWithin(best.rootPath, s.rootPath)) best = s;
    }
    return best;
  }

  /// 用户在音乐页指名的一个目录收进曲库，返回时目录里现有的文件都已扫过：没登记过的
  /// 登记成常驻来源并扫描；同根来源已在的重扫那个来源（上次扫描之后放进去的文件要进库）。
  ///
  /// [reuseCovering]：目录已在某个递归来源之内时重扫那个来源，不为子目录另建嵌套来源
  /// （两个来源重叠时同一首曲目会在两次扫描间来回换 `sourceId`）。只要「目录里的曲目在
  /// 库」的入口（按目录生成歌单）用；用户明确要添加来源时为 false。
  ///
  /// [locked]：见 [addLocalFolderAsSource]；锁挂在来源行上，所以上锁时恒按目录登记。
  Future<MusicFolderImport> importMusicFolder(
    String path, {
    bool locked = false,
    bool reuseCovering = false,
  }) => _serial(() async {
    if (reuseCovering && !locked) {
      final String root = normalizeSourceRootPath(path, transport: 'local');
      final SourceLibraryRow? cover = _coveringSource(
        await _localMusicSources(),
        root,
      );
      if (cover != null && !p.equals(cover.rootPath, root)) {
        return (
          rootPath: root,
          alreadyCovered: true,
          error: await _rescan(cover),
        );
      }
    }
    final AddLocalFolderResult added = await addLocalFolderAsSource(
      db: _db,
      // 音乐来源不扫书，没有有声书要转录。
      transcribeAudiobook: null,
      kind: SourceLibraryKind.music,
      path: path,
      locked: locked,
    );
    final bool duplicate = added.outcome == AddLocalFolderOutcome.duplicate;
    final SourceLibraryRow? row = await _db.getMediaSourceById(added.sourceId!);
    return (
      rootPath: added.rootPath,
      alreadyCovered: duplicate,
      error: row == null
          ? null
          : duplicate
          ? await _rescan(row)
          : row.lastScanError,
    );
  });

  Future<MusicAudioIntakeResult> _importFiles(
    List<String> paths, {
    required bool Function(String path) accepts,
  }) async {
    final List<SourceLibraryRow> sources = await _localMusicSources();
    final Map<int, SourceLibraryRow> toRescan = <int, SourceLibraryRow>{};
    final List<String> toImport = <String>[];
    final List<String> skipped = <String>[];
    for (final String path in paths) {
      if (!accepts(path) || !p.isAbsolute(path) || !_fileExists(path)) {
        skipped.add(path);
        continue;
      }
      final SourceLibraryRow? cover = _coveringSource(sources, p.dirname(path));
      if (cover != null) {
        toRescan[cover.id] = cover;
      } else {
        toImport.add(path);
      }
    }
    final List<String> errors = <String>[];
    for (final SourceLibraryRow s in toRescan.values) {
      final String? error = await _rescan(s);
      if (error != null) errors.add('${s.rootPath}: $error');
    }
    for (final String path in toImport) {
      final String? error = await _import(path);
      if (error != null) errors.add('$path: $error');
    }
    return MusicAudioIntakeResult(
      importedFiles: toImport,
      rescannedSourceIds: toRescan.keys.toList(),
      skippedPaths: skipped,
      errors: errors,
    );
  }
}

/// 两个网络来源的连接参数指向同一台服务器、同一个账号（AList 看站点根，其余看主机 /
/// 端口）：它们的条目地址同一命名空间，目录覆盖判断才有意义。
bool sameRemoteServer(Map<String, Object?> a, Map<String, Object?> b) {
  final SourceConfig ca = SourceConfig(a);
  final SourceConfig cb = SourceConfig(b);
  String str(SourceConfig m, String k) =>
      (m.string(k) ?? '').trim().toLowerCase();
  return str(ca, 'host') == str(cb, 'host') &&
      ca.integer('port') == cb.integer('port') &&
      str(ca, 'baseUrl') == str(cb, 'baseUrl') &&
      (ca.string('username') ?? '') == (cb.string('username') ?? '');
}
