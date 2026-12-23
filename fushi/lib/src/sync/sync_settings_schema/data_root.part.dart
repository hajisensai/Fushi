// TODO-935 E2/E3: 「数据存储位置」设置项 —— 显示当前数据根、触发已实现的
// DataRootMigrator 迁移、迁移成功后自动重启。桌面：选任意新目录（documents + support
// 一起搬）。Android：书库根在内部 `app_flutter` 与外部 `Android/data/<包名>/files/data`
// 之间切换（数据库留在内部）。iOS 沙箱固定，整个 section 不显示。
part of '../sync_settings_schema.dart';

/// 迁移触发前的纯校验：用户挑的新目录是否是一个可接受的迁移目标。把判定从 UI 抽出
/// 来便于单测（真正的搬移/回滚仍由 [DataRootMigrator] 负责，它内部还会再做一次更严
/// 的校验 + 失败回滚）。返回 null 表示可接受；否则返回一个枚举原因，UI 据此选文案。
enum DataRootTargetRejection {
  /// 新目录等于（或位于）当前 documents/support 根：自我迁移，拒绝。
  insideCurrentRoot,

  /// 目标已派生出非空的 documents/support 子树：不覆盖已有数据。
  targetNotEmpty,

  /// TODO-1182：目标是应用安装目录（含正在运行的 exe）或其祖先目录：拒绝（否则迁移失败
  /// 回滚会试图删掉含运行程序的整个安装目录，删不掉、留半状态）。
  containsExecutable,
}

/// 纯函数：在不触碰文件系统搬移的前提下判断 [target] 是否可作为迁移目标。
/// [existsAndHasFiles] 注入目录是否存在且含文件的判定（生产传真实 FS 探测，测试传
/// 桩）。support 根另问 [supportHasData]：那里的平台固定项不算数据。
///
/// BUG-1115：[sharedDocumentsRoot] 为真表示 [oldDocumentsRoot] 是**共享**的平台
/// `Documents`（老安装的扁平布局）。此时迁移是白名单选择性搬移，把新根设在它下面的一个
/// 非白名单子目录（典型：`Documents\Fushi`，即用户把散落的 16 个目录收进自己的子目录）
/// 是安全的，不再按 [DataRootTargetRejection.insideCurrentRoot] 一刀切拒绝。
DataRootTargetRejection? validateDataRootTarget({
  required DataRootMigrationTarget target,
  required String oldDocumentsRoot,
  required String oldSupportRoot,
  required bool Function(String absolutePath) existsAndHasFiles,
  bool Function(String absolutePath) supportHasData = dataRootSupportHasData,
  String? executablePath,
  bool sharedDocumentsRoot = false,
}) {
  final String canonNew = p.canonicalize(target.pickedPath);
  final String canonDocs = p.canonicalize(oldDocumentsRoot);
  final String canonSupport = p.canonicalize(oldSupportRoot);
  final bool nestedInSharedDocuments =
      sharedDocumentsRoot &&
      AppPaths.isSafeNestedTargetInSharedDocuments(
        sharedDocumentsRoot: oldDocumentsRoot,
        newDataRoot: target.pickedPath,
      );
  if (canonNew == canonDocs ||
      canonNew == canonSupport ||
      (p.isWithin(canonDocs, canonNew) && !nestedInSharedDocuments) ||
      p.isWithin(canonSupport, canonNew)) {
    return DataRootTargetRejection.insideCurrentRoot;
  }
  // TODO-1182：拒绝安装目录（含正在运行的 exe）及其祖先目录。`isWithin(newRoot, exe)` 为真
  // 即 exe 落在 newRoot 内 → newRoot 是 exe 所在目录或其祖先。生产传 Platform.resolvedExecutable。
  if (executablePath != null && executablePath.trim().isNotEmpty) {
    if (p.isWithin(canonNew, p.canonicalize(executablePath))) {
      return DataRootTargetRejection.containsExecutable;
    }
  }
  if (existsAndHasFiles(target.documentsRoot.path)) {
    return DataRootTargetRejection.targetNotEmpty;
  }
  // BUG-1188：默认位置的 support 根可能就是当前 support 根本身（里面当然有数据），交给引擎
  // 的 `DataRootMigrator._validateTarget` 判。
  if (!target.isDefaultLocation && supportHasData(target.supportRoot.path)) {
    return DataRootTargetRejection.targetNotEmpty;
  }
  return null;
}

/// [path] 作为目标 support 根时，里面有没有真正的数据。与引擎校验同一判据：只剩平台固定项
/// （以前用过的位置里，旧版误搬后没移走的日志、安装包……）不算，那样的目录可以再迁回去
/// （BUG-6373）。
bool dataRootSupportHasData(String path) {
  final Directory dir = Directory(path);
  if (!dir.existsSync()) return false;
  // followLinks: false：用户挑的目录可能含 ACL 全拒的 junction（TODO-1226）。
  return dir
      .listSync(followLinks: false)
      .where(
        (FileSystemEntity e) =>
            !DataRootMigrator.staysInSupportRoot(p.basename(e.path)),
      )
      .any(
        (FileSystemEntity e) =>
            e is File ||
            (e is Directory && listTreeSync(e.path).any((e) => e is File)),
      );
}

/// TODO-1182：迁移失败视图「重启」按钮触发的重启。桌面 `supportsRestart==true` → 拉新进程
/// 回到**未改变**的旧根重新初始化（pref 未写、数据已回滚）；不支持/失败则退出让用户手动重开
/// （数据安全，仅需重启）。抽成顶层函数供 `main.dart` 注入为失败视图 `onRestart`。
Future<void> dataRootMigrationRestart(AppModel appModel) async {
  if (!await UserExitGate.confirmExit()) return;
  final PlatformLifecycleService lifecycle =
      appModel.platformServices.lifecycle;
  if (lifecycle.supportsRestart) {
    try {
      await lifecycle.restartApp();
      return;
    } catch (e) {
      debugPrint('DataRoot migrate: 失败视图重启也失败: $e');
    }
  }
  // 经生命周期服务退出（退出协调器标 clean），不裸 exit：否则下次启动误报闪退。
  await lifecycle.exitApp();
}

/// 一次数据根迁移的计划：用户挑的目录已解析成迁移目标并通过触发前校验，还没动任何
/// 文件。设置页「更改位置」与控制通道 `storage migrate` 共用（[planDataRootMigration]
/// → 确认 → [runDataRootMigration]）。
class DataRootMigrationPlan {
  const DataRootMigrationPlan({
    required this.picked,
    required this.target,
    required this.oldDocumentsRoot,
    required this.oldSupportRoot,
    required this.sharedDocumentsRoot,
  });

  /// 用户挑的目录（原样）。
  final String picked;

  /// 解析后的迁移目标（documents / support 两个根）。
  final DataRootMigrationTarget target;
  final String oldDocumentsRoot;
  final String oldSupportRoot;

