/// 宿主步骤 `n1/legacy_plans_final`（设计 2026-12-01 batch3 §2.5 H4 / §3.11）：
/// 旧版（v182 及以前）留在 `<下载数据根>/plans/*.json` 与 `subscriptions/*.json` 里的
/// 番剧下载计划 / 订阅最后导入一次，进 `video_download_jobs` / `video_download_subscriptions`；
/// 旧订阅（含 v182 导入器早先导成 `organizationPolicy = 'legacy'` 的订阅行）一律并入
/// [VideoDownloadSubscriptionService] 能跑的 `library` 形态，跑不起来的停用并写明原因。
///
/// 写这两种文件的代码已全部删除，本步骤只为 v182 → v183 这一跳存在：由 app 的宿主步骤
/// 执行器在开库之后、任何媒体服务启动之前无条件执行（不受「浏览」模块门控制），完成后
/// 账本 `schema_migration_segments`（`kind = host`）记一行，此后不再导入；下一个正式版
/// 连同 `legacy_download_records.dart` 一起删除。
///
/// 崩溃纪律（[FileHostStep]）：
///
/// 1. [prepare]：解码全部 JSON（不改库）；外接后端的计划按分类各列一次种子快照，在快照里
///    核对 hash / 标题（网络往返次数与计划条数无关，总时长有上限：它挡在启动路径上）。
///    「读不出来」与「内容坏」是两回事，判据落在类型上：IO 只用 [File.readAsBytes]，它抛的
///    [FileSystemException]（占用、权限、磁盘错误）才代表读不出来，原样上抛，步骤不完成，
///    按 `abortStartup` 下次启动整步重做（设计 §2.5）；字节读得出、但不是合法 UTF-8
///    （被 ANSI / Shift-JIS 编辑器另存过、字节坏了）、不是 JSON 对象或缺身份字段的都算
///    内容坏。不用 [File.readAsString]：它把 UTF-8 解码失败也包成 [FileSystemException]，
///    内容坏会被当成 IO 失败、每次启动都中止。末了把每个文件的去向
///    （导入 → archive，损坏 → quarantine）原子写进导入清单 `legacy_import_manifest.json`
///    ——这就是本步骤的暂存件。
/// 2. [apply]：在执行器开的账本事务里写全部任务 / 订阅 / 损坏文件报告（一个事务，全有或
///    全无；任务 id 由旧 id 派生，重做时已有的行跳过），账本 detail 同时记下两份文件清单。
/// 3. [finish]：**只按导入清单**挪文件（导入的进 `legacy_import_archive/`、损坏的进
///    `legacy_import_quarantine/`），不再看文件「这一刻能不能解码」：清单只在 [prepare] 里
///    写，而清单所在的那次 [prepare] 之后账本已提交，清单上的文件就是已被 [apply] 处理过的。
///    清单外的文件原地不动并报出来。幂等：已完成的步骤每次启动都会再调一次，把上次没挪完
///    的挪完，全挪完才删清单。
///
/// 在 [apply] 提交之前，`plans/` 里还没导入的计划仍是它们种子的所有者：resume 保留集合
/// 必须把它们算进去（[pendingLegacyPlanTorrentIds]），否则内置引擎恢复时会把这些种子的
/// `.resume` 当孤儿剪掉。
library;

import 'dart:convert';
import 'dart:io';

import 'package:fushi_engine/foundation/installation_id.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show Value;
import 'package:fushi/src/media/torrent/legacy_download_records.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_engine/media/metadata/credential_redaction.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/torrent/torrent_backend.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;
import 'package:fushi_engine/media/video/download/release_payload.dart'
    show LooseReleasePayload;
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:fushi_engine/media/video/download/video_download_organization.dart';
import 'package:fushi_engine/media/video/download/video_download_subscription_service.dart'
    show
        VideoDownloadSubscriptionConfigIssue,
        videoDownloadSubscriptionConfigIssue;
import 'package:fushi_engine/media/video/download/video_library_presence.dart'
    show videoEpisodeKey;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart'
    show writeTextFileAtomically;
import 'package:path/path.dart' as p;

/// 外接后端上列出的一颗种子（只含核对旧计划需要的字段）。
class LegacyBackendTorrent {
  const LegacyBackendTorrent({
    required this.hash,
    required this.name,
    required this.savePath,
  });

  final String hash;
  final String name;
  final String savePath;
}

/// 外接后端的种子快照：[categories] 里每个分类各列一次（同一个后端实例、同一次登录），
/// 返回「分类 → 该分类下的种子」。抛 [Exception]（如 [TorrentBackendUnreachable]）或超时
/// 都按「后端连不上」处理，整批旧计划按「未确认」导入并带上原因。
typedef LegacyBackendTorrentLister =
    Future<Map<String, List<LegacyBackendTorrent>>> Function(
      Set<String> categories,
    );

/// 用真实下载后端拍 [LegacyBackendTorrentLister] 要的快照：建**一个**后端实例
/// （[createBackend]），每个分类列一次，用完关掉。
///
/// 列不出来时后端抛 [TorrentBackendUnreachable]（带原因，见 [TorrentBackend.listTorrents]
/// 的契约）——步骤据此报「后端连不上」，不会把它当成「连上了、没有这颗种子」。
LegacyBackendTorrentLister legacyBackendTorrentLister(
  TorrentBackend Function() createBackend,
) => (Set<String> categories) async {
  final TorrentBackend backend = createBackend();
  try {
    return <String, List<LegacyBackendTorrent>>{
      for (final String category in categories)
        category: <LegacyBackendTorrent>[
          for (final TorrentSnapshot snapshot in await backend.listTorrents(
            category: category,
          ))
            LegacyBackendTorrent(
              hash: snapshot.hash,
              name: snapshot.name,
              savePath: snapshot.savePath,
            ),
        ],
    };
  } finally {
    backend.close();
  }
};

/// 旧订阅并入新订阅服务时的落地来源（默认受管视频来源，与新建订阅同一条规则）；
/// null = 本机没有可用的受管视频来源。[db] 是步骤事务里的库。
typedef LegacySubscriptionTargetResolver =
    Future<int?> Function(FushiDatabase db);

/// 外接后端种子快照的总时长上限：步骤挡在启动路径上，后端黑洞地址不能把首启拖住。
const Duration kLegacyExternalSnapshotTimeout = Duration(seconds: 15);

/// 这一跳时本机配置的下载后端，也就是 v182 旧计划 / 旧订阅交给的那一个：升级不改
/// 下载设置，旧版的计划服务与订阅服务一直按「当前配置」取后端。
sealed class LegacyDownloadBackend {
  const LegacyDownloadBackend();
}

/// 内置引擎：旧计划的种子就在本机引擎里（id = infohash），按本机安装身份直接绑定，不去
/// 现连引擎核对——这一刻引擎还没起，现连只会懒建一个跳过恢复的空宿主、什么都列不出来。
final class LegacyEmbeddedDownloadBackend extends LegacyDownloadBackend {
  const LegacyEmbeddedDownloadBackend({required this.config});

  /// 当前下载配置（订阅的投放分类取它的 `category`）。
  final QbConnectionConfig config;
}

/// 外接后端（qBittorrent / 下载设备）：实例身份由配置算出，旧计划在一份种子快照里核对。
final class LegacyExternalDownloadBackend extends LegacyDownloadBackend {
  const LegacyExternalDownloadBackend({
    required this.config,
    required this.identity,
    required this.snapshotCategories,
  });

