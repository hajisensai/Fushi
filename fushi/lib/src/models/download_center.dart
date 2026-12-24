/// 下载中心里**每个平台都要**的那一半：下载根（在线漫画、音乐插件、发现页「下载到本机」都要
/// 落点）、受管视频来源、交互式查字幕的来源、按刮削资料整理文件名。
///
/// 任务流水线、内置引擎、订阅、借出引擎是商店受限能力，在它的子类 `DownloadCenterHost`
/// （`src/restricted/full/downloads_install.dart` 装进来）；没有它的构建里就用本类，管线恒为 null。
library;

import 'dart:async';
import 'dart:io';

import 'package:fushi/src/media/manga/library/online_manga_reshelf.dart';
import 'package:fushi/src/media/video/download/video_download_target_source.dart';
import 'package:fushi/src/media/video/subtitle/configured_subtitle_providers.dart';
import 'package:fushi/src/models/app_updates_host.dart';
import 'package:fushi/src/models/discovery_host.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/startup/database_session.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/download_layout.dart';
import 'package:fushi/src/storage/download_root_migrator.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/media/video/library/video_download_job_records.dart';
import 'package:fushi_engine/media/video/organize/video_filename_organize_service.dart';
import 'package:fushi_engine/media/video/subtitle/embedded_reference_subtitle_sync.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_backfill.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_provider.dart';
import 'package:fushi_engine/media/video/subtitle/video_subtitle_registry.dart';
import 'package:fushi_engine/storage/download_save_root.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

/// [DownloadCenter] 对宿主（AppModel）的最小接口：每次用到时现读当前这一代的连接、
/// 偏好仓库与库会话（不在构造时绑定某一代）。
abstract interface class DownloadCenterContext {
  /// 当前这一代的连接。
  FushiDatabase get database;

  /// 当前这一代的偏好仓库。
  PreferencesRepository get prefsRepo;

  /// 当前开着的库会话；没有开着的（换库窗口 / 未初始化）为 null。
  DatabaseSession? get currentDatabaseSession;

  /// 当前开着的库会话；没有就抛（下载中心只在库开着时启动）。
  DatabaseSession requireDatabaseSession();

  /// 功能模块开关（「浏览」= 下载中心的模块门）。
  ModuleVisibility get moduleVisibility;

  /// 数据库目录（下载根换根日志落在它旁边）。
  Directory get databaseDirectory;

  /// app 数据目录（手动添加的 .torrent 元数据落在它下面）。
  Directory get appDirectory;

  /// 当前界面语言（下载导入后刮削的资料语言默认跟随它）。
  Locale get appLocale;

  /// 下载发现链路共用的 HTTP client 工厂（全应用同一个代理出口）。
  Future<http.Client> createDownloadHttpClient();

  /// 自动下载路径共用的字幕对齐钩子。
  AutomaticSubtitleAligner get alignDownloadedSubtitle;

  /// 更新提醒域（下载管线把「下好了」投进更新中心）。
  AppUpdatesHost get appUpdates;

  /// 发现域（它的导入执行器接手手动添加的非视频内容、「只下载」的有声书按域入库）。
  DiscoveryHost get discoveryHost;

  /// 有声书「转录后入库」队列（下载管线起来时从断点续跑）。
  AudiobookTranscribeImportQueue get audiobookTranscribeImportQueue;

  /// 下载发布里随附的 CD / OST 交给 [db] 这一代的音乐库（下载入库不走来源扫描）。
  ///
  /// 这两条交接由宿主给：音乐入库 / 来源扫描在 `media/` 层，它们的 import 闭包连到
  /// AppModel（`import_cycle_guard_test` 要求 `models/` 下的文件闭包不碰 AppModel）。
  DownloadReleaseAudioHandOff releaseAudioHandOffFor(FushiDatabase db);

  /// 补搬走的外挂件里，早先被误收成「歌」的整片外挂音轨：重扫 [db] 这一代里所在的音乐来源。
  DownloadReleaseCompanionsRelocated releaseCompanionsRelocatedFor(
    FushiDatabase db,
  );
}

/// 见库文档。进程级；依赖经 [DownloadCenterContext]（AppModel 实现）现取，状态变化经本类自己的
/// 通知发出。
class DownloadCenter extends ChangeNotifier {
  DownloadCenter(this.context);

  @protected
  final DownloadCenterContext context;

  /// 当前这一代的偏好仓库（每次现读）。
  PreferencesRepository get _prefs => context.prefsRepo;