  /// 旧 documents 根是否就是共享的平台 `Documents`（老安装的扁平布局）。
  final bool sharedDocumentsRoot;
}

/// 迁移开始前就失败（解析失败 / 目标不合法 / macOS 授权失败）：此时数据库还开着、
/// 文件一个没动，[message] 是给用户看的原因。
class DataRootMigrationPrecheckFailure implements Exception {
  const DataRootMigrationPrecheckFailure(this.message, {this.rejection});

  final String message;

  /// 触发前校验的拒绝原因；解析 / 授权失败时为 null。
  final DataRootTargetRejection? rejection;

  @override
  String toString() => message;
}

/// [runDataRootMigration] 的结局（成功且自动重启时进程通常已退出，拿不到返回值）。
enum DataRootMigrationRunOutcome {
  /// 迁移成功，已发起自动重启。
  restarting,

  /// 迁移成功，但没能自动重启：遮罩停在终态提示用户手动重开。
  restartFailed,

  /// 迁移成功，但有要用户看的事（旧位置还留着文件、有链接没改成）：遮罩停在完成态列出它们，
  /// 等用户看完点重启。
  awaitingRestart,

  /// 迁移失败：数据已由引擎回滚，遮罩切到失败态（重启回到旧根）。
  failed,
}

/// 解析 [picked] 并做触发前校验，返回迁移计划；不合法抛
/// [DataRootMigrationPrecheckFailure]。
Future<DataRootMigrationPlan> planDataRootMigration({
  required AppModel appModel,
  required String picked,
}) async {
  final String oldDocs = appModel.appDirectory.path;
  final String oldSupport = appModel.databaseDirectory.path;

  // TODO-1226：旧 documents 根是否就是**共享的平台 Documents**（老安装的扁平布局）：共享
  // 根只按白名单搬自有顶层项。判据只有一份（[AppPaths.documentsRootIsSharedPlatformDocuments]），
  // 开库根表给 documents 根登记作用域用的也是它——「哪些文件随根走」在库与磁盘上必须一致。
  //
  // BUG-1115：这个判定必须在**校验之前**拿到——共享根下的非白名单子目录
  // （`Documents\Fushi`）是合法目标，校验要据此放行。
  final bool sharedDocumentsRoot =
      await AppPaths.documentsRootIsSharedPlatformDocuments();
  // BUG-1188：把用户挑的目录解析成迁移目标。挑中默认位置（`<Documents>\Fushi` 或
  // `<Documents>\Fushi\data`；存量安装容器为 `Hibiki`）时归一化成「与全新安装同形」：
  // documents 根落 `<Documents>\Fushi\data`、DB 留在平台固定落点。旧实现无条件按
  // `<picked>/documents` + `<picked>/support` 派生，用户照文档指引整理完就得到
  // 第三种布局（DB 还被拖进文档目录）。
  final DataRootMigrationTarget target;
  try {
    final Directory defaultDocs = await AppPaths.defaultLocationDocumentsRoot();
    final Directory platformSupport =
        await AppPaths.platformSupportRootDirectory();
    target = resolveDataRootMigrationTarget(
      pickedRoot: picked,
      defaultDocumentsRoot: defaultDocs.path,
      platformSupportRoot: platformSupport.path,
    );
  } catch (e, stack) {
    ErrorLogService.instance.logFatal(
      'DataRootMigration.resolveTarget',
      e,
      stack,
    );
    throw DataRootMigrationPrecheckFailure(
      t.data_storage_migrate_failed(message: e.toString()),
    );
  }

  // 触发前纯校验：自我迁移 / 目标非空，直接报错，不进确认弹窗。
  final DataRootTargetRejection? rejection = validateDataRootTarget(
    target: target,
    oldDocumentsRoot: oldDocs,
    oldSupportRoot: oldSupport,
    existsAndHasFiles: _DataRootWidgetState._dirExistsAndHasFiles,
    executablePath: Platform.resolvedExecutable,
    sharedDocumentsRoot: sharedDocumentsRoot,
  );
  if (rejection != null) {
    throw DataRootMigrationPrecheckFailure(
      _DataRootWidgetState._rejectionMessage(rejection),
      rejection: rejection,
    );
  }
  return DataRootMigrationPlan(
    picked: picked,
    target: target,
    oldDocumentsRoot: oldDocs,
    oldSupportRoot: oldSupport,
    sharedDocumentsRoot: sharedDocumentsRoot,
  );
}