  /// 当前下载配置（订阅的投放分类取它的 `category`）。
  final QbConnectionConfig config;

  /// 配置对应的后端实例身份。
  final VideoDownloadBackendIdentity identity;

  /// 按分类拍的种子快照（只在 [VideoDownloadLegacyImportStep.prepare] 里调一次）。
  final LegacyBackendTorrentLister snapshotCategories;
}

/// 没有可用的下载后端（没配 / 配置残缺）：旧计划与订阅照样导入，标 needsAttention。
final class LegacyUnavailableDownloadBackend extends LegacyDownloadBackend {
  const LegacyUnavailableDownloadBackend();
}

/// 解析这一跳的下载后端（只读，不写库）。
typedef LegacyDownloadBackendResolver =
    Future<LegacyDownloadBackend> Function();

enum LegacyImportIssueKind {
  corruptFile,

  /// 后端连上了，但上面没有 hash + 标题 + 分类都对得上的种子。
  backendUnconfirmed,

  /// 外接后端连不上（列种子抛出或超时）：消息带异常类型与脱敏后的原文。
  backendUnreachable,
  missingReference,

  /// 目录里有导入清单之外的旧文件（不是本次已提交的导入处理过的）：原地不动，不归档。
  unlistedFile,

  /// 旧**计划**钉选的 Jimaku 条目没有带过来：旧计划导成 legacy 整理形态，它的字幕阶段
  /// 只安装导入的暂存行、不再去搜，钉选无处生效（订阅的钉选照常带进
  /// `subtitle_pin_json`，见 [_LegacySubscriptionRules.jimakuPin]）。原文件留在
  /// `legacy_import_archive/`。
  subtitlePinDropped,

  /// 导进来的订阅过不了订阅服务的配置校验，已停用（消息是校验分类）。
  subscriptionDisabled,
  archiveFailure,
}

class LegacyImportIssue {
  const LegacyImportIssue({
    required this.kind,
    required this.fileName,
    required this.message,
  });

  final LegacyImportIssueKind kind;
  final String fileName;
  final String message;

  Map<String, Object?> toJson() => <String, Object?>{
    'kind': kind.name,
    'file': fileName,
    'message': message,
  };
}

/// 旧计划 / 旧订阅所在的两个子目录。
enum _LegacyFileKind {
  plans('plans'),
  subscriptions('subscriptions');

  const _LegacyFileKind(this.directoryName);

  final String directoryName;
}

/// 一个旧文件在 [VideoDownloadLegacyImportStep.finish] 里的去向。
enum _LegacyFileDestination {
  /// 已导入：挪进 `legacy_import_archive/`。
  archive('legacy_import_archive'),

  /// 内容坏（不是合法 UTF-8 / 不是 JSON 对象 / 缺身份字段），已留报告行：挪进
  /// `legacy_import_quarantine/`。
  quarantine('legacy_import_quarantine');

  const _LegacyFileDestination(this.directoryName);

  final String directoryName;
}

/// 导入清单的文件名（在下载数据根下，不在 `plans/` / `subscriptions/` 里）。
const String _kLegacyImportManifestName = 'legacy_import_manifest.json';

/// [VideoDownloadLegacyImportStep.prepare] 读出的一个文件（解码失败时两个值都为 null）。
final class _PreparedLegacyFile {
  _PreparedLegacyFile({
    required this.kind,
    required this.fileName,
    this.plan,
    this.subscription,
  });

  final _LegacyFileKind kind;
  final String fileName;
  final LegacyDownloadPlan? plan;
  final LegacyDownloadSubscription? subscription;

  /// 外接后端核对到的绑定（内置引擎 / 无后端 / 没核对上时为 null）。
  _LegacyTorrentBinding? externalBinding;

  /// 外接后端连不上时的原因（脱敏），对应计划按 [LegacyImportIssueKind.backendUnreachable] 报。
  String? externalFailure;

  bool get corrupt => plan == null && subscription == null;

  /// [VideoDownloadLegacyImportStep.finish] 把它挪到哪（由解码结果定，[VideoDownloadLegacyImportStep.apply]
  /// 照同一判据处理）。
  _LegacyFileDestination get destination => corrupt
      ? _LegacyFileDestination.quarantine
      : _LegacyFileDestination.archive;

  /// 清单与账本里的相对路径（`plans/<名>` / `subscriptions/<名>`）。
  String get relativePath => '${kind.directoryName}/$fileName';
}

/// 本步骤的读取结果（[prepare] 写、[apply] 读）。
final class _PreparedLegacyImport {
  const _PreparedLegacyImport({required this.files, required this.backend});

  final List<_PreparedLegacyFile> files;
  final LegacyDownloadBackend backend;
}

/// 宿主步骤 `n1/legacy_plans_final` 的实现（见库文档）。
final class VideoDownloadLegacyImportStep extends FileHostStep {
  VideoDownloadLegacyImportStep({
    required this.baseDirectory,
    required this.resolveBackend,
    required this.resolveSubscriptionTargetSourceId,
    this.onIssue,
    this.externalSnapshotTimeout = kLegacyExternalSnapshotTimeout,
    DateTime Function()? now,
    Future<List<int>> Function(File file)? readLegacyFile,
  }) : _now = now ?? DateTime.now,
       _readLegacyFile = readLegacyFile ?? _readFileBytes,
       super(V183HostStepId.n1LegacyPlansFinal);

  /// 下载数据根（`AppStorageArea.animeDownloads`），`plans/` 与 `subscriptions/` 在它下面。
  final Directory baseDirectory;

  /// 这一跳的下载后端（[prepare] 里解析一次）。
  final LegacyDownloadBackendResolver resolveBackend;

  /// 旧订阅并入新订阅服务时的落地来源（[apply] 里解析一次）。
  final LegacySubscriptionTargetResolver resolveSubscriptionTargetSourceId;

  /// 外接后端种子快照的总时长上限（见 [kLegacyExternalSnapshotTimeout]）。
  final Duration externalSnapshotTimeout;

  /// 导入过程中发现的问题（损坏文件、绑不上后端、引用丢失、归档失败）。宿主记日志；
  /// 需要用户处理的那几类同时以 needsAttention 任务 / 订阅留在面板里。
  final void Function(LegacyImportIssue issue)? onIssue;

  final DateTime Function() _now;

  /// 读一个旧文件的原始字节（只做 IO，不解码）。读不出来时抛 [FileSystemException]
  /// （不吞，见库文档）。测试缝：注入「首启被占用、次启能读」。
  final Future<List<int>> Function(File file) _readLegacyFile;

  static Future<List<int>> _readFileBytes(File file) => file.readAsBytes();

  _PreparedLegacyImport? _prepared;

  File get _manifestFile =>
      File(p.join(baseDirectory.path, _kLegacyImportManifestName));

