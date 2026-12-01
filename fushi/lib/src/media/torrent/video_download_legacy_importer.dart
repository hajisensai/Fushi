/// 宿主步骤 `n1/legacy_plans_final`（设计 2026-12-01 batch3 §2.5 H4 / §3.11）：
/// 旧版（v182 及以前）留在 `<下载数据根>/plans/*.json` 与 `subscriptions/*.json` 里的
/// 番剧下载计划 / 订阅最后导入一次，进 `video_download_jobs` / `video_download_subscriptions`。
///
/// 写这两种文件的代码已全部删除，本步骤只为 v182 → v183 这一跳存在：由 app 的宿主步骤
/// 执行器在开库之后、任何媒体服务启动之前无条件执行（不受「浏览」模块门控制），完成后
/// 账本 `schema_migration_segments`（`kind = host`）记一行，此后不再导入；下一个正式版
/// 连同 `legacy_download_records.dart` 一起删除。
///
/// 崩溃纪律（[FileHostStep]）：
///
/// 1. [prepare]：只读——解码全部 JSON，外接后端的计划现连后端核对 hash / 标题 / 分类。
/// 2. [apply]：在执行器开的账本事务里写全部任务 / 订阅 / 损坏文件报告（一个事务，全有或
///    全无；任务 id 由旧 id 派生，重做时已有的行跳过）。
/// 3. [finish]：把 JSON 挪进 `legacy_import_archive/`，损坏的挪进 `legacy_import_quarantine/`。
///    幂等：已完成的步骤每次启动都会再调一次，把上次没挪完的挪完。
///
/// 在 [apply] 提交之前，`plans/` 里还没导入的计划仍是它们种子的所有者：resume 保留集合
/// 必须把它们算进去（[pendingLegacyPlanTorrentIds]），否则内置引擎恢复时会把这些种子的
/// `.resume` 当孤儿剪掉。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:drift/drift.dart' show Value;
import 'package:fushi/src/media/torrent/legacy_download_records.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_engine/media/torrent/anime_download_config.dart';
import 'package:fushi_engine/media/video/download/video_download_backend_identity.dart';
import 'package:path/path.dart' as p;

/// 外接后端（qBittorrent / 下载设备）上核对到的旧计划种子。只含可持久化的非机密身份。
class LegacyTorrentBinding {
  const LegacyTorrentBinding({
    required this.torrentHash,
    required this.title,
    required this.category,
    required this.backendKind,
    required this.fingerprint,
    this.backendTaskId,
    this.backendProfileId,
    this.observedSavePath,
  });

  final String torrentHash;
  final String title;
  final String category;
  final String backendKind;
  final String fingerprint;
  final String? backendTaskId;
  final String? backendProfileId;
  final String? observedSavePath;
}

/// 拿去外接后端核对的旧计划身份（hash = 旧计划 id）。
class LegacyTorrentProbe {
  const LegacyTorrentProbe({
    required this.torrentHash,
    required this.title,
    required this.category,
  });

  final String torrentHash;
  final String title;
  final String category;
}

/// 外接后端的现连核对：在后端上按 [LegacyTorrentProbe] 找种子，找不到返回 null。
typedef LegacyTorrentMatcher =
    Future<LegacyTorrentBinding?> Function(LegacyTorrentProbe probe);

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

/// 外接后端（qBittorrent / 下载设备）：实例身份由配置算出，旧计划逐条现连核对。
final class LegacyExternalDownloadBackend extends LegacyDownloadBackend {
  const LegacyExternalDownloadBackend({
    required this.config,
    required this.identity,
    required this.matcher,
  });

  /// 当前下载配置（订阅的投放分类取它的 `category`）。
  final QbConnectionConfig config;

  /// 配置对应的后端实例身份。
  final VideoDownloadBackendIdentity identity;

  /// 现连核对（[LegacyExternalDownloadBackend] 只在 [VideoDownloadLegacyImportStep.prepare] 里用）。
  final LegacyTorrentMatcher matcher;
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
  backendUnconfirmed,
  missingReference,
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

  /// 外接后端核对到的绑定（内置引擎 / 无后端时为 null）。
  LegacyTorrentBinding? externalBinding;

  bool get corrupt => plan == null && subscription == null;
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
    this.onIssue,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       super(V183HostStepId.n1LegacyPlansFinal);

  /// 下载数据根（`AppStorageArea.animeDownloads`），`plans/` 与 `subscriptions/` 在它下面。
  final Directory baseDirectory;

  /// 这一跳的下载后端（[prepare] 里解析一次）。
  final LegacyDownloadBackendResolver resolveBackend;