/// 执行 [plan]：建 macOS 授权（失败抛 [DataRootMigrationPrecheckFailure]，此时什么都
/// 没动）→ [onStarted] → 迁移遮罩上屏 → 关运行时资源 → 搬移 → [onMigrated] → 自动重启。
/// 搬移失败不抛：遮罩切到失败态，返回 [DataRootMigrationRunOutcome.failed]。
Future<DataRootMigrationRunOutcome> runDataRootMigration({
  required AppModel appModel,
  required DataRootMigrationPlan plan,
  void Function()? onStarted,
  void Function()? onMigrated,
}) async {
  final String picked = plan.picked;
  final DataRootMigrationTarget target = plan.target;
  final bool sharedDocumentsRoot = plan.sharedDocumentsRoot;
  // 默认位置不需要 macOS 安全域书签（平台固定落点 + 应用自己的 Documents 容器，沙箱本就
  // 可访问）；提交时反而要把可能存在的旧书签清掉。
  final String? macOSBookmark;
  try {
    macOSBookmark = target.isDefaultLocation
        ? null
        : await MacOSDataRootAccess.createBookmarkForPath(picked);
  } catch (e, stack) {
    ErrorLogService.instance.logFatal(
      'DataRootMigration.createBookmark',
      e,
      stack,
    );
    throw DataRootMigrationPrecheckFailure(
      t.data_storage_migrate_failed(message: e.toString()),
    );
  }

  onStarted?.call();
  // TODO-959: 先把全屏迁移遮罩顶上来，再停运行时句柄、经 swapDatabaseFiles 关库（置
  // isInitialised=false）。这样 DB 关闭引发的根 widget rebuild 命中迁移遮罩分支，而不
  // 是裸 loading 近黑屏。顺序铁律：beginDataRootMigration（遮罩上屏）→ 停句柄 → 关库 +
  // 换库锁 → migrate 搬文件。
  appModel.beginDataRootMigration();
  final List<String> kept = <String>[];
  final List<String> brokenLinks = <String>[];
  final List<String> fixedLeft = <String>[];
  try {
    final Directory platformSupport =
        await AppPaths.platformSupportRootDirectory();
    final DataRootProvenance provenance = await DataRootProvenance.load();
    // 先停压在数据根上的运行时句柄（音频停下时还要往库里写进度，所以在关库之前），再经换库的
    // 唯一入口关库、让别的进程交出库并持换库锁搬（拍板 design-db-swap-handover）。
    await _DataRootWidgetState._releaseRuntimeHandles(appModel);
    DataRootMigrationRequest requestFor(DatabaseSwapLease lease) =>
        DataRootMigrationRequest(
          oldDocumentsRoot: Directory(plan.oldDocumentsRoot),
          oldSupportRoot: Directory(plan.oldSupportRoot),
          target: target,
          platformSupportRoot: platformSupport,
          provenance: provenance,
          journalFile: File(
            AppStorageArea.dataRootMoveJournal.pathUnder(platformSupport.path),
          ),
          swapLease: lease,
          commitLocation: (DataRootMigrationTarget t) async {
            final SharedPreferences sp = await SharedPreferences.getInstance();
            final String? androidLocation = t.androidDocumentsLocation;
            if (androidLocation != null) {
              await _DataRootWidgetState._commitAndroidLocation(
                sp,
                androidLocation,
              );
              return;
            }
            if (t.isDefaultLocation) {
              await _DataRootWidgetState._commitDefaultLocation(sp);
              return;
            }
            await _DataRootWidgetState._commitCustomRoot(
              sp,
              t.dataRootPrefValue!,
              macOSBookmark,
            );
          },
          // 跨盘复制进度回灌到遮罩进度条（同盘 rename 不触发，遮罩显示不确定进度）。
          onProgress: (int copied, int total) =>
              appModel.updateDataRootMigrationProgress(copied, total),
          // 成功时的取证摘要（怎么搬的、复制了多少）：用户报「迁移后书库空了」时靠它分清
          // 「没复制到」和「复制完之后被别的东西删了」。迁移完马上重启，只记内存诊断日志
          // 会随进程一起丢，所以记进跨运行保留的数据位置取证环（BUG-5490）并等它落盘。
          onDiagnostic: (String summary) async {
            ErrorLogService.instance.logDataLocation(
              'DataRootMigration.last',
              summary,
            );
            await ErrorLogService.instance.flush();
          },
          // 搬走之后旧位置又冒出来的文件：引擎没删，记下来，成功后给用户看。
          onKeptInOldLocation: (List<String> paths) async {
            kept.addAll(paths);
            ErrorLogService.instance.logDataLocation(
              'DataRootMigration.keptInOldLocation',
              paths.join('\n'),
            );
          },
          onPlatformFixedLeft: (List<String> paths) async {
            fixedLeft.addAll(paths);
            ErrorLogService.instance.logDataLocation(
              'DataRootMigration.platformFixedLeft',
              paths.join('\n'),
            );
          },
          onBrokenLinks: (List<String> links) async {
            brokenLinks.addAll(links);
            ErrorLogService.instance.logDataLocation(
              'DataRootMigration.brokenLinks',
              links.join('\n'),
            );
          },
          // TODO-1182：引擎据此二次拒绝安装目录/exe 目录，回滚也绝不删含运行 exe 的根。
          resolvedExecutablePath: Platform.resolvedExecutable,
          // TODO-1226：默认根 = 共享用户 Documents → 只搬 Fushi 自有顶层项白名单，
          // 且迁移引擎绝不删除 Documents 本体；自定义专属根（<root>/documents）→ 整树。
          documentsTopLevelIncludeNames: sharedDocumentsRoot
              ? AppPaths.fushiOwnedDocumentsEntries
              : null,
        );
    // 搬文件整段在词典映射释放的作用域里：期间排下的引擎装载不结算，旧根里的词典
    // 文件不会在搬移中途又被映射上（BUG-1756）。迁移成功 / 失败都以重启收尾。
    await appModel.swapDatabaseFiles<void>(
      (DatabaseSwapLease lease) => FushiDicts.withMappingsReleased(
        () => const DataRootMigrator().migrate(requestFor(lease)),
      ),
      closeTimeout: _DataRootWidgetState._closeDatabaseTimeout,
    );
  } on DataRootMigrationException catch (e, stack) {
    // 迁移失败：旧数据已由引擎完整回滚保留、未写 pref。但 closeResources 在搬移前就
    // 已关掉 DB（_isInitialised=false），本进程无法原地恢复 → 切到失败态遮罩，由用户
    // 重启回到**未改变**的旧根（pref 没写，新进程仍解析到旧位置，干净重新初始化）。
    ErrorLogService.instance.logFatal('DataRootMigration.migrate', e, stack);
    _recoverAfterFailedMigration(
      appModel,
      dataRootMigrationFailureMessage(e),
      hint: dataRootMigrationFailureHint(e, target),
    );
    return DataRootMigrationRunOutcome.failed;
  } catch (e, stack) {
    ErrorLogService.instance.logFatal('DataRootMigration.migrate', e, stack);
    _recoverAfterFailedMigration(
      appModel,
      t.data_storage_migrate_failed(message: e.toString()),
      hint: dataRootMigrationFailureHint(e, target),
    );
    return DataRootMigrationRunOutcome.failed;
  }

  if (kept.isNotEmpty || brokenLinks.isNotEmpty || fixedLeft.isNotEmpty) {
    // 自动重启会把提示冲掉：停在完成态，用户看完自己点重启。
    appModel.completeDataRootMigrationWithNotice(
      <String>[
        if (kept.isNotEmpty) dataRootMigrationKeptMessage(kept),
        if (brokenLinks.isNotEmpty)
          dataRootMigrationBrokenLinksMessage(brokenLinks),
        if (fixedLeft.isNotEmpty) dataRootMigrationFixedLeftMessage(fixedLeft),
      ].join('\n\n'),
    );
    return DataRootMigrationRunOutcome.awaitingRestart;
  }

  // 迁移成功，自动重启（仅桌面，supportsRestart=true）。重启会拉新进程并退出本
  // 进程，下面的代码通常不会执行到；restartApp 抛错（Process.start 失败）才落到
  // 降级提示。
  onMigrated?.call();
  bool restartFailed = false;
  await _DataRootWidgetState._restartOrPromptManualImpl(appModel, (
    String message,
  ) {
    // TODO-1324：迁移已成功，只是自动重启失败。**绝不**依赖 `if (mounted) _showSnackBar`
    // ——迁移一开始 beginDataRootMigration 就把根 widget 换成遮罩、设置页 State 已
    // unmount（mounted==false），snackbar 静默丢失 → 遮罩永远停在转圈（用户报的「转圈
    // 永不完成」的根因之一）。改切到迁移遮罩的**终态**（消息 + 重启按钮，由 main.dart 注入
    // onRestart），用户永远能看到结果并手动重启；数据已安全落在新根。
    restartFailed = true;
    appModel.failDataRootMigration(message);
  });
  return restartFailed
      ? DataRootMigrationRunOutcome.restartFailed
      : DataRootMigrationRunOutcome.restarting;
}