  /// 在跑的下载管线；没有下载中心（或还没起来）为 null。
  VideoDownloadJobController? get videoDownloadPipelineService => null;

  /// 下载管线那套字幕来源；管线没起来为 null。
  VideoSubtitleRegistry? get videoSubtitleRegistry => null;

  /// 刮削后 / 控制通道补字幕用的服务；下载管线没起来为 null。
  VideoSubtitleBackfillService? get videoSubtitleBackfillService => null;

  /// 「整理文件名」向下载引擎核对做种的端口；没有下载中心为 null。
  @protected
  VideoFilenameTorrentPort Function()? get videoFilenameTorrentPort => null;

  /// 启动下载中心（模块门在实现里判）。没有下载中心时什么也不做。
  Future<void> ensureDownloadCenterRunning() async {}

  /// 库会话换代（不是第一代）时调用。
  void startDataGeneration() {}

  /// 网络代理设置变了：下发给引擎。
  void applyEmbeddedTorrentProxy() {}

  /// 数据根搬走之前停下引擎、放掉文件句柄。
  Future<void> releaseEmbeddedTorrentForDataRootMove() async {}

  /// 外部来源、凭据、字幕语言或网络代理变化后调用：作废按现配置建的一切。
  Future<void> reloadVideoDownloadPipelineRuntime() async =>
      disposeOnDemandSubtitleRegistry();

  // 交互式查字幕（字幕工作台 / 浏览器扩展桥）按需建的字幕来源 registry（下载管线
  // 没起时才有值）。
  VideoSubtitleRegistry? _onDemandSubtitleRegistry;

  /// 交互式查字幕用的字幕来源 registry：视频的字幕工作台（单集 / 合集）与浏览器
  /// 扩展的查字幕桥共用这一个入口。
  ///
  /// 优先复用下载管线那一套（同一批 provider 实例、同一份 AJATT 目录缓存）。但
  /// 管线只在**浏览（下载）模块开着**、且 `startDownloadCenter` 跑完前面的
  /// 旧任务迁移 / torrent 会话恢复之后才启动，而「给一个视频找字幕」跟下不下载种子
  /// 毫无关系。BUG-3000：字幕工作台曾直接读 [videoSubtitleRegistry]，管线没起来
  /// （模块关着 / 启动途中 / 启动抛错）时拿到 null，合集页就报「请先填写 Jimaku
  /// API key」、单集页静默显示「找不到字幕」——哪怕输入框里的 key 好好的。所以管线
  /// 不在时按同一份工厂现建一套，缓存复用；配置变更由
  /// [reloadVideoDownloadPipelineRuntime] 统一作废。
  ///
  /// 返回 null = 一个来源都没配（全部关闭 / 缺 key）。
  Future<VideoSubtitleRegistry?> subtitleSearchRegistry() async {
    final VideoSubtitleRegistry? pipeline = videoSubtitleRegistry;
    if (pipeline != null) {
      // 管线起来了就不再留第二套（多一套 = 多一份 http client + 多一份 9 MB 目录）。
      disposeOnDemandSubtitleRegistry();
      return pipeline.providers.isEmpty ? null : pipeline;
    }
    final VideoSubtitleRegistry? cached = _onDemandSubtitleRegistry;
    if (cached != null) return cached;
    final List<VideoSubtitleProvider> providers =
        await createConfiguredVideoSubtitleProviders(
          prefs: _prefs,
          httpClientFactory: context.createDownloadHttpClient,
          supportRootProvider: AppPaths.supportRootDirectory,
        );
    if (providers.isEmpty) return null;
    return _onDemandSubtitleRegistry = VideoSubtitleRegistry(providers);
  }

  /// 作废按需建的那套（配置变了 / 管线那套起来了 / 宿主释放）。
  @protected
  void disposeOnDemandSubtitleRegistry() {
    _onDemandSubtitleRegistry?.close();
    _onDemandSubtitleRegistry = null;
  }

  /// 每系列字幕语言记忆（`jimaku_pref_langs`）按键查；空串 / 没记过 → null。
  ///
  /// 键的两个来源必须同源：刮削后补字幕用合集行的名字，下载管线用
  /// `VideoDownloadSubtitleLanguageQuery.seriesKey`（= 导入阶段将要落库的合集名）。
  String? seriesSubtitleLanguage(String seriesKey) {
    final String code =
        _prefs.jimakuPreferredLanguages[seriesKey]?.trim() ?? '';
    return code.isEmpty ? null : code;
  }