  /// 导入过程中发现的问题（损坏文件、绑不上后端、引用丢失、归档失败）。宿主记日志；
  /// 需要用户处理的那几类同时以 needsAttention 任务 / 订阅留在面板里。
  final void Function(LegacyImportIssue issue)? onIssue;

  final DateTime Function() _now;

  _PreparedLegacyImport? _prepared;

  @override
  Future<void> prepare() async {
    final List<_PreparedLegacyFile> files = <_PreparedLegacyFile>[
      for (final _LegacyFileKind kind in _LegacyFileKind.values)
        ...await _readDirectory(kind),
    ];
    if (files.isEmpty) {
      _prepared = const _PreparedLegacyImport(
        files: <_PreparedLegacyFile>[],
        backend: LegacyUnavailableDownloadBackend(),
      );
      return;
    }
    final LegacyDownloadBackend backend = await resolveBackend();
    if (backend is LegacyExternalDownloadBackend) {
      for (final _PreparedLegacyFile file in files) {
        final LegacyDownloadPlan? plan = file.plan;
        if (plan == null) continue;
        file.externalBinding = await _confirmExternalBinding(
          plan,
          backend.matcher,
        );
      }
    }
    _prepared = _PreparedLegacyImport(files: files, backend: backend);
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

    final _LegacyBackendBinding backend = await _bindBackend(
      db,
      prepared.backend,
    );
    int importedPlans = 0;
    int importedSubscriptions = 0;
    int importedSubscriptionItems = 0;
    int alreadyImported = 0;
    int quarantined = 0;
    for (final _PreparedLegacyFile file in prepared.files) {
      final LegacyDownloadPlan? plan = file.plan;
      final LegacyDownloadSubscription? subscription = file.subscription;
      if (plan != null) {
        final bool inserted = await _importPlan(db, file, plan, backend, issue);
        inserted ? importedPlans++ : alreadyImported++;
      } else if (subscription != null) {
        final int? items = await _importSubscription(
          db,
          file,
          subscription,
          backend,
          issue,
        );
        if (items == null) {
          alreadyImported++;
        } else {
          importedSubscriptions++;
          importedSubscriptionItems += items;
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
    issues.forEach(_report);
    return <String, Object?>{
      'backend': backend.label,
      'importedPlans': importedPlans,
      'importedSubscriptions': importedSubscriptions,
      'importedSubscriptionItems': importedSubscriptionItems,
      'alreadyImported': alreadyImported,
      'quarantined': quarantined,
      if (issues.isNotEmpty)
        'issues': <Map<String, Object?>>[
          for (final LegacyImportIssue value in issues) value.toJson(),
        ],
    };
  }

  /// 归档已导入的 JSON、隔离损坏的 JSON。不依赖 [prepare] 的快照：步骤已完成时每次
  /// 启动只调本方法，按目录现状把剩下的挪完——写这两种文件的代码已删光，此刻还在原处的
  /// 文件都已被 [apply] 处理过（解码得出的已入库，解码不出的已留了报告行）。
  @override
  Future<void> finish() async {
    for (final _LegacyFileKind kind in _LegacyFileKind.values) {
      for (final File file in await _listJson(kind)) {
        final bool decodable = await _decode(kind, file) != null;
        final bool moved = await _moveAfterCommit(
          file,
          Directory(
            p.join(
              baseDirectory.path,
              decodable ? 'legacy_import_archive' : 'legacy_import_quarantine',
              kind.directoryName,
            ),
          ),
        );
        if (!moved) {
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
    _prepared = null;
  }

  void _report(LegacyImportIssue issue) => onIssue?.call(issue);

  Future<List<_PreparedLegacyFile>> _readDirectory(_LegacyFileKind kind) async {
    final List<_PreparedLegacyFile> prepared = <_PreparedLegacyFile>[];
    for (final File file in await _listJson(kind)) {
      final Object? decoded = await _decode(kind, file);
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

  /// 解码一个旧文件：计划 → [LegacyDownloadPlan]，订阅 → [LegacyDownloadSubscription]；
  /// 读不出、不是 JSON 对象或缺身份字段返回 null。
  static Future<Object?> _decode(_LegacyFileKind kind, File file) async {
    final Map<dynamic, dynamic>? raw = await _readJsonMap(file);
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
    final String created = generateVideoDownloadInstallationId();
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
    final String? discoveryKind = switch (plan.contentKind) {
      LegacyDownloadPlan.kindBook => 'novel',
      LegacyDownloadPlan.kindAudiobook => 'audiobook',
      LegacyDownloadPlan.kindGame => 'game',
      _ => null,
    };
    final LegacyTorrentBinding? binding = backend.bindsPlansDirectly
        ? LegacyTorrentBinding(
            torrentHash: hash,
            title: plan.torrentTitle.trim(),
            category: plan.qbCategory,
            backendKind: backend.identity!.kind,
            backendProfileId: backend.identity!.profileId,
            fingerprint: backend.identity!.fingerprint,
            backendTaskId: hash,
          )
        : file.externalBinding;
    final List<String> attentionReasons = <String>[];
    if (binding == null) {
      attentionReasons.add(
        'needsAttention: backend torrent was not confirmed by hash, title, '
        'and category',
      );
      issue(
        LegacyImportIssueKind.backendUnconfirmed,
        file.fileName,
        'legacy backend binding requires matching hash/title/category',
      );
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
        mediaKind: discoveryKind ?? 'tv',
        discoveryCategory: Value<String?>(
          discoveryKind == null ? 'anime' : null,
        ),
        title: plan.seriesTitle.trim(),
        coverUrl: Value<String?>(_nonEmpty(plan.coverUrl)),
        backendKind: _nonEmpty(binding?.backendKind) ?? 'legacy',
        backendTaskId: Value<String?>(_nonEmpty(binding?.backendTaskId)),
        backendProfileId: Value<String?>(_nonEmpty(binding?.backendProfileId)),
        fingerprint:
            _nonEmpty(binding?.fingerprint) ??
            _stableFingerprint('plan|${plan.id}|${plan.qbCategory}'),
        category: Value<String?>(_nonEmpty(plan.qbCategory)),
        collectionId: Value<int?>(collectionId),
        organizationPolicy: Value<String>(
          discoveryKind == null ? 'legacy' : 'discovery-$discoveryKind',
        ),
        subtitlePolicy: Value<String>(
          discoveryKind != null ||
                  plan.subtitleStatus == LegacyDownloadPlan.subtitleNone
              ? 'none'
              : 'bestEffort',
        ),
        observedSavePath: Value<String?>(_nonEmpty(binding?.observedSavePath)),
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
          stagedPath: Value<String?>(subtitle.stagedPath),
          status: const Value<String>(VideoDownloadJobSubtitleStatus.staged),
          createdAt: importedAt,
          updatedAt: importedAt,
        ),
      );
    }
    return true;
  }

  /// 写一条旧订阅与它处理过的集；已有同 id 的订阅返回 null，否则返回写入的集数。
  ///
  /// 旧订阅从不绑定某个后端实例：旧版每次检查都按「当前配置」取后端与投放分类。
  /// 这一跳的当前配置就是它下一次检查会用的那一个，所以按它绑定是原样保留；没有可用
  /// 后端时保留为停用 + needsAttention。
  Future<int?> _importSubscription(
    FushiDatabase db,
    _PreparedLegacyFile file,
    LegacyDownloadSubscription subscription,
    _LegacyBackendBinding backend,
    void Function(LegacyImportIssueKind, String, String) issue,
  ) async {
    final String subscriptionId = 'legacy-sub:${subscription.id}';
    if (await db.getVideoDownloadSubscription(subscriptionId) != null) {
      return null;
    }
    final String? category = _nonEmpty(backend.category);
    final VideoDownloadBackendIdentity? identity = category == null
        ? null
        : backend.identity;
    if (identity == null) {
      issue(
        LegacyImportIssueKind.backendUnconfirmed,
        file.fileName,
        'legacy subscription needs a configured backend binding',
      );
    }
    final int createdAt = _nonNegativeTimestamp(subscription.createdAtMs);
    final bool enabled = subscription.enabled && identity != null;
    final Map<String, Object?> filters = <String, Object?>{
      'strict': true,
      'releaseGroup': subscription.releaseGroup,
      'resolution': subscription.resolution,
      'trustedOnly': subscription.trustedOnly,
      'nyaaCategory': subscription.category,
      'jimakuEntryId': subscription.jimakuEntryId,
      'jimakuEntryName': subscription.jimakuEntryName,
      'jimakuLanguage': subscription.jimakuLanguage,
    };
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
        filterJson: Value<String>(jsonEncode(filters)),
        mode: const Value<String>('ongoing'),
        startAfterEpisode: Value<int?>(subscription.startAfterEpisode),
        backendKind: identity?.kind ?? 'legacy',
        backendProfileId: Value<String?>(identity?.profileId),
        fingerprint:
            identity?.fingerprint ??
            _stableFingerprint('subscription|${subscription.id}'),
        category: Value<String?>(identity == null ? null : category),
        organizationPolicy: const Value<String>('legacy'),
        subtitlePolicy: Value<String>(
          subscription.jimakuEntryId == null ? 'none' : 'required',
        ),
        enabled: Value<bool>(enabled),
        nextCheckAt: enabled
            ? Value<int?>(_now().millisecondsSinceEpoch)
            : const Value<int?>(null),
        lastCheckedAt: Value<int?>(subscription.lastCheckedAtMs),
        lastMatchedAt: Value<int?>(subscription.lastMatchedAtMs),
        lastError: Value<String?>(
          identity == null
              ? 'needsAttention: legacy subscription backend is unbound'
              : _safeLegacySubscriptionError(subscription.lastError),
        ),
        createdAt: createdAt,
        updatedAt: createdAt,
      ),
    );
    final List<int> episodes = subscription.processedEpisodes.toList()..sort();
    for (final int episode in episodes) {
      final String logicalItemKey = _episodeKey(episode);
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
    return episodes.length;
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
        organizationPolicy: const Value<String>('legacy'),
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

  /// 外接后端上核对旧计划：hash、标题、分类三者都对上才绑定。旧记录自己的分类就是它的
  /// 事实，不要求它等于**当前配置**的分类（BUG-1879）。核对失败（连不上、没找到）按
  /// 「没绑上」导入，任务标 needsAttention。
  static Future<LegacyTorrentBinding?> _confirmExternalBinding(
    LegacyDownloadPlan plan,
    LegacyTorrentMatcher matcher,
  ) async {
    final LegacyTorrentBinding? candidate;
    try {
      candidate = await matcher(
        LegacyTorrentProbe(
          torrentHash: plan.id,
          title: plan.torrentTitle,
          category: plan.qbCategory,
        ),
      );
    } on Exception {
      return null;
    }
    if (candidate == null ||
        candidate.backendKind.trim().isEmpty ||
        candidate.fingerprint.trim().isEmpty ||
        candidate.torrentHash.trim().toLowerCase() !=
            plan.id.trim().toLowerCase() ||
        candidate.title.trim() != plan.torrentTitle.trim() ||
        candidate.category.trim() != plan.qbCategory.trim()) {
      return null;
    }
    return candidate;
  }

  static Future<Map<dynamic, dynamic>?> _readJsonMap(File file) async {
    try {
      final Object? decoded = jsonDecode(await file.readAsString());
      return decoded is Map ? decoded : null;
    } on FormatException {
      return null;
    } on FileSystemException {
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

  static String? _safeLegacySubscriptionError(String? value) =>
      value == null || value.trim().isEmpty
      ? null
      : 'legacy subscription previously reported an error';

  static String _stableFingerprint(String input) =>
      'legacy-unbound:${sha256.convert(utf8.encode(input))}';

  static String _legacySubtitleId(
    String jobId,
    int index,
    LegacyPlanSubtitle subtitle,
  ) =>
      'legacy-subtitle:${sha256.convert(utf8.encode('$jobId|$index|${subtitle.fileName}|${subtitle.stagedPath}'))}';

  static String _episodeKey(int episode) =>
      'S01E${episode.toString().padLeft(2, '0')}';

  static bool _sameBytes(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (int index = 0; index < a.length; index++) {
      if (a[index] != b[index]) return false;
    }
    return true;
  }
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

  /// 订阅的投放分类（当前配置）。
  final String category;

  /// 内置引擎：旧计划按安装身份 + infohash 直接绑定，不现连核对。
  final bool bindsPlansDirectly;
}

/// `plans/` 里还没导入的旧计划的种子 hash（旧计划 id 就是 infohash，小写）。
///
/// 宿主步骤 `n1/legacy_plans_final` 提交之前，这些计划是它们种子的所有者：resume 保留
/// 集合必须并上它们，否则内置引擎恢复时把这些种子的 `.resume` 当孤儿剪掉。步骤完成后
/// 文件已归档，这里返回空集合；损坏、读不出的文件没有可信的 hash，不计入。
Future<Set<String>> pendingLegacyPlanTorrentIds(Directory baseDirectory) async {
  final Directory plans = Directory(p.join(baseDirectory.path, 'plans'));
  if (!await plans.exists()) return const <String>{};
  final Set<String> ids = <String>{};
  await for (final FileSystemEntity entity in plans.list()) {
    if (entity is! File || p.extension(entity.path).toLowerCase() != '.json') {
      continue;
    }
    final Object? plan = await VideoDownloadLegacyImportStep._decode(
      _LegacyFileKind.plans,
      entity,
    );
    if (plan is LegacyDownloadPlan) ids.add(plan.id.trim().toLowerCase());
  }
  return ids;
}