/// 迁移失败时给用户看的一句话。目标不区分大小写、源里有只差大小写的两个文件时讲清是
/// 哪两个，用户才知道该改什么；其余失败沿用引擎的原因。
String dataRootMigrationFailureMessage(DataRootMigrationException e) {
  if (e is DataRootNameCollisionException) {
    return t.data_storage_migrate_name_collision(
      file: e.relativePath,
      other: e.collidesWith,
    );
  }
  return t.data_storage_migrate_failed(message: e.message);
}

/// 仅供单测：直接驱动自定义数据根的提交。
@visibleForTesting
Future<void> commitCustomDataRootForTesting(
  SharedPreferences sp,
  String newRoot,
) => _DataRootWidgetState._commitCustomRoot(sp, newRoot, null);

/// 失败 / 完成提示里最多逐条列出的路径数。
const int _kMigrationPathsShown = 8;

String _migrationPathList(List<String> items) => <String>[
  ...items.take(_kMigrationPathsShown),
  if (items.length > _kMigrationPathsShown)
    t.data_storage_migrate_more_items(total: items.length),
].join('\n');

/// 迁移成功、旧位置又有新文件没删时的提示。
String dataRootMigrationKeptMessage(List<String> paths) =>
    t.data_storage_migrate_kept_old(items: _migrationPathList(paths));

/// 迁移成功、但有链接没能改指到新位置时的提示。
String dataRootMigrationBrokenLinksMessage(List<String> links) =>
    t.data_storage_migrate_broken_links(items: _migrationPathList(links));

/// 迁移成功、但旧版误搬过来的内容还有留在原处的：没有删，说清楚在哪。
String dataRootMigrationFixedLeftMessage(List<String> paths) =>
    t.data_storage_migrate_fixed_left(items: _migrationPathList(paths));

/// 失败遮罩原因下面那段建议。
///
/// 回滚没还原干净时必须说具体位置：有唯一一份留在新位置的，写清从哪移回哪、不要删；只是副本
/// 没删掉的，写清旧位置完整、哪些可以删。这时绝不能给「换个空文件夹重试」——照做会把数据
/// 分到第三处。
///「换一个空文件夹、别选安装目录、别让文件被占用」只对
/// 用户自己挑了目标文件夹的迁移有意义：Android 内部 / 外部互迁的目标是固定的，用户没
/// 文件夹可换；撞名的原因文案已经说清该改哪两个文件，再配这句只会把人往错的方向带。
String? dataRootMigrationFailureHint(
  Object error,
  DataRootMigrationTarget target,
) {
  if (error is DataRootMigrationException) {
    if (error.retained.isNotEmpty) {
      // 太多就归到搬移单位（整个目录 / 顶层项），仍是完整的对应关系。
      final List<DataRootRetainedMove> moves =
          error.retained.length > _kMigrationPathsShown &&
              error.retainedRoots.isNotEmpty
          ? error.retainedRoots
          : error.retained;
      return t.data_storage_migrate_retained(
        items: _migrationPathList(<String>[
          for (final DataRootRetainedMove m in moves)
            t.data_storage_migrate_retained_item(from: m.from, to: m.to),
        ]),
      );
    }
    if (error.leftoverPaths.isNotEmpty) {
      return t.data_storage_migrate_leftovers(
        items: _migrationPathList(error.leftoverPaths),
      );
    }
  }
  if (error is DataRootNameCollisionException) return null;
  if (target.androidDocumentsLocation != null) return null;
  return t.data_storage_migrate_failed_suggestions;
}

/// Android：书库根在内部 / 外部之间迁移的计划（数据库不动）。
///
/// [toExternal] 为真 = 迁到 `Android/data/<包名>/files/data`，否则迁回内部
/// `app_flutter/<容器>/data`。目标是固定位置、不是用户挑的：上次迁移中途被杀进程留下的
/// 半成品（引擎复制阶段不删源、提交前位置锚点没写）要先清掉，否则引擎会以「目标已有
/// 数据」永远拒绝这个固定目标。
///
/// 但「目标一定不是活数据」只在位置锚点正确时成立。锚点错指空根时（反馈 RCv76PPoiJ），
/// 用户点「移回内部」的目标恰好就是真正的书库（#4366 指出）。所以清之前先核实它确是
/// 半成品——每个文件在源里都有同名相对路径，且内容是源那份的前缀（复制完的逐字节相同、
/// 被打断的是开头一截，见 [AppPaths.androidMigrationTargetBlocker]）。有源里没有的文件、
/// 或同名文件内容对不上（反馈 hjOW5xpIJ0）就拒绝并报出那个文件，一个字节都不删。
Future<DataRootMigrationPlan> planAndroidDocumentsMigration({
  required AppModel appModel,
  required bool toExternal,
}) async {
  final String oldDocs = appModel.appDirectory.path;
  final String oldSupport = appModel.databaseDirectory.path;
  // 老 flat 布局的内部书库根就是 `app_flutter` 本身：里面还有插件与诊断文件，只能按白名单
  // 搬 Fushi 自己的顶层项，绝不整树搬走 / 删掉。判据与开库根表的作用域同一份。
  final bool sharedDocumentsRoot =
      await AppPaths.documentsRootIsSharedPlatformDocuments();
  final Directory newDocs;
  try {
    newDocs = toExternal
        ? await AppPaths.androidExternalDocumentsRoot()
        : await AppPaths.androidInternalDocumentsRoot();
  } catch (e, stack) {
    ErrorLogService.instance.logFatal(
      'DataRootMigration.androidResolveTarget',
      e,
      stack,
    );
    throw DataRootMigrationPrecheckFailure(
      t.data_storage_migrate_failed(message: e.toString()),
    );
  }
  if (p.equals(newDocs.path, oldDocs) ||
      p.isWithin(newDocs.path, oldDocs) ||
      p.isWithin(oldDocs, newDocs.path)) {
    throw DataRootMigrationPrecheckFailure(
      t.data_storage_migrate_failed(message: newDocs.path),
    );
  }
  try {
    final AndroidMigrationTargetBlocker? blocker =
        await AppPaths.androidMigrationTargetBlockerInBackground(
          target: newDocs.path,
          source: oldDocs,
        );
    if (blocker != null) {
      final bool conflict =
          blocker.kind == AndroidMigrationTargetBlockKind.contentConflict;
      ErrorLogService.instance.logDataLocation(
        'DataRootMigration.androidClearStaleTarget',
        conflict
            ? '拒绝清空目标 ${newDocs.path}：${blocker.file} 与当前书库根 $oldDocs '
                  '里的同名文件内容不同（不是中断复制留下的前缀），两份都保留'
            : '拒绝清空目标 ${newDocs.path}：${blocker.file} 在当前书库根 $oldDocs '
                  '里没有，目标可能是真正的书库',
      );
      throw DataRootMigrationPrecheckFailure(
        conflict
            ? t.data_storage_migrate_target_conflict(
                path: newDocs.path,
                file: blocker.file,
              )
            : t.data_storage_migrate_target_has_library(
                path: newDocs.path,
                file: blocker.file,
              ),
      );
    }
    if (await newDocs.exists()) await newDocs.delete(recursive: true);
  } on FileSystemException catch (e, stack) {
    ErrorLogService.instance.logFatal(
      'DataRootMigration.androidClearStaleTarget',
      e,
      stack,
    );
    throw DataRootMigrationPrecheckFailure(
      t.data_storage_migrate_failed(message: e.toString()),
    );
  }
  return DataRootMigrationPlan(
    picked: newDocs.path,
    target: DataRootMigrationTarget.androidDocuments(
      documentsRoot: newDocs.path,
      supportRoot: oldSupport,
      location: toExternal
          ? AppPaths.androidDocumentsLocationExternal
          : AppPaths.androidDocumentsLocationInternal,
    ),
    oldDocumentsRoot: oldDocs,
    oldSupportRoot: oldSupport,
    sharedDocumentsRoot: sharedDocumentsRoot,
  );
}