  @override
  Future<void> prepare() async {
    final List<_PreparedLegacyFile> files = <_PreparedLegacyFile>[
      for (final _LegacyFileKind kind in _LegacyFileKind.values)
        ...await _readDirectory(kind),
    ];
    // 没有 JSON 也要解析后端：v182 导入器留下的 legacy 订阅行（[apply] 末段）同样按它
    // 绑定。解析只读库里的下载配置；外接后端的网络核对只在有旧计划时发生。
    final LegacyDownloadBackend backend = await resolveBackend();
    if (backend is LegacyExternalDownloadBackend) {
      await _confirmExternalBindings(files, backend);
    }
    // 暂存件：每个文件的去向。覆盖写（幂等）；写不下去同样上抛、步骤不完成。
    if (files.isNotEmpty || await _manifestFile.exists()) {
      await writeTextFileAtomically(
        _manifestFile,
        jsonEncode(<String, Object?>{
          for (final _LegacyFileDestination destination
              in _LegacyFileDestination.values)
            destination.name: <String>[
              for (final _PreparedLegacyFile file in files)
                if (file.destination == destination) file.relativePath,
            ],
        }),
      );
    }
    _prepared = _PreparedLegacyImport(files: files, backend: backend);
  }

  /// 外接后端：按旧计划用到的分类各列一次种子（一个后端实例、一份快照），所有计划在
  /// 快照里核对。连不上 / 超时只发生一次，整批按「未确认」导入并带上原因。
  Future<void> _confirmExternalBindings(
    List<_PreparedLegacyFile> files,
    LegacyExternalDownloadBackend backend,
  ) async {
    final List<_PreparedLegacyFile> plans = <_PreparedLegacyFile>[
      for (final _PreparedLegacyFile file in files)
        if (file.plan != null) file,
    ];
    if (plans.isEmpty) return;
    final Set<String> categories = <String>{
      for (final _PreparedLegacyFile file in plans)
        file.plan!.qbCategory.trim(),
    };
    final Map<String, List<LegacyBackendTorrent>> snapshot;
    try {
      snapshot = await backend
          .snapshotCategories(categories)
          .timeout(externalSnapshotTimeout);
    } on Exception catch (error) {
      // 连不上的原因带进 issue（类型 + 脱敏原文），不吞：每条计划都标 needsAttention，
      // 宿主日志里分得清「后端没这颗种子」与「后端连不上」。只接 Exception（超时、网络、
      // HTTP、后端拒绝都是）；Error 是编程错误，原样上抛、步骤不完成（设计 §2.5）。
      final String reason = _describeExternalFailure(error);
      for (final _PreparedLegacyFile file in plans) {
        file.externalFailure = reason;
      }
      return;
    }
    for (final _PreparedLegacyFile file in plans) {
      file.externalBinding = _matchExternalBinding(
        file.plan!,
        snapshot[file.plan!.qbCategory.trim()] ??
            const <LegacyBackendTorrent>[],
        backend.identity,
      );
    }
  }

  @override
  Future<Map<String, Object?>> apply(FushiDatabase db) async {
    final _PreparedLegacyImport? prepared = _prepared;
    if (prepared == null) {
      throw StateError('${id.id}: apply before prepare');
    }
    final List<LegacyImportIssue> issues = <LegacyImportIssue>[];
    void issue(LegacyImportIssueKind kind, String fileName, String message) =>
        issues.add(
          LegacyImportIssue(kind: kind, fileName: fileName, message: message),
        );

    // v182 的导入器早先把旧订阅导成了 `organizationPolicy = 'legacy'` 的行（JSON 已归档，
    // 下面的文件循环看不到它们）。新订阅服务只跑 `library`，这些行同样并入。
    final List<VideoDownloadSubscriptionRow> legacyRows =
        <VideoDownloadSubscriptionRow>[
          for (final VideoDownloadSubscriptionRow row
              in await db.getVideoDownloadSubscriptions())
            if (row.organization is LegacyVideoOrganization) row,
        ];
    if (prepared.files.isEmpty && legacyRows.isEmpty) {
      // 没有旧数据（新装、或旧版从没用过番剧下载）：不落安装身份、不解析来源。
      return const <String, Object?>{'legacyData': false};
    }
    final _LegacyBackendBinding backend = await _bindBackend(
      db,
      prepared.backend,
    );
    final int? targetSourceId = await resolveSubscriptionTargetSourceId(db);
    int importedPlans = 0;
    int importedSubscriptions = 0;
    int importedSubscriptionItems = 0;
    int alreadyImported = 0;
    int quarantined = 0;
    int droppedJimakuPins = 0;
    int disabledSubscriptions = 0;
    for (final _PreparedLegacyFile file in prepared.files) {
      final LegacyDownloadPlan? plan = file.plan;
      final LegacyDownloadSubscription? subscription = file.subscription;
      if (plan != null) {
        final bool inserted = await _importPlan(db, file, plan, backend, issue);
        inserted ? importedPlans++ : alreadyImported++;
        if (inserted && _dropsJimakuPin(plan)) {
          droppedJimakuPins++;
          issue(
            LegacyImportIssueKind.subtitlePinDropped,
            file.fileName,
            'pinned Jimaku entry ${plan.jimakuEntryId} was not carried over',
          );
        }
      } else if (subscription != null) {
        final _LegacySubscriptionImport? imported = await _importSubscription(
          db,
          subscription,
          backend,
          targetSourceId,
        );
        if (imported == null) {
          alreadyImported++;
          continue;
        }
        importedSubscriptions++;
        importedSubscriptionItems += imported.items;
        final VideoDownloadSubscriptionConfigIssue? disabled = imported.issue;
        if (disabled != null) {
          disabledSubscriptions++;
          issue(
            LegacyImportIssueKind.subscriptionDisabled,
            file.fileName,
            disabled.message,
          );
        }
      } else {
        issue(
          LegacyImportIssueKind.corruptFile,
          file.fileName,
          'legacy ${file.kind.directoryName} JSON is malformed or incomplete',
        );
        await _persistQuarantineReport(db, file);
        quarantined++;
      }
    }
    int convertedLegacyRows = 0;
    for (final VideoDownloadSubscriptionRow row in legacyRows) {
      final _LegacySubscriptionRules rules =
          _LegacySubscriptionRules.fromLegacyRow(row);
      final VideoDownloadSubscriptionConfigIssue? disabled =
          await _convertLegacySubscriptionRow(
            db,
            row,
            rules,
            backend,
            targetSourceId,
          );
      convertedLegacyRows++;
      if (disabled != null) {
        disabledSubscriptions++;
        issue(
          LegacyImportIssueKind.subscriptionDisabled,
          row.subscriptionId,
          disabled.message,
        );
      }
    }
    issues.forEach(_report);
    return <String, Object?>{
      'backend': backend.label,
      'subscriptionTargetSourceId': targetSourceId,
      'importedPlans': importedPlans,
      'importedSubscriptions': importedSubscriptions,
      'importedSubscriptionItems': importedSubscriptionItems,
      'convertedLegacySubscriptionRows': convertedLegacyRows,
      'disabledSubscriptions': disabledSubscriptions,
      'droppedJimakuPins': droppedJimakuPins,
      'alreadyImported': alreadyImported,
      'quarantined': quarantined,
      // 两份文件清单（与 [prepare] 写的导入清单同一判据）：回滚 / 排查按它找原文件。
      for (final _LegacyFileDestination destination
          in _LegacyFileDestination.values)
        '${destination.name}Files': <String>[
          for (final _PreparedLegacyFile file in prepared.files)
            if (file.destination == destination) file.relativePath,
        ],
      if (issues.isNotEmpty)
        'issues': <Map<String, Object?>>[
          for (final LegacyImportIssue value in issues) value.toJson(),
        ],
    };
  }