  /// 内置下载根集合：活动根 = 用户配置目录（未配置或不可用时 = 默认根），历史根让改过目录的
  /// 旧任务仍然可见（TODO-1961）。null = 本会话还没定下来。
  @protected
  DownloadSaveRoots? activeSaveRoots;

  /// 默认下载根 `<documents>/anime_downloads/content`（设置页展示与「恢复默认」用）。
  String? _downloadDefaultSaveRoot;

  /// 启动时用户配置的下载目录不可用（不存在且建不出/写不进）时记下原因与路径，
  /// 设置页据此显示警告。**不静默**：回退默认根这件事必须让用户看见。
  DownloadSaveRootIssue? _downloadSaveRootIssue;
  String? _downloadSaveRootRejectedPath;

  /// 记下「配置的下载目录用不了、已回退默认根」。
  @protected
  void rejectConfiguredDownloadSaveRoot(
    DownloadSaveRootIssue issue,
    String path,
  ) {
    _downloadSaveRootIssue = issue;
    _downloadSaveRootRejectedPath = path;
  }

  /// 活动下载根换了（已提交）：引擎会话在跑就让它就地换根。
  @protected
  void onActiveDownloadSaveRootChanged(String active) {}

  /// 默认下载根（未解析完成前为空串）。
  String get downloadDefaultSaveRoot => _downloadDefaultSaveRoot ?? '';

  /// 解析并记下默认下载根 `<documents>/anime_downloads/content`。幂等。
  ///
  /// 与下载中心（`startDownloadCenter`）解耦：那条服务只在「浏览」模块启用时
  /// 才起（iOS 上恒不可用），而 iOS 照样能从用户自配服务器「下载到本机」，
  /// 落点不能依赖它有没有跑过。
  @protected
  Future<String> resolveDownloadDefaultSaveRoot() async {
    final String? known = _downloadDefaultSaveRoot;
    if (known != null) return known;
    return _downloadDefaultSaveRoot = await DownloadRoot.defaultRoot();
  }

  /// 本会话已经探测过可用性的配置下载根（[_effectiveDownloadSaveRoot] 只探一次）。
  String? _downloadSaveRootProbed;

  /// 当前生效的下载根：用户配置的目录（可用时）→ 默认根。
  ///
  /// 配置目录不可用（拔掉的 SD 卡 / 外置盘）时回退默认根并记下原因，设置页显示
  /// 警告——与下载中心启动时的判据同一个（[checkDownloadSaveRoot]），但不依赖下载
  /// 中心起没起：在线漫画、音乐插件、发现页下载在 iOS / 「浏览」关闭时也要落盘。
  Future<String> _effectiveDownloadSaveRoot() async {
    final String? active = activeSaveRoots?.active;
    if (active != null && active.isNotEmpty) return active;
    final String configured = _prefs.downloadSaveRoot.trim();
    if (configured.isEmpty) return resolveDownloadDefaultSaveRoot();
    if (_downloadSaveRootProbed != configured) {
      final DownloadSaveRootIssue? issue = await checkDownloadSaveRoot(
        configured,
      );
      _downloadSaveRootProbed = configured;
      if (issue != null) {
        _downloadSaveRootIssue = issue;
        _downloadSaveRootRejectedPath = configured;
        notifyListeners();
      }
    }
    if (_downloadSaveRootRejectedPath == configured) {
      return resolveDownloadDefaultSaveRoot();
    }
    return configured;
  }

  /// 当前下载布局：生效根 + 历史根（默认根与改目录前用过的根）。
  ///
  /// 所有下载域的落点都从这里派生（[DownloadRoot.install] 装的就是它）。
  Future<DownloadLayout> currentDownloadLayout() async {
    final String root = await _effectiveDownloadSaveRoot();
    final String defaultRoot = await resolveDownloadDefaultSaveRoot();
    final List<String> history = decodeSaveRootHistory(
      _prefs.downloadSaveRootHistory,
    );
    return DownloadLayout(
      root: root,
      legacyRoots: <String>[defaultRoot, ...history],
    );
  }

  /// 当前生效的下载根（新任务落点）。未解析完成时回退到已保存的配置值/空串。
  String get downloadSaveRoot =>
      activeSaveRoots?.active ??
      (_prefs.downloadSaveRoot.trim().isNotEmpty
          ? _prefs.downloadSaveRoot.trim()
          : downloadDefaultSaveRoot);

  /// 启动时配置目录不可用而回退默认根的原因（null = 没发生过回退）。
  DownloadSaveRootIssue? get downloadSaveRootIssue => _downloadSaveRootIssue;