/// Android：规划并执行书库根迁移（调用方已取得用户确认）。设置页与首页一次性提示共用。
/// 触发前失败（解析不到外部目录 / 清不掉残留）弹 snackbar、什么都没动；搬移失败由迁移
/// 遮罩的失败态承接（见 [runDataRootMigration]）。
Future<void> startAndroidDocumentsMigration({
  required BuildContext context,
  required AppModel appModel,
  required bool toExternal,
  void Function()? onStarted,
}) async {
  try {
    final DataRootMigrationPlan plan = await planAndroidDocumentsMigration(
      appModel: appModel,
      toExternal: toExternal,
    );
    await runDataRootMigration(
      appModel: appModel,
      plan: plan,
      onStarted: onStarted,
    );
  } on DataRootMigrationPrecheckFailure catch (e) {
    if (context.mounted) _showSnackBar(context, e.message);
  }
}

/// TODO-1182：迁移失败 → 切到**失败态遮罩**（原因 + 建议 + 重启按钮），由根 widget 渲染。
/// **不**在这里直接重启：旧实现桌面 supportsRestart=true 时立刻 `restartApp()`，用户永远
/// 看不到失败原因（「换数据位置不生效且无提示」根因之一）。而且迁移期间根 widget 树已被
/// 换成迁移遮罩，设置页 State 已 unmount，snackbar 从不触发。closeResources 已在搬移前
/// 关 DB，本进程无法原地恢复 → 保持遮罩激活（撤了会落到裸 loading），由用户在失败视图点
/// 「重启」回到未改变的旧根重新初始化（数据已由引擎完整回滚保留、pref 未写）。
void _recoverAfterFailedMigration(
  AppModel appModel,
  String failureMessage, {
  required String? hint,
}) {
  appModel.failDataRootMigration(failureMessage, hint: hint);
}

/// 设置行：显示当前数据根 + 更改位置按钮。仅桌面构造（section 已门控）。
class _DataRootWidget extends StatefulWidget {
  const _DataRootWidget({required this.settingsContext});
  final SettingsContext settingsContext;

  @override
  State<_DataRootWidget> createState() => _DataRootWidgetState();
}

class _DataRootWidgetState extends State<_DataRootWidget> {
  bool _migrating = false;
  SharedPreferences? _prefs;