  /// 按 [prepare] 写的导入清单挪文件：导入的进 `legacy_import_archive/`，损坏的进
  /// `legacy_import_quarantine/`。不重新解码、不看文件「这一刻能不能读」——去向只由
  /// 已提交的那次导入定（清单在 [prepare] 里写，执行器只在账本提交后调本方法）。
  ///
  /// 清单外的文件（没被已提交的导入处理过）原地不动并报 [LegacyImportIssueKind.unlistedFile]；
  /// 挪不动的（被占用、权限）报 [LegacyImportIssueKind.archiveFailure]，下次启动再挪。库里
  /// 的数据此时已完整，这里的 IO 失败只记不抛，不拦启动。全挪完才删清单。
  @override
  Future<void> finish() async {
    _prepared = null;
    try {
      await _finishFromManifest();
    } on FileSystemException catch (error) {
      _report(
        LegacyImportIssue(
          kind: LegacyImportIssueKind.archiveFailure,
          fileName: _kLegacyImportManifestName,
          message: 'legacy JSON archival failed and will be retried: $error',
        ),
      );
    }
  }

  Future<void> _finishFromManifest() async {
    final Map<String, _LegacyFileDestination> manifest = await _readManifest();
    bool settled = true;
    for (final _LegacyFileKind kind in _LegacyFileKind.values) {
      for (final File file in await _listJson(kind)) {
        final String relative =
            '${kind.directoryName}/${p.basename(file.path)}';
        final _LegacyFileDestination? destination = manifest[relative];
        if (destination == null) {
          settled = false;
          _report(
            LegacyImportIssue(
              kind: LegacyImportIssueKind.unlistedFile,
              fileName: p.basename(file.path),
              message:
                  'legacy JSON is not in the committed import manifest and '
                  'was left in place',
            ),
          );
          continue;
        }
        final bool moved = await _moveAfterCommit(
          file,
          Directory(
            p.join(
              baseDirectory.path,
              destination.directoryName,
              kind.directoryName,
            ),
          ),
        );
        if (!moved) {
          settled = false;
          _report(
            LegacyImportIssue(
              kind: LegacyImportIssueKind.archiveFailure,
              fileName: p.basename(file.path),
              message: 'database commit succeeded but JSON archive failed',
            ),
          );
        }
      }
    }
    if (settled) {
      try {
        await _manifestFile.delete();
      } on PathNotFoundException {
        // 没有清单（没有旧文件，或上次已删）。
      }
    }
  }

  /// 读导入清单：相对路径 → 去向。没有清单 = 空（目录里剩的文件都算清单外）。清单是本
  /// 步骤原子写的，解析不出只可能是盘坏了：同样按空处理，文件原地不动、逐个报出来。
  Future<Map<String, _LegacyFileDestination>> _readManifest() async {
    final List<int> bytes;
    try {
      bytes = await _manifestFile.readAsBytes();
    } on PathNotFoundException {
      return const <String, _LegacyFileDestination>{};
    }
    final Map<dynamic, dynamic>? raw = _parseJsonBytes(bytes);
    if (raw == null) return const <String, _LegacyFileDestination>{};
    return <String, _LegacyFileDestination>{
      for (final _LegacyFileDestination destination
          in _LegacyFileDestination.values)
        if (raw[destination.name] case final List<dynamic> paths)
          for (final Object? path in paths)
            if (path is String) path: destination,
    };
  }

  void _report(LegacyImportIssue issue) => onIssue?.call(issue);

  Future<List<_PreparedLegacyFile>> _readDirectory(_LegacyFileKind kind) async {
    final List<_PreparedLegacyFile> prepared = <_PreparedLegacyFile>[];
    for (final File file in await _listJson(kind)) {
      // 读不出来（[FileSystemException]）原样上抛：步骤不完成，下次启动整步重做。解码
      // 失败（非法 UTF-8 / 非 JSON）是内容坏，由 [_decode] 返回 null。
      final Object? decoded = _decode(kind, await _readLegacyFile(file));
      prepared.add(
        _PreparedLegacyFile(
          kind: kind,
          fileName: p.basename(file.path),
          plan: decoded is LegacyDownloadPlan ? decoded : null,
          subscription: decoded is LegacyDownloadSubscription ? decoded : null,
        ),
      );
    }
    return prepared;
  }

  /// [kind] 目录下的 JSON（按路径排序）。目录不存在 = 没有旧数据。
  Future<List<File>> _listJson(_LegacyFileKind kind) async {
    final Directory directory = Directory(
      p.join(baseDirectory.path, kind.directoryName),
    );
    if (!await directory.exists()) return const <File>[];
    final List<File> files = <File>[];
    await for (final FileSystemEntity entity in directory.list()) {
      if (entity is File && p.extension(entity.path).toLowerCase() == '.json') {
        files.add(entity);
      }
    }
    files.sort((File a, File b) => a.path.compareTo(b.path));
    return files;
  }

  /// 解码一个旧文件的原始字节 [bytes]：计划 → [LegacyDownloadPlan]，订阅 →
  /// [LegacyDownloadSubscription]；不是合法 UTF-8、不是 JSON 对象或缺身份字段（内容坏）
  /// 返回 null。
  static Object? _decode(_LegacyFileKind kind, List<int> bytes) {
    final Map<dynamic, dynamic>? raw = _parseJsonBytes(bytes);
    if (raw == null) return null;
    switch (kind) {
      case _LegacyFileKind.plans:
        final LegacyDownloadPlan? plan = decodeLegacyDownloadPlan(raw);
        return plan != null && _validPlan(plan) ? plan : null;
      case _LegacyFileKind.subscriptions:
        return decodeLegacyDownloadSubscription(raw);
    }
  }

  /// 内置引擎的安装身份在这里才落盘（缺的时候生成，与任务行同一个事务）：这一刻偏好
  /// 仓库还没加载，之后加载读到的就是这里写的值。
  Future<_LegacyBackendBinding> _bindBackend(
    FushiDatabase db,
    LegacyDownloadBackend backend,
  ) async {
    switch (backend) {
      case LegacyEmbeddedDownloadBackend(:final QbConnectionConfig config):
        final VideoDownloadBackendIdentity identity =
            buildVideoDownloadBackendIdentity(
              config: config,
              resolvedBackend: QbConnectionConfig.backendEmbedded,
              embeddedInstallationId: await _ensureEmbeddedInstallationId(db),
            );
        return _LegacyBackendBinding(
          label: QbConnectionConfig.backendEmbedded,
          identity: identity,
          category: config.category,
          bindsPlansDirectly: true,
        );
      case LegacyExternalDownloadBackend(
        :final QbConnectionConfig config,
        :final VideoDownloadBackendIdentity identity,
      ):
        return _LegacyBackendBinding(
          label: identity.kind,
          identity: identity,
          category: config.category,
          bindsPlansDirectly: false,
        );
      case LegacyUnavailableDownloadBackend():
        return const _LegacyBackendBinding(
          label: 'unavailable',
          identity: null,
          category: '',
          bindsPlansDirectly: false,
        );
    }
  }

  static Future<String> _ensureEmbeddedInstallationId(FushiDatabase db) async {
    final String? raw = await db.getPref(
      kVideoDownloadEmbeddedInstallationIdPrefKey,
    );
    final String existing = raw == null
        ? ''
        : PrefCodec.decode<String>(raw, '').trim();
    if (existing.isNotEmpty) return existing;
    final String created = generateInstallationUuid();
    await db.setPref(
      kVideoDownloadEmbeddedInstallationIdPrefKey,
      PrefCodec.encode(created),
    );
    return created;
  }