  /// 被拒绝的配置目录（配合 [downloadSaveRootIssue] 提示用户具体是哪个目录）。
  String? get downloadSaveRootRejectedPath => _downloadSaveRootRejectedPath;

  /// TODO-1961：改下载目录。校验通过才落盘，**只影响之后新增的任务**——旧根进历史
  /// 根列表（下载页仍认得旧任务），已在跑的种子不动（不 move_storage）。
  /// 返回 null = 成功；非 null = 目录不可用的原因，调用方必须反馈给用户。
  Future<DownloadSaveRootIssue?> setDownloadSaveRoot(String newRoot) async {
    final String trimmed = newRoot.trim();
    if (trimmed.isEmpty) return DownloadSaveRootIssue.notAbsolute;
    final DownloadSaveRootIssue? issue = await checkDownloadSaveRoot(trimmed);
    if (issue != null) return issue;
    await _applyDownloadSaveRoot(trimmed, contentMoved: false);
    return null;
  }

  /// 恢复默认下载根（清空配置 key）。旧根同样降级为历史根，不丢任务。
  Future<void> resetDownloadSaveRoot() =>
      _applyDownloadSaveRoot('', contentMoved: false);

  /// 旧下载根里有没有可以搬的已下载内容（在线漫画 / 音乐插件曲目）。设置页据此
  /// 决定改目录时要不要问「把已下载的内容一起搬过去吗」。
  Future<bool> downloadRootHasMovableContent() async => _downloadRootMigrator()
      .hasMovableContent(await _effectiveDownloadSaveRoot());

  DownloadRootMigrator _downloadRootMigrator() => DownloadRootMigrator(
    database: context.database,
    journal: File(
      AppStorageArea.downloadRootMoveJournal.pathUnder(
        context.databaseDirectory.path,
      ),
    ),
  );

  /// 设置页的改下载根入口：[newRoot] 空串 = 恢复默认根。
  ///
  /// [moveContent]=true 时先把旧根里可搬的域（[kMigratableDownloadDomains]）落到新根，
  /// 落好后由迁移器在删旧目录**之前**提交新下载根（[_commitDownloadSaveRoot]，库里的行不动，
  /// 提交后按新根解析）；落文件或提交失败旧根原样生效、返回原因（不静默）。不搬时这些域
  /// 留在旧根，库里归下载根的行与新下载根在一个事务里提交（行按旧位置重新判根）。
  /// torrent 与发现页下载从不搬（见 [kMigratableDownloadDomains]）。[busyReason] 由
  /// 调用方给出（还有在写这些目录的下载任务时非空），非空则拒绝搬移。
  Future<({DownloadSaveRootIssue? issue, DownloadRootMoveReport? move})>
  changeDownloadSaveRoot(
    String newRoot, {
    required bool moveContent,
    String? busyReason,
  }) async {
    final String trimmed = newRoot.trim();
    if (trimmed.isNotEmpty) {
      final DownloadSaveRootIssue? issue = await checkDownloadSaveRoot(trimmed);
      if (issue != null) return (issue: issue, move: null);
    }
    if (!moveContent) {
      await _applyDownloadSaveRoot(trimmed, contentMoved: false);
      OnlineMangaReshelf.notifyChanged();
      return (issue: null, move: null);
    }
    final String previousActive = _activeDownloadSaveRootForHistory;
    final String oldRoot = await _effectiveDownloadSaveRoot();
    final String newActive = trimmed.isEmpty
        ? await resolveDownloadDefaultSaveRoot()
        : trimmed;
    final DownloadRootMoveReport report = await _downloadRootMigrator().move(
      oldRoot: oldRoot,
      newRoot: newActive,
      busyReason: busyReason,
      commitRoot: () => _commitDownloadSaveRoot(
        trimmed,
        previousActive: previousActive,
        detachRows: false,
      ),
    );
    if (!report.succeeded) return (issue: null, move: report);
    _activateDownloadSaveRoot(trimmed, previousActive: previousActive);
    OnlineMangaReshelf.notifyChanged();
    return (issue: null, move: report);
  }

  /// 换根前的活动根（进历史根列表）。
  String get _activeDownloadSaveRootForHistory =>
      activeSaveRoots?.active ?? _prefs.downloadSaveRoot.trim();