  /// Android：书库当前是否在外部 app 专属目录（null = 还没读到 / 非 Android）。
  bool? _androidExternal;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((SharedPreferences sp) {
      if (mounted) setState(() => _prefs = sp);
    });
    if (Platform.isAndroid) {
      AppPaths.androidDocumentsAreExternal().then((bool external) {
        if (mounted) setState(() => _androidExternal = external);
      });
    }
  }

  /// Android：只剩「外部 → 移回内部」一个方向（BUG-5492：外部 `Android/data` 书库能被
  /// 文件管理器 / 电脑 / 清理工具整树删掉，不再提供移出去）。目标固定，不弹目录选择器；
  /// 确认框照样列出解析后的落点。
  Future<void> _changeAndroidLocation() async {
    final bool? external = _androidExternal;
    if (_migrating || external != true) return;
    final AppModel appModel = widget.settingsContext.appModel;
    final Directory target;
    try {
      target = await AppPaths.androidInternalDocumentsRoot();
    } catch (e) {
      if (mounted) {
        _showSnackBar(
          context,
          t.data_storage_migrate_failed(message: e.toString()),
        );
      }
      return;
    }
    if (!mounted) return;
    final bool confirmed = await _confirmMigrate(
      DataRootMigrationTarget.androidDocuments(
        documentsRoot: target.path,
        supportRoot: appModel.databaseDirectory.path,
        location: AppPaths.androidDocumentsLocationInternal,
      ),
    );
    if (!confirmed || !mounted) return;
    try {
      await startAndroidDocumentsMigration(
        context: context,
        appModel: appModel,
        toExternal: false,
        onStarted: () {
          if (mounted) setState(() => _migrating = true);
        },
      );
    } finally {
      if (mounted) setState(() => _migrating = false);
    }
  }

  /// 当前数据根展示串：有自定义 data_root（存在）显示其绝对路径，否则直接显示默认根的
  /// 真实路径（不再加「默认位置」前缀）。data_root pref 是 DB 外通道，启动早期即可读，
  /// 故优先用它判定；只有展示默认根真实路径时才去读 appDirectory（late 字段），并对其未
  /// 初始化兜底（早期设置页 / 测试夹具里 AppModel 可能尚未跑完 _prepareRuntimeDirectories），
  /// 兜底时才回退到「默认位置」标签。
  String _currentLocationLabel() {
    final String? custom = _prefs?.getString(AppPaths.dataRootPrefKey);
    if (custom != null && custom.trim().isNotEmpty) {
      return custom;
    }
    final AppModel appModel = widget.settingsContext.appModel;
    String? defaultRootPath;
    try {
      // BUG-1115：显示 documents 根**本身**（内容真正落的地方）。旧实现显示它的父目录，
      // 那在扁平老布局下是用户主目录（`C:\Users\<name>`，根本不是数据位置），在
      // `<Documents>/Fushi/data` 新布局下则是容器目录 `Fushi` —— 两种都误导。
      defaultRootPath = appModel.appDirectory.path;
    } on Error {
      defaultRootPath = null; // late 未初始化 → 只显示「默认位置」不带路径。
    }
    // TODO-1211：直接显示实际路径，不再加「默认位置」前缀；仅 late 未初始化的
    // 罕见边界回退到标签。
    return defaultRootPath ?? t.data_storage_location_default;
  }

  Future<void> _changeLocation() async {
    // 再入保护：行 Activate（A/Enter）和 trailing 按钮都进这里，迁移中忽略二次触发。
    if (_migrating) return;
    if (Platform.isAndroid) return _changeAndroidLocation();

    // 数据根是整个 app 长期读写的落点，必须是真实文件系统路径（见
    // pickRealDirectoryPath）。这一项今天只对桌面可见（`sync_settings_schema.dart`
    // 里 section 与 item 双重 `isDesktopPlatform` gate），桌面上统一入口就是原样
    // `getDirectoryPath()`，故此处是**纯口径统一、行为零变化**；改统一入口是为了
    // 哪天这项对安卓开放时不会踩到「路径串读不回来」。
    final String? picked = await pickRealDirectoryPath(
      context: context,
      appModel: widget.settingsContext.appModel,
      dialogTitle: t.data_storage_change_button,
    );
    if (picked == null || picked.isEmpty || !mounted) return;

    final AppModel appModel = widget.settingsContext.appModel;
    // 解析 + 触发前纯校验（自我迁移 / 目标非空 / 安装目录）：不合法直接报错，不进
    // 确认弹窗。与控制通道 `storage migrate` 同一入口 [planDataRootMigration]。
    final DataRootMigrationPlan plan;
    try {
      plan = await planDataRootMigration(appModel: appModel, picked: picked);
    } on DataRootMigrationPrecheckFailure catch (e) {
      if (mounted) _showSnackBar(context, e.message);
      return;
    }
    if (!mounted) return;

    final bool confirmed = await _confirmMigrate(plan.target);
    if (!confirmed || !mounted) return;

    try {
      await runDataRootMigration(
        appModel: appModel,
        plan: plan,
        onStarted: () {
          if (mounted) setState(() => _migrating = true);
        },
        onMigrated: () {
          if (mounted) {
            _showSnackBar(context, t.data_storage_migrate_success);
          }
        },
      );
    } on DataRootMigrationPrecheckFailure catch (e) {
      if (mounted) _showSnackBar(context, e.message);
    } finally {
      if (mounted) setState(() => _migrating = false);
    }
  }

  /// 自定义数据根的提交：存 macOS 安全域书签 + 写 `data_root`。任一步失败复原旧书签并抛错
  /// （引擎据此整次回滚）。行为与 BUG-1188 之前逐字节一致。
  static Future<void> _commitCustomRoot(
    SharedPreferences sp,
    String newRoot,
    String? macOSBookmark,
  ) async {
    final String? previousBookmark = sp.getString(
      MacOSDataRootAccess.dataRootBookmarkPrefKey,
    );
    final String? previousRoot = sp.getString(AppPaths.dataRootPrefKey);
    try {
      final bool bookmarkStored = await MacOSDataRootAccess.storeBookmark(
        sp,
        macOSBookmark,
      );
      if (!bookmarkStored) {
        throw const DataRootMigrationException('写入 macOS 数据根授权失败');
      }
      final bool rootStored = await sp.setString(
        AppPaths.dataRootPrefKey,
        newRoot,
      );
      if (!rootStored) {
        throw const DataRootMigrationException('写入新数据根设置失败');
      }
    } catch (e) {
      // `setString` 返回 false 时新值已经进了内存缓存，之后任何一次成功的偏好写入都会把它
      // 带进磁盘：下次启动就指向已经回滚、空着的新根。必须把旧值写回去。
      await _restorePrefString(sp, AppPaths.dataRootPrefKey, previousRoot);
      final bool bookmarkRestored = await MacOSDataRootAccess.restoreBookmark(
        sp,
        previousBookmark,
      );
      if (!bookmarkRestored) {
        throw DataRootMigrationException('写入新数据根设置失败，且恢复旧授权失败', cause: e);
      }
      if (e is DataRootMigrationException) rethrow;
      throw DataRootMigrationException('写入新数据根设置失败', cause: e);
    }
  }

  /// Android 书库位置迁移的提交：写位置锚点，并把一次性迁移提示记成已处理（用户已经自己
  /// 迁过，不再弹）。迁回内部时布局锚点一起锚成 nested——目标就是 `app_flutter/<容器>/data`，
  /// 留着 flat 锚点会让下次启动解析回 `app_flutter` 根，书库在 UI 上集体消失。任一步失败
  /// 复原已改的键并抛错，由引擎回滚整次迁移。
  ///
  /// 位置与布局的真相源是 support 根下的锚点文件（[AndroidLibraryAnchor]，多进程安全，
  /// 反馈 RCv76PPoiJ）；布局键在 prefs 里照写一份，供不经 Android 锚点的通用布局判定读。
  static Future<void> _commitAndroidLocation(
    SharedPreferences sp,
    String location,
  ) async {
    final String? previousLayout = sp.getString(
      AppPaths.documentsLayoutPrefKey,
    );
    final bool toInternal =
        location == AppPaths.androidDocumentsLocationInternal;
    try {
      if (toInternal &&
          !await sp.setString(
            AppPaths.documentsLayoutPrefKey,
            AppPaths.documentsLayoutNested,
          )) {
        throw const DataRootMigrationException('写入数据位置布局设置失败');
      }
      // 锚点是最后一步：它写成功 = 提交成功；它抛错时锚点文件原子替换没发生，
      // 只需复原上面的布局键。
      await AppPaths.commitAndroidLibraryAnchor(
        AndroidLibraryAnchor(
          location: location,
          layout: toInternal ? AppPaths.documentsLayoutNested : null,
          // 迁回内部的目标 `app_flutter/<容器>/data` 用的就是本进程的容器名，锚死它，
          // 下次启动不再依赖 prefs 里那份可能被别的进程冲掉的容器锚点。
          container: AppPaths.defaultDocumentsChildSegments.first,
        ),
      );
    } catch (e) {
      await _restorePrefString(
        sp,
        AppPaths.documentsLayoutPrefKey,
        previousLayout,
      );
      if (e is DataRootMigrationException) rethrow;
      throw DataRootMigrationException('写入数据位置设置失败', cause: e);
    }
    // 提示标记只是 UI 状态：写不进去顶多再弹一次，不回滚已经成功的迁移。
    try {
      await sp.setBool(AppPaths.androidDocumentsMovePromptedPrefKey, true);
    } catch (e) {
      debugPrint('DataRoot migrate: 记录迁移提示已处理失败: $e');
    }
  }

  /// BUG-1188：归一化到**默认位置**的提交：把 `documents_layout` 锚成 nested、清掉
  /// `data_root` 与 macOS 书签。
  ///
  /// 两个键必须**同时**生效，否则下次启动必然解析到错误的根：
  ///  - 只锚 nested、`data_root` 还在 ⇒ 仍走自定义根分支，指向已经搬空的旧根。
  ///  - 只清 `data_root`、锚点还是 `flat` ⇒ documents 根解析回共享 `Documents`，而数据
  ///    已经在 `Fushi/data` 里 = 书库/有声书/词典资源在 UI 上集体消失。
  /// 故任一步失败就把已改的键全部复原并抛错，由引擎回滚整次迁移。
  static Future<void> _commitDefaultLocation(SharedPreferences sp) async {
    final String? previousLayout = sp.getString(
      AppPaths.documentsLayoutPrefKey,
    );
    final String? previousRoot = sp.getString(AppPaths.dataRootPrefKey);
    final String? previousBookmark = sp.getString(
      MacOSDataRootAccess.dataRootBookmarkPrefKey,
    );
    if (!await sp.setString(
      AppPaths.documentsLayoutPrefKey,
      AppPaths.documentsLayoutNested,
    )) {
      throw const DataRootMigrationException('写入数据位置布局设置失败');
    }
    try {
      if (!await sp.remove(AppPaths.dataRootPrefKey)) {
        throw const DataRootMigrationException('清除自定义数据根设置失败');
      }
      if (!await MacOSDataRootAccess.restoreBookmark(sp, null)) {
        throw const DataRootMigrationException('清除 macOS 数据根授权失败');
      }
    } catch (e) {
      await _restorePrefString(
        sp,
        AppPaths.documentsLayoutPrefKey,
        previousLayout,
      );
      await _restorePrefString(sp, AppPaths.dataRootPrefKey, previousRoot);
      await MacOSDataRootAccess.restoreBookmark(sp, previousBookmark);
      if (e is DataRootMigrationException) rethrow;
      throw DataRootMigrationException('写入默认数据位置设置失败', cause: e);
    }
  }

  /// 把一个字符串 pref 复原到 [previous]（null 表示原本就没有这个键 → 删掉）。
  /// 提交失败回退用，尽力而为：复原本身失败只记日志（外层已在抛错回滚整次迁移）。
  static Future<void> _restorePrefString(
    SharedPreferences sp,
    String key,
    String? previous,
  ) async {
    try {
      if (previous == null) {
        await sp.remove(key);
      } else {
        await sp.setString(key, previous);
      }
    } catch (e) {
      debugPrint('DataRoot migrate: 复原 pref $key 失败: $e');
    }
  }

  /// 迁移前释放压在数据根上的运行时句柄：停音频（含 media_kit/libmpv 对数据根内音频文件的
  /// 句柄）、清 Flutter 图片缓存、关词典 FFI，确保 Windows 上数据根子树里的文件句柄尽量
  /// 释放、整目录可被 rename/搬移。库不在这里关：随后由 `AppModel.swapDatabaseFiles`（换库
  /// 的唯一入口）关库、让别的进程交出库并持换库锁。音频停下时还要写进度，所以先于关库。
  ///
  /// 关于 WebView2：常驻热 WebView2 的 user-data 目录在数据根**之外**（进程默认基于
  /// exe 名的目录 + 应用外查词覆盖窗的 `%LOCALAPPDATA%\Fushi\GlobalLookupWebView2`，
  /// 见 `windows/runner/global_lookup_window.cpp`），不落在被迁移的 documents/support
  /// 子树里，故 dispose 它对释放数据根文件锁无意义、此处不做（避免无效的连带拆引擎）。
  /// 真正压在数据根子树上的句柄是：正在播放的音频/视频文件（media_kit/libmpv）、封面/
  /// 缩略图解码、词典索引/资源、DB 及 local_audio_*.db。
  static Future<void> _releaseRuntimeHandles(AppModel appModel) async {
    // 1) 停音频句柄（just_audio / AudiobookPlayerController；桌面经 just_audio_media_kit
    //    → libmpv 打开数据根内的音频文件，未停会锁住 rename/删源）。
    try {
      await appModel.audiobookHost.audiobookSession.stop().timeout(
        _closeResourceTimeout,
      );
    } catch (e) {
      debugPrint(
        'DataRoot migrate: audiobookSession.stop failed/timeout (best-effort): $e',
      );
    }
    try {
      final Future<void>? stopFuture = appModel.audioCtrl.audioHandler?.stop();
      if (stopFuture != null) await stopFuture.timeout(_closeResourceTimeout);
    } catch (e) {
      debugPrint(
        'DataRoot migrate: audioHandler.stop failed/timeout (best-effort): $e',
      );
    }
    // 1.2) BUG-3541：停内置 torrent 引擎。它握着下载内容的文件句柄（不放 rename
    //    会被占用锁住），且会按旧绝对路径往旧 resume 目录落盘。先强制落一次 resume、
    //    关 session，迁移器随后在新根上改写 resume 里的 save_path；本进程不再懒建。
    //    **不**做 best-effort：停不下引擎就不该搬文件（抛出 → 迁移在搬任何东西前
    //    失败，旧根原样）。
    await appModel.downloadCenter.releaseEmbeddedTorrentForDataRootMove();
    // 1.5) TODO-1212：释放页面级媒体播放器的文件句柄（视频主播放器 / 离屏缩略图
    //    取帧 Player）。有声书会话上面 stop() 已直接 await disposeAndRelease 释放；
    //    这些视频侧 leaf 播放器是页面级、没有进程级持有者，迁移路径够不到——经
    //    全局 [MediaHandleRegistry] 触达并逐个 await，确保 rename 数据根前底层
    //    libmpv 视频/字幕文件句柄真放掉（收尾 TODO-935 的「无全局 registry 触达
    //    页面级播放器」残余）。best-effort：释放失败不阻止迁移（引擎有锁重试 +
    //    跨盘降级兜底）。
    try {
      await MediaHandleRegistry.instance.releaseAll();
    } catch (e) {
      debugPrint(
        'DataRoot migrate: media handle release failed (best-effort): $e',
      );
    }
    // 2) 清 Flutter 图片缓存：释放封面/缩略图解码持有的解码资源。FileImage 通常读完
    //    即关句柄，此处更多是防御性清理（活图连带 clearLiveImages），成本极低。
    try {
      PaintingBinding.instance.imageCache
        ..clear()
        ..clearLiveImages();
    } catch (e) {
      debugPrint('DataRoot migrate: imageCache clear failed (best-effort): $e');
    }
    // 3) 销毁词典引擎（它映射着数据根内的词典索引/资源文件）。完成时句柄已销毁、
    //    借出去的后台作业（语料入库）已归还，文件可以搬了。
    await FushiDicts.disposeInstance();
  }

  /// TODO-1324：迁移前关运行时句柄的单步硬上限。任一步（停音频 / checkpoint）卡住都不得
  /// 无限拖住迁移——超时即放行，把「永久挂起」降级为「可恢复的失败/继续」。
  static const Duration _closeResourceTimeout = Duration(seconds: 5);

  /// 关 DB 单独给更长上限（关库要等后台写手收尾），但仍有界，绝不永久挂起：超时就往下走，
  /// 没关掉的连接占着开库锁，换库会以 DatabaseSwapBusyException 失败（文件不动）。
  static const Duration _closeDatabaseTimeout = Duration(seconds: 10);

  /// 迁移成功后自动重启；不支持或失败提示用户手动重开。
  static Future<void> _restartOrPromptManualImpl(
    AppModel appModel,
    void Function(String message) onRestartFailed,
  ) async {
    final PlatformLifecycleService lifecycle =
        appModel.platformServices.lifecycle;
    if (!lifecycle.supportsRestart) {
      onRestartFailed(t.data_storage_restart_failed);
      return;
    }
    try {
      await lifecycle.restartApp();
    } catch (e) {
      // 重启起新进程失败（Process.start 抛错）→ 降级提示用户手动重开。
      debugPrint('DataRoot migrate: restartApp failed: $e');
      onRestartFailed(t.data_storage_restart_failed);
    }
  }

  /// BUG-1188：确认弹窗里把**解析后的**两个根原样列出来。挑中默认位置时目标会被归一化
  /// （`<Documents>\Fushi` → 内容落 `<Documents>\Fushi\data`、DB 留在平台固定落点），
  /// 用户必须在按下确认前就看到数据到底会去哪，而不是重启后自己找。
  Future<bool> _confirmMigrate(DataRootMigrationTarget target) async {
    final List<String> roots = <String>[
      target.documentsRoot.path,
      target.supportRoot.path,
    ];
    final bool? confirmed = await showAppDialog<bool>(
      context: context,
      builder: (BuildContext ctx) {
        final FushiDesignTokens tokens = FushiDesignTokens.of(ctx);
        return FushiDialogFrame(
          maxWidth: 420,
          insetPadding: EdgeInsets.symmetric(
            horizontal: tokens.spacing.card,
            vertical: tokens.spacing.card,
          ),
          scrollable: false,
          child: FushiModalSheetFrame(
            title: t.data_storage_change_confirm_title,
            leadingIcon: FushiIcons.moveFile,
            scrollable: true,
            bodyPadding: EdgeInsets.fromLTRB(
              tokens.spacing.card,
              0,
              tokens.spacing.card,
              tokens.spacing.gap,
            ),
            footerPadding: EdgeInsets.fromLTRB(
              tokens.spacing.card,
              tokens.spacing.gap,
              tokens.spacing.card,
              tokens.spacing.card,
            ),
            // 说明 + 两个解析后的落点（M3E 分段卡片：首尾大圆角、行间 2，
            // 等宽数字便于逐字核对路径）。
            body: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(t.data_storage_change_confirm_body),
                SizedBox(height: tokens.spacing.gap),
                for (int i = 0; i < roots.length; i++)
                  FushiGroupedListItem(
                    index: i,
                    count: roots.length,
                    child: Padding(
                      padding: EdgeInsets.all(tokens.spacing.gap),
                      child: Row(
                        children: <Widget>[
                          const FushiListLeadingIcon(
                            FushiIcons.folder,
                            shape: FushiLeadingShape.square,
                            size: 36,
                          ),
                          SizedBox(width: tokens.spacing.gap),
                          Expanded(
                            child: FushiSelectableText(
                              roots[i],
                              style: ctx.fushiType.bodyMedium.tabular,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            footer: Wrap(
              alignment: WrapAlignment.end,
              spacing: tokens.spacing.gap,
              children: <Widget>[
                adaptiveDialogAction(
                  context: ctx,
                  onPressed: () => Navigator.pop(ctx, false),
                  child: Text(t.dialog_cancel),
                ),
                adaptiveDialogAction(
                  context: ctx,
                  isDefaultAction: true,
                  isDestructiveAction: true,
                  onPressed: () => Navigator.pop(ctx, true),
                  child: Text(t.dialog_ok),
                ),
              ],
            ),
          ),
        );
      },
    );
    return confirmed == true;
  }

  static String _rejectionMessage(DataRootTargetRejection rejection) {
    // 两种拒绝都是目标不合法，复用迁移失败文案承载具体原因（引擎也会再拒一次）。
    switch (rejection) {
      case DataRootTargetRejection.insideCurrentRoot:
        return t.data_storage_migrate_failed(
          message: t.data_storage_change_confirm_title,
        );
      case DataRootTargetRejection.targetNotEmpty:
        return t.data_storage_migrate_failed(
          message: t.data_storage_location_hint,
        );
      case DataRootTargetRejection.containsExecutable:
        return t.data_storage_reject_install_dir;
    }
  }

  static bool _dirExistsAndHasFiles(String absolutePath) {
    final Directory dir = Directory(absolutePath);
    if (!dir.existsSync()) return false;
    // followLinks: false —— 用户挑的目录可能含 shell junction（ACL 全拒），追进去
    // listSync 直接 errno 5 硬炸（TODO-1226）。
    for (final FileSystemEntity e in listTreeSync(dir.path)) {
      if (e is File) return true;
    }
    return false;
  }

  /// 设置行说明：桌面讲「可改到任意目录」，Android 讲内部 / 外部两档。
  String get _locationHint {
    if (!Platform.isAndroid) return t.data_storage_location_hint;
    return _androidExternal == true
        ? t.data_storage_android_external_hint
        : t.data_storage_android_internal_hint;
  }

  /// 按钮文案：桌面「更改位置」；Android 只有「移回内部存储」。
  String get _changeButtonLabel => Platform.isAndroid
      ? t.data_storage_android_move_internal
      : t.data_storage_change_button;

  /// 有没有可做的位置变更：桌面总有；Android 只在书库还在外部时能移回内部。
  bool get _canChangeLocation =>
      !Platform.isAndroid || _androidExternal == true;

  @override
  Widget build(BuildContext context) {
    return AdaptiveSettingsRow(
      title: t.data_storage_location_title,
      subtitle: _migrating
          ? t.data_storage_migrating
          : '$_locationHint\n${_currentLocationLabel()}',
      icon: FushiIcons.folder,
      controlBelow: true,
      // 行 onTap 注册焦点目标（方向导航可达）；trailing 按钮是视觉入口。
      // Android 书库已在内部时没有可迁的方向：不给按钮也不注册点击。
      onTap: _canChangeLocation ? _changeLocation : null,
      trailing: !_canChangeLocation
          ? null
          : _migrating
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                SizedBox(
                  width: 20,
                  height: 20,
                  child: adaptiveIndicator(context: context, strokeWidth: 2),
                ),
                const SizedBox(width: 8),
                Text(t.data_storage_migrating),
              ],
            )
          : FushiFilledButton.tonal(
              onPressed: _changeLocation,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const FushiIcon(FushiIcons.moveFile, size: 18),
                  const SizedBox(width: 8),
                  Text(_changeButtonLabel),
                ],
              ),
            ),
    );
  }
}