  /// 写一条旧计划；已有同 id 的任务（上次提交过）返回 false。
  Future<bool> _importPlan(
    FushiDatabase db,
    _PreparedLegacyFile file,
    LegacyDownloadPlan plan,
    _LegacyBackendBinding backend,
    void Function(LegacyImportIssueKind, String, String) issue,
  ) async {
    final String hash = plan.id.trim().toLowerCase();
    final String jobId = 'legacy-plan:$hash';
    if (await db.getVideoDownloadJob(jobId) != null) return false;
    // Legacy JSON stores a content kind, but no discovery source identity.
    // `auto` is ambiguous (mixed books/videos and some manga sources used it),
    // so only explicit non-video kinds can be routed to discovery import.
    final DiscoveryMediaKind? discoveryKind = switch (plan.contentKind) {
      LegacyDownloadPlan.kindBook => DiscoveryMediaKind.novel,
      LegacyDownloadPlan.kindAudiobook => DiscoveryMediaKind.audiobook,
      LegacyDownloadPlan.kindGame => DiscoveryMediaKind.game,
      _ => null,
    };
    final _LegacyTorrentBinding? binding = backend.bindsPlansDirectly
        ? _LegacyTorrentBinding(
            identity: backend.identity!,
            backendTaskId: hash,
          )
        : file.externalBinding;
    final List<String> attentionReasons = <String>[];
    if (binding == null) {
      final String? unreachable = file.externalFailure;
      if (unreachable != null) {
        attentionReasons.add(
          'needsAttention: the download backend was unreachable during the '
          'final legacy import',
        );
        issue(
          LegacyImportIssueKind.backendUnreachable,
          file.fileName,
          'download backend unreachable: $unreachable',
        );
      } else if (backend.identity == null) {
        attentionReasons.add(
          'needsAttention: no download backend is configured on this device',
        );
        issue(
          LegacyImportIssueKind.backendUnconfirmed,
          file.fileName,
          'no download backend is configured to bind the legacy torrent',
        );
      } else {
        attentionReasons.add(
          'needsAttention: backend torrent was not confirmed by hash, title, '
          'and category',
        );
        issue(
          LegacyImportIssueKind.backendUnconfirmed,
          file.fileName,
          'the backend has no torrent matching the legacy hash/title/category',
        );
      }
    }

    int? collectionId = plan.collectionId;
    if (collectionId != null &&
        await db.getMediaCollectionById(collectionId) == null) {
      collectionId = null;
      attentionReasons.add(
        'needsAttention: legacy collection is unavailable on this device',
      );
      issue(
        LegacyImportIssueKind.missingReference,
        file.fileName,
        'legacy collection reference is unavailable',
      );
    }
    if (plan.status == LegacyDownloadPlan.statusFailed) {
      attentionReasons.add('legacy task previously failed');
    }
    if (plan.subtitleStatus == LegacyDownloadPlan.subtitleUnavailable) {
      attentionReasons.add('legacy subtitle selection was unavailable');
    }

    final int importedAt = _nonNegativeTimestamp(plan.createdAtMs);
    final String lifecycle =
        attentionReasons.any(
          (String reason) => reason.startsWith('needsAttention:'),
        )
        ? VideoDownloadJobLifecycle.needsAttention
        : _legacyPlanLifecycle(plan);
    final String? magnet =
        plan.magnet.trim().toLowerCase().startsWith('magnet:')
        ? plan.magnet.trim()
        : null;
    await db.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: jobId,
        resourceProvider: discoveryKind == null ? 'nyaa' : 'legacy',
        selectedResourceId: plan.id,
        magnetUri: Value<String?>(magnet),
        resourceTitle: Value<String?>(plan.torrentTitle.trim()),
        torrentHash: Value<String?>(hash),
        metadataProvider: plan.anilistId == null
            ? const Value<String?>.absent()
            : const Value<String?>('anilist'),
        externalId: plan.anilistId == null
            ? const Value<String?>.absent()
            : Value<String?>('${plan.anilistId}'),
        mediaKind: discoveryKind?.name ?? 'tv',
        discoveryCategory: Value<String?>(
          discoveryKind == null ? 'anime' : null,
        ),
        title: plan.seriesTitle.trim(),
        coverUrl: Value<String?>(_nonEmpty(plan.coverUrl)),
        backendKind: binding?.identity.kind ?? 'legacy',
        backendTaskId: Value<String?>(_nonEmpty(binding?.backendTaskId)),
        backendProfileId: Value<String?>(
          _nonEmpty(binding?.identity.profileId),
        ),
        fingerprint:
            binding?.identity.fingerprint ??
            _stableFingerprint('plan|${plan.id}|${plan.qbCategory}'),
        category: Value<String?>(_nonEmpty(plan.qbCategory)),
        collectionId: Value<int?>(collectionId),
        organizationPolicy: Value<String>(
          (discoveryKind == null
                  ? const LegacyVideoOrganization()
                  : DiscoveryImportOrganization(discoveryKind))
              .stored,
        ),
        // legacy 整理策略的字幕阶段只安装导入的暂存行（管线 `_installLegacyStagedSubtitles`），
        // 不再去搜：`pending`（钉了条目、还没下）的计划没有暂存行，钉选无处生效，按
        // [_dropsJimakuPin] 记进账本，字幕阶段直接放行。
        subtitlePolicy: Value<String>(
          discoveryKind != null ||
                  plan.subtitleStatus == LegacyDownloadPlan.subtitleNone
              ? 'none'
              : 'bestEffort',
        ),
        observedSavePath: Value<StoredPath?>(
          rootRegistry.toStoredNullable(_nonEmpty(binding?.observedSavePath)),
        ),
        // 已入库的旧计划直接停在终点阶段，不再经过整理：发布载荷按散装记（旧计划
        // 不认原盘、不分并列作品），与 v184 对存量旧计划的回填同一口径。
        releasePayload: Value<String?>(
          discoveryKind == null &&
                  _legacyPlanStage(plan) == VideoDownloadJobStage.scrape
              ? const LooseReleasePayload().stored
              : null,
        ),
        lifecycle: Value<String>(lifecycle),
        stage: Value<String>(_legacyPlanStage(plan)),
        stageProgress: Value<double>(
          plan.status == LegacyDownloadPlan.statusImported ? 1.0 : 0.0,
        ),
        lastError: Value<String?>(
          attentionReasons.isEmpty ? null : attentionReasons.join('; '),
        ),
        createdAt: importedAt,
        updatedAt: importedAt,
        completedAt:
            plan.status == LegacyDownloadPlan.statusImported &&
                lifecycle == VideoDownloadJobLifecycle.completed
            ? Value<int?>(importedAt)
            : const Value<int?>.absent(),
      ),
    );
    for (int index = 0; index < plan.subtitles.length; index++) {
      final LegacyPlanSubtitle subtitle = plan.subtitles[index];
      await db.upsertVideoDownloadJobSubtitle(
        VideoDownloadJobSubtitlesCompanion.insert(
          subtitleId: _legacySubtitleId(jobId, index, subtitle),
          jobId: jobId,
          provider: 'jimaku',
          selectedSubtitleId: Value<String?>(
            '${plan.jimakuEntryId ?? 'legacy'}:${subtitle.fileName}',
          ),
          language: Value<String?>(_nonEmpty(subtitle.language)),
          episode: Value<int?>(subtitle.episode),
          originalFileName: Value<String?>(subtitle.fileName),
          stagedPath: Value<StoredPath?>(
            rootRegistry.toStoredNullable(subtitle.stagedPath),
          ),
          status: const Value<String>(VideoDownloadJobSubtitleStatus.staged),
          createdAt: importedAt,
          updatedAt: importedAt,
        ),
      );
    }
    return true;
  }

  /// 写一条旧订阅与它处理过的集，并入 [VideoDownloadSubscriptionService] 的 `library`
  /// 形态；已有同 id 的订阅（上次提交过）返回 null。
  ///
  /// 旧订阅从不绑定某个后端实例：旧版每次检查都按「当前配置」取后端与投放分类，这一跳
  /// 的当前配置就是它下一次检查会用的那一个，所以按它绑定。落地来源取默认受管视频来源
  /// （与新建订阅同一条规则）。能不能跑只认订阅服务自己的校验
  /// （[videoDownloadSubscriptionConfigIssue]）：过不了的（没后端、没来源、旧版「任意
  /// 分辨率」在 Nyaa 严格规则里表达不了……）导成停用，`lastError` 写校验分类，面板据此
  /// 给本地化原因，用户补齐后在面板里启用。
  Future<_LegacySubscriptionImport?> _importSubscription(
    FushiDatabase db,
    LegacyDownloadSubscription subscription,
    _LegacyBackendBinding backend,
    int? targetSourceId,
  ) async {
    final String subscriptionId = 'legacy-sub:${subscription.id}';
    if (await db.getVideoDownloadSubscription(subscriptionId) != null) {
      return null;
    }
    final _LegacySubscriptionRules rules = _LegacySubscriptionRules.fromRecord(
      subscription,
    );
    final int createdAt = _nonNegativeTimestamp(subscription.createdAtMs);
    await db.upsertVideoDownloadSubscription(
      VideoDownloadSubscriptionsCompanion.insert(
        subscriptionId: subscriptionId,
        resourceProvider: 'nyaa',
        metadataProvider: const Value<String?>('anilist'),
        externalId: Value<String?>('${subscription.anilistId}'),
        mediaKind: 'tv',
        discoveryCategory: const Value<String?>('anime'),
        title: subscription.seriesTitle.trim(),
        coverUrl: Value<String?>(_nonEmpty(subscription.coverUrl)),
        searchQuery: subscription.nyaaQuery.trim(),
        filterJson: Value<String>(rules.filterJson),
        mode: const Value<String>('ongoing'),
        startAfterEpisode: Value<int?>(rules.libraryStartEpisode),
        backendKind: backend.identity?.kind ?? 'legacy',
        backendProfileId: Value<String?>(backend.identity?.profileId),
        fingerprint:
            backend.identity?.fingerprint ??
            _stableFingerprint('subscription|${subscription.id}'),
        category: Value<String?>(backend.subscriptionCategory),
        targetSourceId: Value<int?>(targetSourceId),
        organizationPolicy: Value<String>(
          const LibraryVideoOrganization().stored,
        ),
        subtitlePolicy: Value<String>(rules.subtitlePolicy),
        subtitlePin: Value<VideoDownloadSubtitlePin?>(rules.jimakuPin),
        enabled: const Value<bool>(false),
        lastCheckedAt: Value<int?>(subscription.lastCheckedAtMs),
        lastMatchedAt: Value<int?>(subscription.lastMatchedAtMs),
        createdAt: createdAt,
        updatedAt: createdAt,
      ),
    );
    final List<int> episodes = subscription.processedEpisodes.toList()..sort();
    for (final int episode in episodes) {
      final String logicalItemKey = videoEpisodeKey(1, episode);
      await db.upsertVideoDownloadSubscriptionItem(
        VideoDownloadSubscriptionItemsCompanion.insert(
          subscriptionId: subscriptionId,
          logicalItemKey: logicalItemKey,
          resourceProvider: 'nyaa',
          selectedResourceId: 'legacy:${subscription.id}:$logicalItemKey',
          title: '${subscription.seriesTitle} - $logicalItemKey',
          season: const Value<int?>(1),
          episode: Value<int?>(episode),
          status: const Value<String>(
            VideoDownloadSubscriptionItemStatus.processed,
          ),
          discoveredAt: subscription.lastMatchedAtMs ?? createdAt,
          updatedAt: subscription.lastMatchedAtMs ?? createdAt,
        ),
      );
    }
    return _LegacySubscriptionImport(
      items: episodes.length,
      issue: await _settleSubscription(
        db,
        subscriptionId,
        wantsEnabled: subscription.enabled,
      ),
    );
  }

  /// v182 导入器留下的 `organizationPolicy = 'legacy'` 订阅行就地并入 `library` 形态
  /// （规则同 [_importSubscription]）。旧导入器按「旧订阅开着且绑上了后端」写 `enabled`
  /// （`subscription.enabled && binding != null`），这里沿用行上的 `enabled` 作为用户意图，
  /// 再过一遍订阅服务的配置校验（[_settleSubscription]）：意图是开且能跑才启用，跑不起来
  /// 的停用并写校验分类。返回停用原因（能跑时为 null）。
  Future<VideoDownloadSubscriptionConfigIssue?> _convertLegacySubscriptionRow(
    FushiDatabase db,
    VideoDownloadSubscriptionRow row,
    _LegacySubscriptionRules rules,
    _LegacyBackendBinding backend,
    int? targetSourceId,
  ) async {
    await db.updateVideoDownloadSubscription(
      row.subscriptionId,
      VideoDownloadSubscriptionsCompanion(
        filterJson: Value<String>(rules.filterJson),
        startAfterEpisode: Value<int?>(rules.libraryStartEpisode),
        backendKind: Value<String>(backend.identity?.kind ?? row.backendKind),
        backendProfileId: Value<String?>(backend.identity?.profileId),
        fingerprint: Value<String>(
          backend.identity?.fingerprint ?? row.fingerprint,
        ),
        category: Value<String?>(backend.subscriptionCategory),
        targetSourceId: Value<int?>(targetSourceId),
        organizationPolicy: Value<String>(
          const LibraryVideoOrganization().stored,
        ),
        subtitlePolicy: Value<String>(rules.subtitlePolicy),
        subtitlePin: Value<VideoDownloadSubtitlePin?>(rules.jimakuPin),
        claimedBy: const Value<String?>(null),
        claimExpiresAt: const Value<int?>(null),
        retryCount: const Value<int>(0),
        updatedAt: Value<int>(_now().millisecondsSinceEpoch),
      ),
    );
    return _settleSubscription(
      db,
      row.subscriptionId,
      wantsEnabled: row.enabled,
    );
  }

  /// 按订阅服务的配置校验定启用态：能跑且用户要开 → 启用并立刻到期；跑不起来 → 停用，
  /// `lastError` 写校验分类（面板认得、给本地化原因）。返回停用原因。
  Future<VideoDownloadSubscriptionConfigIssue?> _settleSubscription(
    FushiDatabase db,
    String subscriptionId, {
    required bool wantsEnabled,
  }) async {
    final VideoDownloadSubscriptionRow row = (await db
        .getVideoDownloadSubscription(subscriptionId))!;
    final VideoDownloadSubscriptionConfigIssue? configIssue =
        videoDownloadSubscriptionConfigIssue(row);
    final bool enabled = wantsEnabled && configIssue == null;
    await db.updateVideoDownloadSubscription(
      subscriptionId,
      VideoDownloadSubscriptionsCompanion(
        enabled: Value<bool>(enabled),
        nextCheckAt: Value<int?>(
          enabled ? _now().millisecondsSinceEpoch : null,
        ),
        lastError: Value<String?>(configIssue?.message),
      ),
    );
    return configIssue;
  }

  /// 五张 v78 表没有单独的迁移报告表。把损坏的 JSON 记成不可调度的 needsAttention
  /// 任务，下载任务面板据此明确告诉用户，而不是只写开发日志。稳定 id 让重做只留一条。
  Future<void> _persistQuarantineReport(
    FushiDatabase db,
    _PreparedLegacyFile file,
  ) async {
    final int now = _now().millisecondsSinceEpoch;
    final String kind = file.kind.directoryName;
    final String digest = sha256
        .convert(utf8.encode('$kind|${file.fileName}'))
        .toString();
    await db.upsertVideoDownloadJob(
      VideoDownloadJobsCompanion.insert(
        jobId: 'legacy-import-report:$digest',
        resourceProvider: 'legacy-import-report',
        selectedResourceId: '$kind:$digest',
        resourceTitle: Value<String?>(
          'Quarantined legacy JSON: ${file.fileName}',
        ),
        mediaKind: 'tv',
        title: file.fileName,
        backendKind: 'legacy',
        fingerprint: 'legacy-import-report:$digest',
        organizationPolicy: Value<String>(
          const LegacyVideoOrganization().stored,
        ),
        lifecycle: const Value<String>(
          VideoDownloadJobLifecycle.needsAttention,
        ),
        stage: const Value<String>(VideoDownloadJobStage.enqueue),
        lastError: const Value<String?>(
          'A malformed legacy download file was isolated and was not imported',
        ),
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  /// 在外接后端的种子快照（[torrents] 已是该计划分类下的种子）里核对旧计划：hash 与标题
  /// 都对上才绑定。旧记录自己的分类就是它的事实，不要求它等于**当前配置**的分类
  /// （BUG-1879）。没对上按「没绑上」导入，任务标 needsAttention。
  static _LegacyTorrentBinding? _matchExternalBinding(
    LegacyDownloadPlan plan,
    List<LegacyBackendTorrent> torrents,
    VideoDownloadBackendIdentity identity,
  ) {
    final String hash = plan.id.trim().toLowerCase();
    for (final LegacyBackendTorrent torrent in torrents) {
      if (torrent.hash.trim().toLowerCase() == hash &&
          torrent.name.trim() == plan.torrentTitle.trim()) {
        return _LegacyTorrentBinding(
          identity: identity,
          backendTaskId: hash,
          observedSavePath: torrent.savePath,
        );
      }
    }
    return null;
  }

  /// 外接后端连不上的原因：异常类型 + 脱敏后的原文（URL query 凭据、`user:pass@`）。
  static String _describeExternalFailure(Object error) {
    final String text = redactCredentialsInText(
      error.toString(),
    ).replaceAll(RegExp(r'://[^/\s@]+@'), '://<redacted>@');
    return '${error.runtimeType}: $text';
  }

  /// 旧计划钉了 Jimaku 条目、字幕还没下（`pending`）：条目钉选带不过来（legacy 整理形态
  /// 的字幕阶段只装暂存行、不搜，见 [LegacyImportIssueKind.subtitlePinDropped]）。已下好的
  /// 字幕作为暂存行导入，条目 id 留在 `selectedSubtitleId` 里，不算丢。
  static bool _dropsJimakuPin(LegacyDownloadPlan plan) =>
      plan.jimakuEntryId != null &&
      plan.subtitleStatus == LegacyDownloadPlan.subtitlePending;

  /// 按 UTF-8 解析 JSON 对象；不是合法 UTF-8、不是 JSON 或不是对象返回 null（内容坏）。
  /// 不碰 IO：UTF-8 解码失败与 JSON 解析失败同为 [FormatException]，同等处理。
  static Map<dynamic, dynamic>? _parseJsonBytes(List<int> bytes) {
    try {
      final Object? decoded = jsonDecode(utf8.decode(bytes));
      return decoded is Map ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  Future<bool> _moveAfterCommit(File source, Directory destination) async {
    try {
      await destination.create(recursive: true);
      File target = File(p.join(destination.path, p.basename(source.path)));
      if (await target.exists()) {
        final List<int> sourceBytes = await source.readAsBytes();
        final List<int> targetBytes = await target.readAsBytes();
        if (_sameBytes(sourceBytes, targetBytes)) {
          await source.delete();
          return true;
        }
        final String stem = p.basenameWithoutExtension(source.path);
        target = File(
          p.join(
            destination.path,
            '$stem.${_now().microsecondsSinceEpoch}.json',
          ),
        );
      }
      await source.rename(target.path);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  static bool _validPlan(LegacyDownloadPlan plan) =>
      plan.id.trim().isNotEmpty &&
      plan.seriesTitle.trim().isNotEmpty &&
      plan.torrentTitle.trim().isNotEmpty;

  static String _legacyPlanStage(LegacyDownloadPlan plan) {
    if (plan.status == LegacyDownloadPlan.statusImported) {
      return VideoDownloadJobStage.scrape;
    }
    // 旧 JSON 的 importInProgress 可能恰好停在“DB 尚未提交”的崩溃窗口，v78
    // 又没有可从 JSON 恢复的绝对文件列表。统一从 download 对账后端文件，再走
    // legacy（不整理）导入，既不丢原路径也不会在 import 阶段凭空失败。
    return VideoDownloadJobStage.download;
  }

  static String _legacyPlanLifecycle(LegacyDownloadPlan plan) {
    switch (plan.status) {
      case LegacyDownloadPlan.statusImported:
        return VideoDownloadJobLifecycle.completed;
      case LegacyDownloadPlan.statusFailed:
        return VideoDownloadJobLifecycle.failed;
      default:
        return VideoDownloadJobLifecycle.active;
    }
  }

  static int _nonNegativeTimestamp(int value) => value < 0 ? 0 : value;

  static String? _nonEmpty(String? value) {
    final String? trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  static String _stableFingerprint(String input) =>
      'legacy-unbound:${sha256.convert(utf8.encode(input))}';

  static String _legacySubtitleId(
    String jobId,
    int index,
    LegacyPlanSubtitle subtitle,
  ) =>
      'legacy-subtitle:${sha256.convert(utf8.encode('$jobId|$index|${subtitle.fileName}|${subtitle.stagedPath}'))}';

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (int index = 0; index < a.length; index++) {
      if (a[index] != b[index]) return false;
    }
    return true;
  }
}

/// 一条旧计划落定的后端绑定（后端实例身份 + 种子 id + 外接后端报告的保存目录）。
final class _LegacyTorrentBinding {
  const _LegacyTorrentBinding({
    required this.identity,
    required this.backendTaskId,
    this.observedSavePath,
  });

  final VideoDownloadBackendIdentity identity;
  final String backendTaskId;
  final String? observedSavePath;
}

/// [VideoDownloadLegacyImportStep.apply] 里落定的后端绑定。
final class _LegacyBackendBinding {
  const _LegacyBackendBinding({
    required this.label,
    required this.identity,
    required this.category,
    required this.bindsPlansDirectly,
  });

  /// 写进账本 detail 的后端种类。
  final String label;

  /// 后端实例身份（没有可用后端时为 null）。
  final VideoDownloadBackendIdentity? identity;

  /// 当前配置的投放分类。
  final String category;

  /// 订阅的投放分类：有后端身份且分类非空才有（否则订阅服务判绑定不完整）。
  String? get subscriptionCategory {
    final String trimmed = category.trim();
    return identity == null || trimmed.isEmpty ? null : trimmed;
  }

  /// 内置引擎：旧计划按安装身份 + infohash 直接绑定，不现连核对。
  final bool bindsPlansDirectly;
}

/// 一条旧订阅的版本规则（来自旧 JSON，或 v182 导入器写进 `filterJson` 的同一批字段），
/// 换算成新订阅服务的形态。
final class _LegacySubscriptionRules {
  const _LegacySubscriptionRules({
    required this.releaseGroup,
    required this.resolution,
    required this.trustedOnly,
    required this.nyaaCategory,
    required this.jimakuPin,
    required this.startAfterEpisode,
  });

  factory _LegacySubscriptionRules.fromRecord(
    LegacyDownloadSubscription subscription,
  ) => _LegacySubscriptionRules(
    releaseGroup: subscription.releaseGroup,
    resolution: subscription.resolution,
    trustedOnly: subscription.trustedOnly,
    nyaaCategory: subscription.category,
    jimakuPin: _jimakuPin(
      subscription.jimakuEntryId,
      subscription.jimakuLanguage,
    ),
    startAfterEpisode: subscription.startAfterEpisode,
  );

  /// v182 导入器的 `filterJson`：`releaseGroup` / `resolution` / `trustedOnly` /
  /// `nyaaCategory` / `jimakuEntryId`（逐字段对应旧 JSON）。读不出的字段按缺失处理，
  /// 由订阅服务的校验判出来、停用并写明原因。
  factory _LegacySubscriptionRules.fromLegacyRow(
    VideoDownloadSubscriptionRow row,
  ) {
    Map<dynamic, dynamic> raw = const <String, Object?>{};
    try {
      final Object? decoded = jsonDecode(row.filterJson);
      if (decoded is Map) raw = decoded;
    } on FormatException {
      // 坏 JSON：下面的字段全按缺失处理。
    }
    String? text(String key) {
      final Object? value = raw[key];
      return value is String && value.trim().isNotEmpty ? value.trim() : null;
    }

    return _LegacySubscriptionRules(
      releaseGroup: text('releaseGroup') ?? '',
      resolution: text('resolution'),
      trustedOnly: raw['trustedOnly'] == true,
      nyaaCategory: text('nyaaCategory') ?? '',
      jimakuPin: _jimakuPin(
        raw['jimakuEntryId'] is int ? raw['jimakuEntryId'] as int : null,
        text('jimakuLanguage'),
      ),
      startAfterEpisode: row.startAfterEpisode,
    );
  }

  final String releaseGroup;

  /// null = 旧版的「任意分辨率」。
  final String? resolution;
  final bool trustedOnly;

  /// 旧版投给 Nyaa 搜索的分类参数（`1_0` 之类）。
  final String nyaaCategory;

  /// 旧订阅钉的 Jimaku 条目 + 语言，原样成为新订阅的字幕条目钉选（v185
  /// `subtitle_pin_json`，拍板台 `design-b3-n1-jimaku-pin`）；订阅派生的每一集继承它。
  final VideoDownloadSubtitlePin? jimakuPin;

  static VideoDownloadSubtitlePin? _jimakuPin(int? entryId, String? language) =>
      entryId == null
      ? null
      : VideoDownloadSubtitlePin(
          provider: VideoSubtitlePinProvider.jimaku,
          entryId: '$entryId',
          language: language,
        );

  /// 旧版语义：只要**这一集之后**的集（`episode <= anchor` 跳过）。
  final int? startAfterEpisode;

  /// 新订阅服务的版本规则 JSON。旧版的「任意分辨率」在 Nyaa 严格规则里表达不了
  /// （订阅服务要求分辨率或画质），不写、由校验判 `nyaaRulesIncomplete`。旧版的分类是
  /// 搜索范围：`<大类>_0`（整个大类）不是对候选的精确约束，不写；具体子类按候选的
  /// 分类精确匹配，与新建订阅写 `category` 同一形态。
  String get filterJson {
    final String group = releaseGroup.trim();
    final String? res = resolution?.trim();
    final String category = nyaaCategory.trim();
    return jsonEncode(<String, Object>{
      'strict': true,
      if (group.isNotEmpty) 'releaseGroup': group,
      if (res != null && res.isNotEmpty) 'resolution': res,
      'trustedOnly': trustedOnly,
      if (category.isNotEmpty && !RegExp(r'^\d+_0$').hasMatch(category))
        'category': category,
    });
  }

  /// `library` 订阅按「从这一集开始」解释（`episode < start` 跳过），旧版是「这一集之后」：
  /// 换算 +1，命中范围不变。
  int? get libraryStartEpisode {
    final int? anchor = startAfterEpisode;
    return anchor == null ? null : anchor + 1;
  }

  /// 旧版钉了 Jimaku 条目 = 要字幕：按新管线的「尽力」字幕下载，只在钉的条目里找
  /// （[jimakuPin]）。没钉就不下字幕，与旧版一致。
  String get subtitlePolicy => jimakuPin != null ? 'bestEffort' : 'none';
}

/// 一条旧订阅的导入结果。
final class _LegacySubscriptionImport {
  const _LegacySubscriptionImport({required this.items, required this.issue});

  /// 写入的已处理集数。
  final int items;

  /// 停用原因（能跑时为 null）。
  final VideoDownloadSubscriptionConfigIssue? issue;
}

/// 还拥有种子、却没有任务行的旧计划的种子 hash（小写）：`plans/` 里还没导入的，加上
/// `legacy_import_quarantine/plans/` 里内容坏、导不进来的。
///
/// 宿主步骤 `n1/legacy_plans_final` 提交之前，`plans/` 里的计划是它们种子的所有者：resume
/// 保留集合必须并上它们，否则内置引擎恢复时把这些种子的 `.resume` 当孤儿剪掉。步骤完成后
/// 导入了的已归档（种子归任务行管），内容坏的进了隔离区、只留一条报告行——它们的种子
/// 没有任何任务行认领，同样要保留，直到用户处理掉隔离区里的文件。
///
/// 按文件名取，不读内容：v182 的计划仓库把计划写成 `plans/<id>.json`，id 就是 infohash；
/// 隔离时撞名会加时间戳（`<id>.<微秒>.json`），所以取第一个 `.` 之前的部分。读不出（被
/// 占用）或内容坏的计划同样可能拥有种子——保留集合只能多不能少（多保留一个 `.resume`
/// 无害，剪错一个就丢了续传）。
Future<Set<String>> pendingLegacyPlanTorrentIds(Directory baseDirectory) async {
  final Set<String> ids = <String>{};
  for (final String directory in <String>[
    p.join(baseDirectory.path, _LegacyFileKind.plans.directoryName),
    p.join(
      baseDirectory.path,
      _LegacyFileDestination.quarantine.directoryName,
      _LegacyFileKind.plans.directoryName,
    ),
  ]) {
    final Directory plans = Directory(directory);
    if (!await plans.exists()) continue;
    await for (final FileSystemEntity entity in plans.list()) {
      if (entity is! File ||
          p.extension(entity.path).toLowerCase() != '.json') {
        continue;
      }
      final String id = p.basename(entity.path).split('.').first.trim();
      if (id.isNotEmpty) ids.add(id.toLowerCase());
    }
  }
  return ids;
}