  /// 落盘 + 就地换活动根。[newRoot] 空串 = 恢复默认根。
  ///
  /// [contentMoved]=false：旧下载根里可搬域的产物留在原处，库里归下载根的行与新根在同一个
  /// 事务里提交（[DownloadRootMigrator.detach] 按旧位置重新判根）——否则它们会跟着下载根
  /// 解析到新根下不存在的位置。
  Future<void> _applyDownloadSaveRoot(
    String newRoot, {
    required bool contentMoved,
  }) async {
    final String previousActive = _activeDownloadSaveRootForHistory;
    await _commitDownloadSaveRoot(
      newRoot,
      previousActive: previousActive,
      detachRows: !contentMoved,
    );
    _activateDownloadSaveRoot(newRoot, previousActive: previousActive);
  }

  /// 提交新下载根（一个库事务）：[detachRows] 时先把归旧下载根的行改判根，再写根与历史根
  /// 偏好。下载根就是库里的偏好，行与根一起提交或一起回滚。
  Future<void> _commitDownloadSaveRoot(
    String newRoot, {
    required String previousActive,
    required bool detachRows,
  }) => context.database.transaction(() async {
    if (detachRows) {
      await _downloadRootMigrator().detach(newRootPref: newRoot);
    }
    final List<String> history = decodeSaveRootHistory(
      _prefs.downloadSaveRootHistory,
    );
    await _prefs.setDownloadSaveRootWithHistory(
      root: newRoot,
      history: previousActive.isEmpty
          ? _prefs.downloadSaveRootHistory
          : encodeSaveRootHistory(<String>[previousActive, ...history]),
    );
  });

  /// 新下载根已提交后，就地换活动根（内存状态与下载会话，不碰库）。
  void _activateDownloadSaveRoot(
    String newRoot, {
    required String previousActive,
  }) {
    final String active = newRoot.trim().isEmpty
        ? downloadDefaultSaveRoot
        : newRoot.trim();
    final DownloadSaveRoots? existing = activeSaveRoots;
    if (existing != null) {
      activeSaveRoots = existing.withActive(active);
    } else if (active.isNotEmpty) {
      activeSaveRoots = DownloadSaveRoots(
        active: active,
        legacy: <String>[
          if (previousActive.isNotEmpty) previousActive,
          ...decodeSaveRootHistory(_prefs.downloadSaveRootHistory),
        ],
      );
    }
    if (active.isNotEmpty) onActiveDownloadSaveRootChanged(active);
    // 用户显式改过目录，之前的启动回退警告作废。
    _downloadSaveRootProbed = null;
    _downloadSaveRootIssue = null;
    _downloadSaveRootRejectedPath = null;
    notifyListeners();
  }

  /// 视频下载默认落地的受管来源：用户选的默认来源（还可用时），否则第一个可用的；
  /// 一个都没有 → null。对端代下载、番剧选种、`dl` 命令共用这一条规则。
  Future<MediaSourceRow?> defaultVideoDownloadSource() async =>
      pickDefaultVideoDownloadSource(
        await getManagedVideoDownloadSources(),
        preferred: _prefs.videoDownloadTargetSourceId,
      );

  /// 只暴露当前设备可访问的本地受管视频来源，供发现页新任务/订阅选择。
  Future<List<MediaSourceRow>> getManagedVideoDownloadSources() =>
      managedVideoDownloadSourcesIn(context.database);

  /// 视频库「整理文件名」（反馈 ZDYNkAP3Ln）：按刮削资料改文件名，做种的文件在
  /// 引擎侧改名。种子可能在配置容得下的任何一台后端上（`auto` 落点翻转），所以核对
  /// 与改名走已有内容视图（`TorrentBackendFactory.routed`）：全部持有者合并核对、每台
  /// 按它自己配置档的路径映射换坐标、改名分派到种子所在那台；没有一台可能有种子时
  /// 不问（内置引擎一个种子都没有时不为改名去建会话，BUG-1053）。商店合规无下载中心
  /// 时不接后端。
  VideoFilenameOrganizeService get videoFilenameOrganizeService =>
      VideoFilenameOrganizeService(
        database: context.database,
        torrentPort: videoFilenameTorrentPort,
      );

  /// 上次改下载根「搬已下载内容」中途崩溃：按库里的下载根是否已提交续完或撤回
  /// （[DownloadRootMigrator.recoverInterruptedMove]）。启动时在任何读写下载目录的服务
  /// 起来之前调用。
  Future<DownloadRootMoveRecovery?> recoverInterruptedDownloadRootMove() =>
      _downloadRootMigrator().recoverInterruptedMove();

  @override
  void dispose() {
    // 查字幕按需建的那套 registry 不属于下载管线（管线关着时它才存在）。
    disposeOnDemandSubtitleRegistry();
    super.dispose();
  }
}
