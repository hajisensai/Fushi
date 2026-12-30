import 'dart:convert';
import 'dart:io';

import 'package:fushi/src/restricted/downloads_feature.dart';
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        DatabaseSwapLease,
        FileFlushBatch,
        databaseOpenLockPath,
        flushFileToDisk,
        kDatabaseOpenLockFileName,
        syncDirectoriesToDisk;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/data_root_provenance.dart';
import 'package:fushi/src/storage/platform_fixed_restore.dart';
import 'package:fushi/src/sync/backup_path_rebase.dart' show rebasePath;

/// TODO-935 E1：把应用「数据存储位置」整目录迁到新 dataRoot 的引擎（仅桌面）。
///
/// **本类只负责把数据从旧根搬到新根**；库里存逻辑路径（第 3 批 D2：`fushi-root://<根>/<rel>`），
/// 根换位置后重启按新根解析，**库一个字节都不改**。唯一要改写的是库外的内置 torrent
/// fast-resume 文件（libtorrent 自己记的绝对 `save_path`，BUG-3541）。它不接 UI、不重启进程。
///
/// 设计准则：
///  - **可纯单测**：引擎不直接持有 `AppModel` / 全局单例。需要先关闭的运行时句柄
///    （Drift DB / 词典 FFI / 音频）作为 [DataRootMigrationRequest.closeResources]
///    回调传入；引擎只负责「确保关闭已发生」并执行文件系统 + DB 文件级改写。
///  - **失败回滚铁律**：迁移前**绝不删**旧目录；新根校验通过 + 提交新位置成功，才删旧
///    根。任一步失败 → 保留旧根、清理新根半成品、抛错、**不写 data_root**（断电/跨盘安全）。
///  - **落盘先于提交**（BUG-6404）：复制只把内容写进系统缓存；提交新位置之前，本次复制的
///    每个文件都已按批刷到盘上，刷不成按复制失败回滚。
///  - **回滚只动账本上的东西**（BUG-2071 / BUG-2072）：每搬一项先记一条 [_MoveUnit]，回滚
///    按它把改名走的搬回、把复制出来的删掉；账本之外的内容一概不碰，没有「整棵新子树递归
///    删掉」这种兜底。复制的账本细到每个文件，别的程序放进来的东西不会跟着删。搬不回来的
///    留在新根、删不掉的副本，都写进异常（[DataRootMigrationException.retained] /
///    [DataRootMigrationException.leftoverPaths]）。提交成功后清旧根同理：只删账本上确认已
///    在新根的，搬走之后旧位置又冒出来的内容保留并回报
///    （[DataRootMigrationRequest.onKeptInOldLocation]）。
///  - **平台固定项不动**（BUG-6372 / BUG-6373）：默认位置下 support 根就是平台目录，里面有
///    一批永远按平台目录读写的东西（[platformFixedAreaOf]）。它们不搬、不算「目标已有数据」、
///    不进账本，迁出迁回都留在平台目录。
///  - **同盘 rename / 跨盘 copy+verify+delete**：同卷用原子 `rename`；跨卷退回逐文件
///    复制并按字节数校验后再删源。
/// BUG-1188：一次迁移的**目标形态**——解析后的两个根 + 提交时如何记录位置。
///
/// 历史上目标只有一种表达：一个 `newDataRoot` 字符串，引擎按 `<root>/documents` +
/// `<root>/support` 硬派生。于是「把数据收回默认位置」这件事**无法表达**——用户按
/// BUG-1115 的文档指引选 `<Documents>\Hibiki`，得到的是 `<Documents>\Hibiki\documents`
/// + `<Documents>\Hibiki\support`（DB 被一起搬进文档目录），与**全新安装**的
/// `<Documents>\Hibiki\data` + 平台固定 support 根形成两种并存布局。
///
/// 把目标提升成数据结构之后，两种情形是**同一条代码路径的两个取值**，不是两条分支：
///  - [DataRootMigrationTarget.customRoot]：用户挑了一个普通目录 →
///    `<root>/documents` + `<root>/support`，提交写 `data_root`，行为逐字节不变。
///  - [DataRootMigrationTarget.defaultLocation]：用户挑的就是默认位置 → documents 根 =
///    `<Documents>/Fushi/data`、support 根 = 平台固定落点（**DB 不进文档目录**），提交
///    清掉 `data_root` 并把 `documents_layout` 锚成 [AppPaths.documentsLayoutNested]。
class DataRootMigrationTarget {
  const DataRootMigrationTarget._({
    required this.pickedPath,
    required this.documentsRoot,
    required this.supportRoot,
    required this.dataRootPrefValue,
    this.androidDocumentsLocation,
  });

  /// 普通自定义数据根：两个根都落在 [dataRootPath] 下（TODO-935 的原语义）。
  factory DataRootMigrationTarget.customRoot(String dataRootPath) {
    final (Directory documents, Directory support) = AppPaths.rootsForDataRoot(
      dataRootPath,
    );
    return DataRootMigrationTarget._(
      pickedPath: dataRootPath,
      documentsRoot: documents,
      supportRoot: support,
      dataRootPrefValue: dataRootPath,
    );
  }

  /// 默认位置：与**全新安装**逐字节同形。[platformSupportRoot] 必须是
  /// `getApplicationSupportDirectory()` 的真实返回值（不是当前可能被自定义根覆盖过的
  /// support 根）——它就是新装时 DB 的落点。
  factory DataRootMigrationTarget.defaultLocation({
    required String pickedPath,
    required String defaultDocumentsRoot,
    required String platformSupportRoot,
  }) => DataRootMigrationTarget._(
    pickedPath: pickedPath,
    documentsRoot: Directory(defaultDocumentsRoot),
    supportRoot: Directory(platformSupportRoot),
    dataRootPrefValue: null,
  );

  /// Android：只搬书库根（内部 `app_flutter` ↔ 外部 `Android/data/<包名>/files/data`），
  /// 数据库留在原地（[supportRoot] = 当前 support 根，引擎按 BUG-1188 的「support 不搬」
  /// 处理）。[location] 是提交时要写进 [AppPaths.androidDocumentsLocationPrefKey] 的值。
  factory DataRootMigrationTarget.androidDocuments({
    required String documentsRoot,
    required String supportRoot,
    required String location,
  }) => DataRootMigrationTarget._(
    pickedPath: documentsRoot,
    documentsRoot: Directory(documentsRoot),
    supportRoot: Directory(supportRoot),
    dataRootPrefValue: null,
    androidDocumentsLocation: location,
  );

  /// 用户在目录选择器里真正挑中的路径。校验（自我迁移 / 安装目录）按它判定，与用户看到的
  /// 那个目录一致。
  final String pickedPath;

  /// 目标「内容/书库」根。
  final Directory documentsRoot;

  /// 目标「数据库/支持」根。等于旧 support 根时表示**本次不搬 DB**（归一化到默认位置且
  /// DB 本来就在平台固定落点）。
  final Directory supportRoot;

  /// 提交时要写进 [AppPaths.dataRootPrefKey] 的值；null = 默认位置（清掉该 pref）。
  final String? dataRootPrefValue;

  /// 非 null = Android 书库位置迁移（见 [DataRootMigrationTarget.androidDocuments]），
  /// 提交时写 Android 位置锚点而不是 `data_root`。
  final String? androidDocumentsLocation;

  /// 本次目标是否是「默认位置」（= 与全新安装同形）。
  bool get isDefaultLocation =>
      dataRootPrefValue == null && androidDocumentsLocation == null;

  @override
  String toString() =>
      'DataRootMigrationTarget(picked: $pickedPath, '
      'documents: ${documentsRoot.path}, support: ${supportRoot.path}, '
      'dataRootPref: $dataRootPrefValue, '
      'androidLocation: $androidDocumentsLocation)';
}

/// BUG-1188：把用户挑的目录 [pickedRoot] 解析成 [DataRootMigrationTarget]。
///
/// 挑中**默认位置**时归一化成 [DataRootMigrationTarget.defaultLocation]。接受两种等价
/// 写法：默认 documents 根本身（`<Documents>/Hibiki/data`），或它的 `Hibiki` 伞目录
/// （`<Documents>/Hibiki` —— BUG-1115 的文档指引一直让老用户选的就是这个）。
///
/// 归一化消除的是「同一个物理位置有两种持久化表达」这个歧义：`data_root=<Documents>/
/// Hibiki`（派生 documents/support 两个子目录、把 DB 拖进文档目录）和全新安装的默认形态
/// 指的是同一个地方，却解析成不同布局。留着两种表达，用户按文档整理完就永远回不到新装形态。
///
/// [defaultDocumentsRoot] 传 [AppPaths.defaultLocationDocumentsRoot] 的结果，
/// [platformSupportRoot] 传 `getApplicationSupportDirectory()` 的结果。
DataRootMigrationTarget resolveDataRootMigrationTarget({
  required String pickedRoot,
  required String defaultDocumentsRoot,
  required String platformSupportRoot,
}) {
  final String canonPicked = p.canonicalize(pickedRoot);
  final String canonDefaultDocs = p.canonicalize(defaultDocumentsRoot);
  // 伞目录 = 默认 documents 根的父目录。`defaultDocumentsChildSegments` 恒有 ≥2 段
  // （`Fushi/data`），故伞目录绝不会等于共享的平台 `Documents` 本身——否则「挑 Documents
  // 根」会被误判成默认位置。该不变量由 `data_root_default_location_migration_test.dart`
  // （「挑共享 Documents 根本身不是默认位置」）守卫。
  final String canonUmbrella = p.canonicalize(p.dirname(defaultDocumentsRoot));
  if (canonPicked == canonDefaultDocs || canonPicked == canonUmbrella) {
    return DataRootMigrationTarget.defaultLocation(
      pickedPath: pickedRoot,
      defaultDocumentsRoot: defaultDocumentsRoot,
      platformSupportRoot: platformSupportRoot,
    );
  }
  return DataRootMigrationTarget.customRoot(pickedRoot);
}

class DataRootMigrationRequest {
  const DataRootMigrationRequest({
    required this.oldDocumentsRoot,
    required this.oldSupportRoot,
    required this.target,
    this.closeResources,
    required this.commitLocation,
    required this.documentsTopLevelIncludeNames,
    this.swapLease,
    this.onProgress,
    this.resolvedExecutablePath,
    this.onDiagnostic,
    this.onKeptInOldLocation,
    this.onBrokenLinks,
    this.onPlatformFixedLeft,
    this.platformSupportRoot,
    this.provenance,
    this.journalFile,
  });

  /// 持久化搬移账本（BUG-6371）：平台固定位置（与 `shared_preferences.json` 同目录，不随
  /// 数据根搬走）。非 null 时每搬一项前先记录并刷盘、改写 fast-resume 前记录原字节、
  /// 提交前写 `committing`、提交后写 `committed`。null（旧纯单测）= 只用内存账本。
  final File? journalFile;

  /// 迁移**成功提交并删完旧根之后**回报一行取证摘要（每个根怎么搬的、复制了多少文件 /
  /// 字节、耗时）。调用方写进诊断日志：用户报「迁移后书库空了」时，没有这一行就分不清
  /// 「迁移根本没复制到」和「复制完了、之后被别的东西删掉」（反馈：3.2 GB → 400 MB）。
  /// 引擎 await 它再返回：迁移后紧接着重启，调用方要来得及把摘要落盘。
  final Future<void> Function(String summary)? onDiagnostic;

  /// 迁移**成功**、但旧位置在搬走之后又被写入了内容时回报那些文件：它们不在新根里，所以没有
  /// 随旧根一起删。调用方要让用户知道它们还在哪里。
  final Future<void> Function(List<String> paths)? onKeptInOldLocation;

  /// 迁移**成功**、但有链接没能改指到新位置时回报（每项「链接路径 → 它现在指的地方」）。
  /// 只在同盘改名搬移时出现：跨盘复制建不出链接会在搬之前就拒绝。
  final Future<void> Function(List<String> links)? onBrokenLinks;

  /// 迁移**成功**、但旧位置或新位置的 support 里还留着平台固定项时回报它们：旧版误搬过来、
  /// 现在不再从那里读的（平台目录已有另一份、可再生、或那里没确认是本机用过的）。没有删，要让用户知道。
  final Future<void> Function(List<String> paths)? onPlatformFixedLeft;

  /// 平台 support 目录（`AppPaths.platformSupportRootDirectory()`）。迁移涉及的 support 根
  /// 不是它时，那里还有平台固定项就是旧版误搬、启动时又没能移回的（BUG-6372）：提交之后再
  /// 移一次，仍留下的经 [onPlatformFixedLeft] 告诉用户。null（单测）= 不管。
  final Directory? platformSupportRoot;

  /// 本机用过哪些数据根：确认用过的才从那里移回平台固定项，其余只列出；提交新位置之前也经它
  /// 登记。null（单测）= 都没确认过。
  final DataRootProvenance? provenance;

  /// 旧「内容/书库」根（含 EPUB / 有声书 / 视频封面/字幕/shader / 词典资源 / 缩略图）。
  final Directory oldDocumentsRoot;

  /// 旧「数据库/支持」根（`fushi.db` + 各 `local_audio_*.db`）。
  final Directory oldSupportRoot;

  /// BUG-1188：本次迁移的目标形态（两个根 + 位置如何记录）。见 [DataRootMigrationTarget]。
  final DataRootMigrationTarget target;

  /// 迁移前要完成的运行时关闭：关词典 FFI 句柄、停音频等。引擎在搬任何文件前 `await` 它；
  /// 调用方负责真正关闭全局单例（保持引擎可纯测）。app 里迁移整个跑在
  /// `AppModel.swapDatabaseFiles` 里，句柄在那之前已经关好、库已关，不传。
  final Future<void> Function()? closeResources;

  /// 换库租约（app 里迁移跑在 `AppModel.swapDatabaseFiles` 里时给）：旧 support 根里的开库锁
  /// 文件（[kDatabaseOpenLockFileName]）在整个搬移期间持着排他锁、不随库搬走；新位置提交之后
  /// [DatabaseSwapLease.vacate] 放掉它，旧根才删得掉。
  final DatabaseSwapLease? swapLease;

  /// 迁移全部成功后**提交新位置**：自定义根写 [AppPaths.dataRootPrefKey]；默认位置清掉
  /// 它并把 [AppPaths.documentsLayoutPrefKey] 锚成
  /// [AppPaths.documentsLayoutNested]。作为回调注入而非引擎内直连 SharedPreferences，使
  /// 引擎在纯 Dart 单测里可断言提交内容。抛错 ⇒ 引擎整次回滚（文件搬回旧根 + DB 路径改回）。
  final Future<void> Function(DataRootMigrationTarget target) commitLocation;

  /// 跨盘 copy 阶段的进度回调（可选）。仅在退回逐文件复制（不同卷）时触发：每复制完一个
  /// 文件回报一次 (已复制文件数, 总文件数)。同盘 `rename` 是瞬时原子操作，不产生进度。
  /// 注入给 UI 显示百分比进度条，避免搬大库被误判死机（TODO-959）。null 表示不需要进度。
  final void Function(int copied, int total)? onProgress;

  /// TODO-1182：当前正在运行的可执行文件绝对路径（生产传 `Platform.resolvedExecutable`）。
  /// 引擎据此拒绝把**含正在运行程序的目录 / 其祖先目录**（= 应用安装目录）当数据根——否则
  /// 迁移搬大库遇文件锁失败时，回滚会试图删掉含运行 exe 的整个安装目录（删不掉、留半状态）。
  /// null（旧测试夹具/移动端）→ 跳过该校验，行为与 1182 前一致。
  final String? resolvedExecutablePath;

  /// TODO-1226：documents 根搬移的**顶层项白名单**。
  ///
  /// - `null` ⇒ [oldDocumentsRoot] 是 Fushi 专属目录（自定义数据根的
  ///   `<root>/documents`）：整树搬移、迁移成功后整目录删除（原行为不变）。
  /// - 非 null ⇒ [oldDocumentsRoot] 是**共享用户目录**（默认根 = 平台 `Documents`）：
  ///   只搬基名命中白名单的顶层项（生产传 `AppPaths.fushiOwnedDocumentsEntries`），
  ///   用户自己的文件 / shell junction（My Music 等 ACL 全拒目录）一概不碰；迁移成功
  ///   后**绝不删除** [oldDocumentsRoot] 本体（白名单项已随搬移离开源根）。
  ///
  /// 必填、无默认值：强制每个调用方显式声明源根是否共享目录，杜绝「忘传 → 整树搬走并
  /// 删掉整个用户 Documents」的数据事故。
  final Set<String>? documentsTopLevelIncludeNames;
}

/// 回滚没能搬回的一项：唯一一份在 [from]，原本在 [to]。
typedef DataRootRetainedMove = ({String from, String to});

/// 迁移过程中可恢复的失败：未切换位置。[retained] 与 [leftoverPaths] 都为空 = 旧根完整、
/// 新根半成品已清理。
class DataRootMigrationException implements Exception {
  const DataRootMigrationException(
    this.message, {
    this.cause,
    this.retained = const <DataRootRetainedMove>[],
    this.retainedRoots = const <DataRootRetainedMove>[],
    this.leftoverPaths = const <String>[],
  });
  final String message;
  final Object? cause;

  /// 回滚时没能搬回旧根的每一项。那里是**唯一一份**，调用方必须让用户看到。
  final List<DataRootRetainedMove> retained;

  /// [retained] 归到搬移单位（整棵子树 / 顶层项）之后的位置，项目太多时给用户看这个。
  final List<DataRootRetainedMove> retainedRoots;

  /// 旧根已完整、但新位置上没能删掉的多余副本。留着会让下次迁移以「目标已有数据」被拒。
  final List<String> leftoverPaths;

  @override
  String toString() => <String>[
    'DataRootMigrationException: $message${cause == null ? '' : ' ($cause)'}',
    for (final DataRootRetainedMove r in retained)
      'only copy left at ${r.from}, belongs at ${r.to}',
    for (final String path in leftoverPaths) 'redundant copy left at $path',
  ].join('\n');
}

/// 跨盘复制时两个源路径在**目标文件系统**上是同一个名字：源（Android 内部存储 ext4 /
/// f2fs）区分大小写，目标（`/storage/emulated` 背后的 `/data/media`，casefold）不区分、
/// 还会做 Unicode 归一。照常复制的话后一个文件悄悄覆盖前一个，逐文件字节数校验照样通过，
/// 提交后删源 —— 前一个文件永久丢失。复制前就拒绝，旧根一个字节不动。
class DataRootNameCollisionException extends DataRootMigrationException {
  DataRootNameCollisionException({
    required this.relativePath,
    required this.collidesWith,
  }) : super(
         '目标位置不区分大小写，$relativePath 与 $collidesWith 会落到同一个文件，'
         '已中止迁移，旧根原样保留',
       );

  /// 源根下的相对路径（后到的那一个）。
  final String relativePath;

  /// 与它在目标上撞名的源相对路径；目标上已存在、但无法确定是源里哪一项时是目标里那份
  /// 的相对路径。
  final String collidesWith;
}

/// 仅供单测：[DataRootMigratorTestHooks.onStep] 的注入点。
enum DataRootMigrationStep {
  /// 搬移：一项改名之前。
  moveRename,

  /// 搬移：一个文件写到目标之后、校验之前（目标上已有半成品）。
  moveCopy,

  /// 搬移：把一个复制好的目标文件落盘之前（参数是**目标**路径）。
  moveFlush,

  /// 搬移：删掉占着目标位置的一个空目录之前。
  clearEmptyDirectory,

  /// 搬移：建一条链接之前（含开始复制前的试建）。
  createLink,

  /// 搬移：把一条已随目录改名搬走的链接改指新位置之前。
  rewriteLink,

  /// 回滚：一项改名搬回之前。
  restoreRename,

  /// 回滚：一个文件写回旧根之后、校验之前。
  restoreCopy,

  /// 回滚：把一个写回旧根的文件落盘之前（参数是旧根里的路径）。
  restoreFlush,

  /// 回滚：删掉一个复制出来的文件 / 链接之前。
  discardCopy,

  /// 回滚：把一条改写过的链接换回原来那条之前。
  restoreLink,
}

/// 仅供单测的注入点。随 [DataRootMigrator] 实例走、没有任何静态状态：一条用例超时后残余的
/// 迁移还在跑，也影响不到下一条。
class DataRootMigratorTestHooks {
  const DataRootMigratorTestHooks({
    this.forceCopyFallback = false,
    this.targetFoldsCase,
    this.onStep,
    this.rollbackPasses = 1,
    this.crashAfterJournalWrite,
  });

  /// 跳过同盘 rename、强制走「跨盘 copy + 延迟删源」，单卷临时目录里也能验证它。
  final bool forceCopyFallback;

  /// 覆盖「目标文件系统是否不区分大小写」的探测结果（null = 真探测）。单卷临时目录造不出
  /// 「源区分、目标不区分」（Android 内部 ext4 → `/data/media` casefold）。
  final bool? targetFoldsCase;

  /// 每个 [DataRootMigrationStep] 执行时调用（参数是该步骤的源路径），抛错即模拟该步失败。
  final void Function(DataRootMigrationStep step, String path)? onStep;

  /// 回滚跑几遍，用来验证重复回滚不丢数据。
  final int rollbackPasses;

  /// BUG-6371 测试注入：每次账本事件落盘刷盘后调用（参数是事件类型名，如 `unit` / `copied` /
  /// `resume` / `phase:committing` / `phase:committed`）；`copied_done` 例外，它在文件复制完、
  /// 完成记录还没落盘时调用。返回 true 模拟进程在该刻突然消失
  /// ——直接中止且**不跑**进程内回滚、**不删**账本，把磁盘冻结在崩溃那一刻。
  final bool Function(String event)? crashAfterJournalWrite;
}

/// 账本里记录的迁移目标快照，供启动恢复核对 `shared_preferences` 是否已提交。
class DataRootMoveTargetSnapshot {
  const DataRootMoveTargetSnapshot({
    required this.dataRootPrefValue,
    required this.androidDocumentsLocation,
    required this.isDefaultLocation,
  });

  factory DataRootMoveTargetSnapshot.fromTarget(
    DataRootMigrationTarget target,
  ) => DataRootMoveTargetSnapshot(
    dataRootPrefValue: target.dataRootPrefValue,
    androidDocumentsLocation: target.androidDocumentsLocation,
    isDefaultLocation: target.isDefaultLocation,
  );

  final String? dataRootPrefValue;
  final String? androidDocumentsLocation;
  final bool isDefaultLocation;
}

/// 启动期恢复中断迁移的结果分类。
enum DataRootMoveRecoveryOutcome { rolledBack, completed }

/// 启动期从账本恢复中断迁移的回报。
class DataRootMoveRecoveryReport {
  const DataRootMoveRecoveryReport({
    required this.outcome,
    required this.oldDocumentsRoot,
    required this.oldSupportRoot,
    required this.newDocumentsRoot,
    required this.newSupportRoot,
    this.leftoverPaths = const <String>[],
  });

  final DataRootMoveRecoveryOutcome outcome;
  final String oldDocumentsRoot;
  final String oldSupportRoot;
  final String newDocumentsRoot;
  final String newSupportRoot;
  final List<String> leftoverPaths;
}

/// 启动期发现未完成的搬移账本、但无法自动恢复时抛出（BUG-6371）。
/// 调用方必须停在失败页并展示数据所在位置，**绝不**继续走 `AppPaths.resolve()` 新建空库。
class DataRootMigrationRecoveryException implements Exception {
  const DataRootMigrationRecoveryException(
    this.message, {
    required this.journalPath,
    this.oldDocumentsRoot,
    this.oldSupportRoot,
    this.newDocumentsRoot,
    this.newSupportRoot,
    this.retained = const <DataRootRetainedMove>[],
    this.leftoverPaths = const <String>[],
    this.cause,
  });

  final String message;
  final String journalPath;
  final String? oldDocumentsRoot;
  final String? oldSupportRoot;
  final String? newDocumentsRoot;
  final String? newSupportRoot;
  final List<DataRootRetainedMove> retained;
  final List<String> leftoverPaths;
  final Object? cause;

  @override
  String toString() => <String>[
    message,
    if (oldDocumentsRoot != null) '旧书库目录：$oldDocumentsRoot',
    if (newDocumentsRoot != null) '新书库目录：$newDocumentsRoot',
    if (oldSupportRoot != null) '旧数据库目录：$oldSupportRoot',
    if (newSupportRoot != null) '新数据库目录：$newSupportRoot',
    '搬移账本：$journalPath',
    for (final DataRootRetainedMove r in retained)
      '唯一一份留在 ${r.from}（原位置 ${r.to}）',
    for (final String path in leftoverPaths) '多余副本留在 $path',
    if (cause != null) '原因：$cause',
  ].join('\n');
}

/// 测试专用：模拟进程在账本刷盘后突然消失，跳过进程内回滚。
class _SimulatedPowerLoss implements Exception {
  const _SimulatedPowerLoss(this.event);
  final String event;
}

/// 仅供单测导出：判断异常是否是模拟断电（[_SimulatedPowerLoss]）。
@visibleForTesting
bool isSimulatedPowerLossForTesting(Object error) =>
    error is _SimulatedPowerLoss;

class DataRootMigrator {
  const DataRootMigrator({
    @visibleForTesting this.testHooks = const DataRootMigratorTestHooks(),
  });

  final DataRootMigratorTestHooks testHooks;

  /// support 根顶层的 [name] 不参与搬移、也不算「那里已有数据」：平台固定项（[platformFixedAreaOf]，含持久化
  /// `data_root` 的偏好文件），以及开库 / 换库锁文件——那是旧位置上的协调文件、不是数据，
  /// 搬移期间换库方持着它（Windows 上持着的文件改不了名），提交后放锁、随旧根一起删；数据根标记
  /// （[DataRootProvenance]）证明的是那个目录本身，跟着搬走就成了假证明。
  static bool staysInSupportRoot(String name) =>
      name == kDatabaseOpenLockFileName ||
      name == AppStorageArea.dataRootMarker.relativePath ||
      platformFixedAreaOf(name) != null;

  /// 执行迁移。成功返回新 dataRoot 派生的 (documents, support) 根。
  ///
  /// 步骤：① await 关闭运行时句柄；② 校验新 dataRoot 可建且为空（不覆盖已有数据）；
  /// ③ 把旧 documents/support 整目录搬进新根的 documents/support；④ 改写新根里内置引擎
  /// fast-resume 的绝对 save_path；⑤ 写 data_root pref；⑥ pref 已写成功后尽力删除旧根。
  /// 库不改写：库里的路径是逻辑路径，重启后按新根解析。pref 写入前任一步失败抛
  /// [DataRootMigrationException]，旧根原样保留、新根半成品清理、不写 pref。
  Future<(Directory documents, Directory support)> migrate(
    DataRootMigrationRequest req,
  ) async {
    final Stopwatch elapsed = Stopwatch()..start();
    final Directory newDocs = req.target.documentsRoot;
    final Directory newSupport = req.target.supportRoot;
    // BUG-1188：归一化到默认位置时 DB 本来就躺在平台固定落点（新装的落点也是它）→ support
    // 根根本不需要搬。这一条必须在建搬移计划**之前**判定：源=目标时既不能建搬移计划
    // （rename 到自己），也绝不能跑迁移末尾的旧位置清理
    // （那会把活着的 support 根里除 prefs 外的一切删光，包括刚"搬"过去的 fushi.db）。
    final bool supportUnchanged = p.equals(
      req.oldSupportRoot.path,
      newSupport.path,
    );
    // 目标 support 根已有内容（回到默认位置时 = 平台固定落点里的 `shared_preferences.json`）
    // → 逐顶层项**合并**搬入，不能整目录 rename（Windows 上 dst 非空必失败）。
    final bool mergeSupport =
        !supportUnchanged && await _hasAnyEntryAsync(newSupport);

    await _validateTarget(req, newDocs, newSupport, supportUnchanged);

    // ① 先关运行时句柄（DB/FFI/音频），否则 Windows 上 rename/删源会被占用锁住。
    await req.closeResources?.call();

    // ② 整目录搬动（同盘 rename / 跨盘 copy+verify+delete）。先 documents 再 support；
    //    任一失败 → 回滚已搬的部分，清理新根半成品。
    //
    // support 里不搬的见 [staysInSupportRoot]：默认根迁移时旧 support 根就是平台固定
    // 落点，偏好文件（`data_root` 本身就存在里面，TODO-935/959）等按平台目录读写的东西
    // 搬走就找不着了。
    final List<_MovePlan> moves = <_MovePlan>[
      // documents：共享默认根（白名单非 null）只搬 Fushi 自有顶层项；自定义根整树搬。
      _MovePlan(
        req.oldDocumentsRoot,
        newDocs,
        includeTopLevelNames: req.documentsTopLevelIncludeNames,
      ),
      // BUG-1188：support 根未变（默认位置归一化）⇒ 一个搬移计划都不建。
      if (!supportUnchanged)
        _MovePlan(
          req.oldSupportRoot,
          newSupport,
          includeTopLevelNames: null,
          staysBehind: staysInSupportRoot,
          mergeIntoDestination: mergeSupport,
        ),
    ];
    // TODO-1324（数据完整性铁律）：跨盘复制阶段**刻意保留源**，只有在 fast-resume 改写 +
    // pref 提交都成功后才删除。任何在提交前的中断（崩溃 / 用户强杀卡住的迁移 / 任一步抛错）都能
    // 从**完整未删的旧根**恢复。
    //
    // 跨盘复制的进度也在会话里：累积已复制文件数 + 两子树总文件数（同盘 rename 不计）。
    // 持久化账本（BUG-6371）：动任何文件之前先把初始头原子落盘并刷盘。
    final _MoveJournalWriter? journal = req.journalFile == null
        ? null
        : _MoveJournalWriter(
            req.journalFile!,
            crashHook: testHooks.crashAfterJournalWrite,
          );
    try {
      await journal?.writeHeader(
        oldDocumentsRoot: req.oldDocumentsRoot.path,
        oldSupportRoot: req.oldSupportRoot.path,
        newDocumentsRoot: newDocs.path,
        newSupportRoot: newSupport.path,
        supportUnchanged: supportUnchanged,
        target: DataRootMoveTargetSnapshot.fromTarget(req.target),
        plans: moves,
      );
    } on _SimulatedPowerLoss {
      await journal?.close();
      rethrow;
    } on FileSystemException catch (e) {
      await journal?.close();
      throw DataRootMigrationException('写入搬移进度记录失败，未改动任何文件', cause: e);
    }
    final _CopySession session = _CopySession(
      moves,
      _CopyProgress(req.onProgress),
      journal: journal,
      flushes: FileFlushBatch(
        flush: (String path) => _flush(DataRootMigrationStep.moveFlush, path),
      ),
    );
    try {
      for (final _MovePlan m in moves) {
        await _moveTree(m, session);
      }
      await _collectMovedLinks(session);
      await _createPendingLinks(session);
      // 提交之后就会删源：此前复制的每个文件内容必须已经落盘（BUG-6404）。
      await session.flushes.drain();
    } on _SimulatedPowerLoss {
      await journal?.close();
      rethrow;
    } catch (e, st) {
      await _rollbackAndThrow(
        moves,
        _isFileInUseError(e)
            ? '有文件被占用，无法迁移数据（请关闭正在使用媒体库/音频的功能后重试）'
            : e is DataRootMigrationException
            ? '搬动数据目录失败（${e.message}）'
            : '搬动数据目录失败',
        e,
        st,
        journal: journal,
      );
    }

    // ③ 新根里内置引擎 fast-resume 文件的绝对 save_path 改写到新根（BUG-3541；改写前把
    //    原字节先写进持久化账本并刷盘，BUG-6371；改写失败时已写的文件逐个写回原字节）。
    final DataRootPathRebase resumeRebase;
    try {
      await journal?.recordPhase(_MoveJournalPhase.rebasing);
      resumeRebase = await rebaseEmbeddedTorrentFastResume(
        documentsRoot: newDocs.path,
        docs: DocumentsPathRebaser(
          oldRoot: req.oldDocumentsRoot.path,
          newRoot: newDocs.path,
          scopeTopLevelNames: req.documentsTopLevelIncludeNames,
        ),
        beforeWrite: journal == null
            ? null
            : (File file, Uint8List original) =>
                  journal.recordResumeOriginal(file.path, original),
      );
    } on _SimulatedPowerLoss {
      await journal?.close();
      rethrow;
    } catch (e, st) {
      await _rollbackAndThrow(moves, '改写下载续传文件里的路径失败', e, st, journal: journal);
    }

    // 文件内容在 ② 末尾、改写过的 resume 在 ③ 里各自落盘了；提交前再补目录项。
    await syncDirectoriesToDisk(<String>{
      for (final _MovePlan plan in moves) ...<String>[
        plan.dst.parent.path,
        for (final _MoveUnit unit in plan.units) ...<String>[
          p.dirname(unit.dst),
          for (final _CopiedEntry entry in unit.copied) p.dirname(entry.path),
        ],
      ],
    });

    // ④ 全成功：先提交新位置（自定义根写 data_root / 默认位置清它并锚 nested 布局）；只有
    // 提交成功后才删除旧根。若提交失败，把目录搬回旧位置、fast-resume 改回旧根。提交成功后
    // 删旧根时只删搬走的，平台固定项（其中的 prefs 正是持久化 data_root / documents_layout
    // 的地方）留着。
    // 两个位置能不能恢复要在提交之前判定：提交会改写 data_root，之后就没有旧值可核对了。
    final Directory? platform = supportUnchanged
        ? null
        : req.platformSupportRoot;
    final DataRootProvenance? provenance = req.provenance;
    Future<({ConfirmedDataRoot? root, bool undecided})> confirm(
      Directory support, {
      required bool isCurrent,
    }) async => platform == null || provenance == null
        ? (root: null, undecided: false)
        : await provenance.confirm(
            support: support,
            platform: platform,
            isCurrent: isCurrent,
          );
    final oldConfirmed = await confirm(req.oldSupportRoot, isCurrent: true);
    final newConfirmed = await confirm(newSupport, isCurrent: false);
    try {
      if (platform != null && !p.equals(newSupport.path, platform.path)) {
        await provenance?.adopt(newSupport.path);
      }
      await journal?.recordPhase(_MoveJournalPhase.committing);
      await req.commitLocation(req.target);
    } on _SimulatedPowerLoss {
      await journal?.close();
      rethrow;
    } catch (e, st) {
      // 按做的倒序撤：先按第 ③ 步的记录把改写过的 resume 文件写回原字节（它们此刻还在新根
      // 里），再把文件搬回旧根（BUG-3269）。不再对搬回去的文件跑一遍「新根 → 旧根」的反向
      // 规则：正向改写会规范化路径写法（分隔符等），反向规则还原不出原字节；正向改写前就
      // 指在新根位置的值也会被反向规则误改。跨盘复制时旧根从未改写，写回的是随后被清掉的
      // 新根副本，同样无害。
      await resumeRebase.revert();
      await _rollbackAndThrow(moves, '写入新数据根设置失败', e, st, journal: journal);
    }

    // pref 已成功写入（提交完成）。先落盘提交标记再放锁、删旧根（BUG-6371）。
    try {
      await journal?.recordPhase(_MoveJournalPhase.committed);
    } on _SimulatedPowerLoss {
      await journal?.close();
      rethrow;
    } catch (e) {
      // 提交已成功；账本写失败只记日志，下次启动按 `committing` + prefs 核对仍会补完清理。
      debugPrint('DataRootMigrator: 写入 committed 标记失败: $e');
    }

    // pref 已成功写入（提交完成）。此刻才删除跨盘复制阶段刻意保留的源——遵守本类的
    // 「失败回滚铁律」：pref 提交成功前绝不删源。删源属提交后的清理，不再属关键路径：删不掉
    // 不判失败——校验过的完整数据已在新根、pref 已写、重启读新根；旧根残留留待后续清理。
    if (!supportUnchanged) {
      // 库已经整体搬到新位置、新位置已提交：放掉旧根里的开库锁（删掉锁文件），旧根才删得掉。
      req.swapLease?.vacate();
      await _deleteQuietly(File(databaseOpenLockPath(req.oldSupportRoot.path)));
    }
    final List<String> kept = <String>[];
    // 从自定义位置迁出后不会再有人去旧根里找误搬的平台固定项，趁现在再移一次；迁进以前用过
    // 的位置时，那里也可能还留着一些（校验不拿它们当数据）。没确认用过的只列出、不导入
    // （[DataRootProvenance]）。
    final List<String> fixedLeft = <String>[];
    final List<String> fixedReports = <String>[];
    if (platform != null) {
      for (final (Directory support, (:root, :undecided)) in [
        (req.oldSupportRoot, oldConfirmed),
        (newSupport, newConfirmed),
      ]) {
        try {
          bool unfinished = undecided;
          if (root != null) {
            final PlatformFixedRestoreReport restored =
                await restorePlatformFixedEntries(root);
            if (!restored.isEmpty) fixedReports.add('$restored');
            unfinished = restored.failures.isNotEmpty;
          }
          final List<String> left = await platformFixedLeftovers(
            support: support,
            platform: platform,
          );
          fixedLeft.addAll(left);
          // 迁走了、也处理完了：旧根不再是本机的数据根。有没移成的就先留着登记，之后每次
          // 启动再试（`restorePlatformFixedEntriesAtStartup`）。
          if (!unfinished &&
              support == req.oldSupportRoot &&
              !p.equals(support.path, platform.path)) {
            await provenance?.release(
              support.path,
              keepListed: left.any(
                (String path) =>
                    platformFixedAreaOf(p.basename(path)) ==
                    AppStorageArea.secureStorage,
              ),
            );
          }
        } on FileSystemException catch (e) {
          fixedReports.add('$e');
        }
      }
    }
    for (final _MovePlan m in moves) {
      await _discardLinkAsides(m);
      kept.addAll(await _clearOldLocation(m));
    }
    await journal?.delete();
    if (kept.isNotEmpty) await req.onKeptInOldLocation?.call(kept);
    if (fixedLeft.isNotEmpty) await req.onPlatformFixedLeft?.call(fixedLeft);
    if (session.brokenLinks.isNotEmpty) {
      await req.onBrokenLinks?.call(session.brokenLinks);
    }

    await req.onDiagnostic?.call(
      <String>[
        describeMigrationForDiagnostics(
          moves: <(String, String, bool)>[
            for (final _MovePlan m in moves)
              (m.src.path, m.dst.path, m.deferredCopy),
          ],
          supportUnchanged: supportUnchanged,
          copiedFiles: session.progress.copiedFiles,
          copiedBytes: session.progress.copiedBytes,
          elapsed: elapsed.elapsed,
        ),
        ...fixedReports,
      ].join('\n'),
    );
    return (newDocs, newSupport);
  }

  /// 迁移成功后的取证摘要（[DataRootMigrationRequest.onDiagnostic]）。[moves] 每项是
  /// （源根, 目标根, 是否走了跨盘复制）；同盘 rename 不产生复制计数。
  @visibleForTesting
  static String describeMigrationForDiagnostics({
    required List<(String, String, bool)> moves,
    required bool supportUnchanged,
    required int copiedFiles,
    required int copiedBytes,
    required Duration elapsed,
  }) {
    final StringBuffer out = StringBuffer();
    for (final (String src, String dst, bool copied) in moves) {
      out.writeln(
        '$src -> $dst: ${copied ? 'copy + verify, source deleted' : 'rename'}',
      );
    }
    if (supportUnchanged) out.writeln('support root unchanged');
    final double mb = copiedBytes / (1024 * 1024);
    out.write(
      'copied $copiedFiles files, ${mb.toStringAsFixed(1)} MB, '
      '${(elapsed.inMilliseconds / 1000).toStringAsFixed(1)} s',
    );
    return out.toString();
  }

  Future<void> _validateTarget(
    DataRootMigrationRequest req,
    Directory newDocs,
    Directory newSupport,
    bool supportUnchanged,
  ) async {
    final String canonNew = p.canonicalize(req.target.pickedPath);
    // BUG-1115：共享 documents 根（白名单选择性搬移）下的**非白名单**子目录是安全目标
    // ——搬移只动白名单顶层项，新根在整个过程里是旁观者。这让老安装能把散落在用户
    // `Documents` 根下的 16 个 Fushi 目录一键收进 `Documents\Fushi`。白名单为 null
    // （Fushi 专属根、整树搬移语义）时不适用：那时新根真会被连同整棵树搬走。
    final Set<String>? whitelist = req.documentsTopLevelIncludeNames;
    final bool nestedInSharedDocuments =
        whitelist != null &&
        AppPaths.isSafeNestedTargetInSharedDocuments(
          sharedDocumentsRoot: req.oldDocumentsRoot.path,
          newDataRoot: req.target.pickedPath,
          ownedEntries: whitelist,
        );
    if (canonNew == p.canonicalize(req.oldDocumentsRoot.path) ||
        canonNew == p.canonicalize(req.oldSupportRoot.path) ||
        (PathContainment.local(req.oldDocumentsRoot.path).contains(canonNew) &&
            !nestedInSharedDocuments) ||
        PathContainment.local(req.oldSupportRoot.path).contains(canonNew)) {
      throw const DataRootMigrationException('新数据根不能位于旧数据目录内部');
    }
    // TODO-1182：拒绝把含正在运行 exe 的目录（安装目录）或其祖先目录当数据根。否则搬大库
    // 遇文件锁失败回滚时会试图删掉含运行程序的整个安装目录（删不掉、留半状态、pref 没写）。
    final String? exe = req.resolvedExecutablePath;
    if (exe != null && exe.trim().isNotEmpty) {
      final String canonExe = p.canonicalize(exe);
      if (PathContainment.local(canonNew).contains(canonExe)) {
        throw const DataRootMigrationException(
          '新数据根不能是应用安装目录（含正在运行的程序），请另选一个空目录',
        );
      }
    }
    // 目标的 documents/support 根若已存在且非空 → 拒绝（不覆盖已有数据）。
    // TODO-1324：用**异步** list 探测，绝不在主 isolate 上同步递归列目录——用户挑的目标可能
    // 含庞大预存子树，同步 listSync(recursive) 会卡死 UI 线程（黑屏/转圈）。
    //
    // BUG-1188 两处收窄：
    //  - support 根未变时**不检查**（它当然非空——里面正是本次要保留在原地的 DB）。
    //  - 检查目标 support 根时**忽略不参与搬移的顶层项**（[staysInSupportRoot]）：归一化回
    //    默认位置时目标就是平台固定落点，偏好文件、日志、扩展副本一直住在那儿、app 每次启动
    //    都往里写，它们的存在不代表「那里已有一份别的数据」（BUG-6373）。其余任何残留（比如
    //    一个陈旧的 fushi.db）仍照拒。
    if (newDocs.existsSync() && await _hasAnyFileAsync(newDocs)) {
      throw const DataRootMigrationException('目标数据根已存在数据，拒绝覆盖');
    }
    if (!supportUnchanged &&
        newSupport.existsSync() &&
        await _hasAnyFileAsync(
          newSupport,
          ignoreTopLevel: staysInSupportRoot,
        )) {
      throw const DataRootMigrationException('目标数据根已存在数据，拒绝覆盖');
    }
  }

  /// 启动期恢复中断的数据根搬移（BUG-6371）。必须在 `AppPaths.resolve()` 与开库之前调用。
  ///
  /// 账本不存在返回 null。账本损坏、读不了、或未提交且回滚后仍有唯一一份滞留新位置时抛
  /// [DataRootMigrationRecoveryException]（保留账本，绝不新建空库）。
  /// 复用进程内的同一份 [_rollbackMoves] / [_clearOldLocation] / [_discardLinkAsides] 代码。
  ///
  /// 同一份账本同一时刻只恢复一次：已有一次在跑时，后来的调用等它的结果（两个恢复同时搬
  /// 同一批文件，会把对方搬到一半的当成冲突）。跑完就不再共享，下次调用重新读账本。
  static Future<DataRootMoveRecoveryReport?> recoverFromJournal({
    required File journalFile,
    required Future<bool> Function(DataRootMoveTargetSnapshot target)
    isTargetCommitted,
    DataRootMigrator migrator = const DataRootMigrator(),
  }) {
    final String key = p.canonicalize(journalFile.path);
    return _recoveriesInFlight[key] ??=
        _recoverFromJournal(
          journalFile: journalFile,
          isTargetCommitted: isTargetCommitted,
          migrator: migrator,
        ).whenComplete(() {
          _recoveriesInFlight.remove(key);
        });
  }

  static final Map<String, Future<DataRootMoveRecoveryReport?>>
  _recoveriesInFlight = <String, Future<DataRootMoveRecoveryReport?>>{};

  static Future<DataRootMoveRecoveryReport?> _recoverFromJournal({
    required File journalFile,
    required Future<bool> Function(DataRootMoveTargetSnapshot target)
    isTargetCommitted,
    required DataRootMigrator migrator,
  }) async {
    if (!await journalFile.exists()) return null;
    final _ParsedMoveJournal journal;
    try {
      journal = await _readMoveJournal(journalFile);
    } on FormatException catch (e) {
      throw DataRootMigrationRecoveryException(
        '数据位置搬移记录损坏，无法自动恢复，已停止启动以免新建空库',
        journalPath: journalFile.path,
        cause: e,
      );
    } on FileSystemException catch (e) {
      throw DataRootMigrationRecoveryException(
        '读取数据位置搬移记录失败，无法自动恢复，已停止启动以免新建空库',
        journalPath: journalFile.path,
        cause: e,
      );
    }

    final bool committed = switch (journal.phase) {
      _MoveJournalPhase.committed => true,
      _MoveJournalPhase.committing => await isTargetCommitted(journal.target),
      _MoveJournalPhase.moving || _MoveJournalPhase.rebasing => false,
    };

    if (committed) {
      if (!journal.supportUnchanged) {
        await _deleteQuietly(
          File(databaseOpenLockPath(journal.oldSupportRoot)),
        );
      }
      final List<String> leftovers = <String>[];
      for (final _MovePlan plan in journal.moves) {
        await migrator._discardLinkAsides(plan);
        leftovers.addAll(await migrator._clearOldLocation(plan));
      }
      await _deleteQuietly(journalFile);
      return DataRootMoveRecoveryReport(
        outcome: DataRootMoveRecoveryOutcome.completed,
        oldDocumentsRoot: journal.oldDocumentsRoot,
        oldSupportRoot: journal.oldSupportRoot,
        newDocumentsRoot: journal.newDocumentsRoot,
        newSupportRoot: journal.newSupportRoot,
        leftoverPaths: leftovers,
      );
    }

    // 未提交：按与进程内回滚相同的倒序撤销——先还原改写过的 fast-resume 原字节，再把搬走
    // 的文件搬回旧根、删掉本次复制出来的副本。
    final List<DataRootRetainedMove> resumeErrors = <DataRootRetainedMove>[];
    for (final _SavedResumeFile resume in journal.resumes.reversed) {
      final File target = File(resume.path);
      if (!await target.exists()) continue;
      final File temp = File('${target.path}.rebase-tmp');
      try {
        await temp.writeAsBytes(resume.originalBytes, flush: true);
        await temp.rename(target.path);
      } on FileSystemException catch (e) {
        debugPrint('DataRootMigrator: 启动恢复还原 resume 失败 ${target.path}: $e');
        await _deleteQuietly(temp);
        resumeErrors.add((from: target.path, to: target.path));
      }
    }
    final _RollbackReport report = await migrator._rollbackMoves(journal.moves);
    final List<DataRootRetainedMove> retained = <DataRootRetainedMove>[
      ...resumeErrors,
      ...report.retained,
    ];
    if (retained.isNotEmpty) {
      throw DataRootMigrationRecoveryException(
        '上次数据位置搬移中途中断，自动恢复未能搬回全部数据，已停止启动以免新建空库',
        journalPath: journalFile.path,
        oldDocumentsRoot: journal.oldDocumentsRoot,
        oldSupportRoot: journal.oldSupportRoot,
        newDocumentsRoot: journal.newDocumentsRoot,
        newSupportRoot: journal.newSupportRoot,
        retained: List<DataRootRetainedMove>.unmodifiable(retained),
        leftoverPaths: List<String>.unmodifiable(report.leftovers),
      );
    }
    await _deleteQuietly(journalFile);
    return DataRootMoveRecoveryReport(
      outcome: DataRootMoveRecoveryOutcome.rolledBack,
      oldDocumentsRoot: journal.oldDocumentsRoot,
      oldSupportRoot: journal.oldSupportRoot,
      newDocumentsRoot: journal.newDocumentsRoot,
      newSupportRoot: journal.newSupportRoot,
      leftoverPaths: List<String>.unmodifiable(report.leftovers),
    );
  }

  /// 同卷直接 `rename`（原子、瞬时）；跨卷（rename 抛 errno 18 / EXDEV / Windows 17）
  /// 或沙箱/权限层拒绝 rename 但允许逐文件写入时，退回逐文件 copy + 字节数校验，校验
  /// 通过才删源。源不存在 → 视为空内容，建空目标根。
  ///
  /// [_MovePlan.isSelective]（平台固定项，或 TODO-1226 共享根白名单）时**不能**用
  /// 整目录 rename（会把不该搬的项一起搬走），退回逐顶层项搬移。非选择性（自定义根的
  /// documents / support 搬移）时保留原子 rename 快路径，行为逐字节不变。
  Future<void> _moveTree(_MovePlan plan, _CopySession session) async {
    final Directory src = plan.src;
    final Directory dst = plan.dst;
    if (!await src.exists()) {
      // 旧根某子树不存在（如全新装从未产出有声书目录）：建空目标，无内容可搬。
      await plan.ensureDestination(journal: session.journal);
      return;
    }
    if (plan.isSelective) {
      // 选择性搬移：白名单外 / 平台固定的顶层项留在原地（TODO-1226 / BUG-6372）。
      await _moveTreeSelective(plan, session);
      return;
    }
    await dst.parent.create(recursive: true);
    await _moveUnit(plan, src, dst.path, session);
  }

  /// 搬一项（整棵子树，或选择性搬移里的一个顶层项），并在动手之前记进 [_MovePlan.units]。
  /// 整树与选择性搬移共用这一条路径，回滚也只认这份账本。
  ///
  /// 优先同卷 `rename`；跨卷或沙箱/权限层拒绝 rename 时复制并校验，**不立即删源**。
  /// TODO-1324：源记在账本里，只有提交成功后才删（中断安全）。
  Future<void> _moveUnit(
    _MovePlan plan,
    FileSystemEntity entity,
    String target,
    _CopySession session,
  ) async {
    final _MoveUnit unit = _MoveUnit(entity.path, target);
    final int unitIndex = plan.units.length;
    plan.units.add(unit);
    await _claimTarget(plan, target, journal: session.journal);
    if (!testHooks.forceCopyFallback) {
      try {
        // 先落盘意图再改名（BUG-6371）：中断后恢复据此知道要去 target 找回来。
        await session.journal?.recordUnit(
          plan.journalIndex,
          unitIndex,
          unit.src,
          unit.dst,
          _MoveUnitState.moved,
        );
        // Windows 上刚关闭的 DB/音频/FFI 句柄可能滞后释放，或 Defender/索引器短暂锁住
        // 树里某个文件 → rename 返回锁码 5/32/33；有界退避重试把瞬态锁转成成功。
        // 同盘原子 rename：源随之移走（单条 syscall、near-instant），无需延迟删源。
        await _withLockRetry(() async {
          testHooks.onStep?.call(DataRootMigrationStep.moveRename, unit.src);
          await entity.rename(target);
        });
        unit.state = _MoveUnitState.moved;
        return;
      } on _SimulatedPowerLoss {
        rethrow;
      } on FileSystemException catch (e) {
        // 改名报错不等于没改成（File Provider 超时、重试时第一次其实已生效）：以磁盘为准，
        // 源已经不在、目标在，就是搬过去了——不认这笔账，回滚就会漏掉它。
        if (!await _exists(unit.src) && await _exists(target)) {
          unit.state = _MoveUnitState.moved;
          return;
        }
        if (!_shouldCopyAfterRenameFailure(e)) rethrow;
      }
      await _claimTarget(plan, target, journal: session.journal);
    }
    await _requireLinksReproducible(session);
    // 先记账并刷盘再复制：复制到一半抛错或断电，回滚与恢复都知道 target 是本次写出来的半成品。
    unit.state = _MoveUnitState.copied;
    await session.journal?.recordUnit(
      plan.journalIndex,
      unitIndex,
      unit.src,
      unit.dst,
      _MoveUnitState.copied,
    );
    if (entity is Directory) {
      await _copyTreeVerified(
        entity,
        Directory(target),
        session,
        unit.copied,
        planIndex: plan.journalIndex,
        unitIndex: unitIndex,
      );
    } else if (entity is Link) {
      session.pendingLinks.add(
        _PendingLink.copy(
          entity.path,
          target,
          ledger: unit.copied,
          planIndex: plan.journalIndex,
          unitIndex: unitIndex,
        ),
      );
    } else if (entity is File) {
      // BUG-1869：顶层单文件也是一个进度单元——先计入分母再复制，否则分子会越过分母
      //（support 根顶层的 fushi.db / -wal / -shm 各多算一次 → 「623 / 620」）。
      session.progress.addToTotal(1);
      final int bytes = await _copyFileVerified(
        entity,
        File(target),
        p.basename(target),
        ledger: unit.copied,
        journal: session.journal,
        planIndex: plan.journalIndex,
        unitIndex: unitIndex,
      );
      await session.flushes.add(target, bytes);
      session.progress.fileCopied(bytes);
    }
  }

  /// 第一次要靠复制搬移时跑一次：把还没搬走的源里的链接 / junction 全找出来，逐条在目标盘上
  /// 试建一次。复制搬不动链接本身，建不出来（Windows 没有建符号链接的权限、Android 共享存储
  /// 不支持）就在一个字节都没复制之前拒绝并说清是哪一条，不能报成功却悄悄少内容。跨盘时第一
  /// 项改名就会失败，所以此刻还什么都没搬。
  Future<void> _requireLinksReproducible(_CopySession session) async {
    if (session.linksChecked) return;
    session.linksChecked = true;
    int probes = 0;
    Future<void> check(_MovePlan plan, Link link) async {
      String? target;
      try {
        target = await link.target();
        testHooks.onStep?.call(DataRootMigrationStep.createLink, link.path);
        Directory at = plan.dst;
        while (!await at.exists() && at.parent.path != at.path) {
          at = at.parent;
        }
        final Link probe = Link(
          p.join(
            at.path,
            '.fushi-link-probe-'
            '${DateTime.now().microsecondsSinceEpoch}-${probes++}',
          ),
        );
        await probe.create(target);
        await probe.delete();
      } on FileSystemException catch (e) {
        throw DataRootMigrationException(
          '目标位置建不了链接，没法照原样搬过去：${link.path}'
          '${target == null ? '' : ' → $target'}（${e.osError ?? e.message}）。'
          '请先把这条链接移走或换成真实文件',
        );
      }
    }

    for (final _MovePlan plan in session.plans) {
      if (!await plan.src.exists()) continue;
      await for (final FileSystemEntity top in plan.src.list(
        followLinks: false,
      )) {
        if (!plan.shouldMoveTopLevel(p.basename(top.path))) continue;
        if (top is Link) await check(plan, top);
        if (top is! Directory) continue;
        await for (final FileSystemEntity e in listTree(top.path)) {
          if (e is Link) await check(plan, e);
        }
      }
    }
  }

  /// 改名搬走的内容里需要改写的链接，排进 [_CopySession.pendingLinks]（BUG-6372）。
  ///
  /// 目录整棵改名时链接原样跟过去：绝对目标还指着旧位置（提交后就没了），相对目标指到搬走
  /// 的内容之外时换了目录层级也对不上。规则与跨盘复制同一条（[_CopySession.relocate]），
  /// 只是这里链接已经在新位置上。每项搬走的内容只遍历这一次；读不了的目录记进
  /// [_CopySession.brokenLinks]，不让整次迁移失败。
  Future<void> _collectMovedLinks(_CopySession session) async {
    void unreadable(String path, Object error) {
      debugPrint('DataRootMigrator: 查不了链接 $path: $error');
      session.brokenLinks.add(path);
    }

    Future<void> collect(_MovePlan plan, _MoveUnit unit, Link link) async {
      final String rel = p.relative(link.path, from: unit.dst);
      final String source = rel == '.' ? unit.src : p.join(unit.src, rel);
      final String target;
      try {
        target = await link.target();
      } on FileSystemException catch (e) {
        return unreadable(link.path, e);
      }
      if (session.relocateLink(target, source: source, path: link.path) !=
          target) {
        session.pendingLinks.add(
          _PendingLink.rewrite(
            source,
            link.path,
            target: target,
            unit: unit,
            planIndex: plan.journalIndex,
            unitIndex: plan.units.indexOf(unit),
          ),
        );
      }
    }

    for (final _MovePlan plan in session.plans) {
      for (final _MoveUnit unit in plan.units) {
        if (unit.state != _MoveUnitState.moved) continue;
        final FileSystemEntityType type = await FileSystemEntity.type(
          unit.dst,
          followLinks: false,
        );
        if (type == FileSystemEntityType.link) {
          await collect(plan, unit, Link(unit.dst));
        } else if (type == FileSystemEntityType.directory) {
          // 一个子目录读不了只报它，遍历接着往下走。
          await for (final FileSystemEntity e in listTree(unit.dst).handleError(
            (Object e) => unreadable(
              e is FileSystemException ? e.path ?? unit.dst : unit.dst,
              e,
            ),
          )) {
            if (e is Link) await collect(plan, unit, e);
          }
        }
      }
    }
  }

  /// 所有文件都就位之后才建链接：Windows 上链接分「指向目录」与「指向文件」两种，由建的
  /// 那一刻目标是什么决定，指向同一棵树里还没复制到的目录就会建错。
  Future<void> _createPendingLinks(_CopySession session) async {
    List<_PendingLink> pending = session.pendingLinks;
    bool onlyReady = true;
    while (pending.isNotEmpty) {
      final List<_PendingLink> later = <_PendingLink>[];
      for (final _PendingLink link in pending) {
        final String sourceTarget =
            link.sourceTarget ?? await Link(link.source).target();
        final String target = session.relocateLink(
          sourceTarget,
          source: link.source,
          path: link.path,
        );
        final String resolved = p.isAbsolute(target)
            ? target
            : p.join(p.dirname(link.path), target);
        if (onlyReady &&
            await FileSystemEntity.type(resolved) ==
                FileSystemEntityType.notFound) {
          later.add(link); // 指向另一条还没建的链接，或本来就悬空。
          continue;
        }
        final _MoveUnit? unit = link.unit;
        if (unit != null) {
          await _rewriteMovedLink(
            session,
            unit,
            link.path,
            sourceTarget,
            target,
            planIndex: link.planIndex,
            unitIndex: link.unitIndex,
          );
          continue;
        }
        if (await _exists(link.path)) {
          throw DataRootNameCollisionException(
            relativePath: p.basename(link.source),
            collidesWith: p.basename(link.path),
          );
        }
        testHooks.onStep?.call(DataRootMigrationStep.createLink, link.source);
        final int entryIndex = link.ledger!.length;
        link.ledger!.add(
          _CopiedEntry.link(
            link.source,
            link.path,
            sourceTarget: sourceTarget,
            target: target,
          ),
        );
        await session.journal?.recordCopiedLink(
          link.planIndex,
          link.unitIndex,
          entryIndex,
          source: link.source,
          dst: link.path,
          sourceTarget: sourceTarget,
          target: target,
        );
        await Link(link.path).create(target);
      }
      if (later.length == pending.length) onlyReady = false;
      pending = later;
    }
  }

  /// 把 [path] 这条已搬走的链接改成指向 [target]。先在旁边建好新的，再把原来那条挪到一边
  /// （[_linkAside]）换上——原来那条留到提交之后才删，回滚换回的就是它本身，junction 不会
  /// 变成符号链接。建不出来（Windows 没有建符号链接的权限）时原来那条不动，记下来告诉用户：
  /// 数据都在，不值得为一条链接让整次迁移失败。
  Future<void> _rewriteMovedLink(
    _CopySession session,
    _MoveUnit unit,
    String path,
    String sourceTarget,
    String target, {
    required int planIndex,
    required int unitIndex,
  }) async {
    final Link fresh = Link('$path.fushi-link-new');
    final String aside = _linkAside(path);
    final String rel = p.relative(path, from: unit.dst);
    try {
      testHooks.onStep?.call(DataRootMigrationStep.rewriteLink, path);
      if (await _exists(fresh.path) || await _exists(aside)) {
        throw FileSystemException('temporary link name is taken', path);
      }
      await fresh.create(target);
      // 先记账并刷盘再动原来那条（BUG-6371）。
      final String storedRel = rel == '.' ? '' : rel;
      unit.rewrittenLinks.add((rel: storedRel, target: target));
      await session.journal?.recordRewrittenLink(
        planIndex,
        unitIndex,
        storedRel,
        target,
      );
      await Link(path).rename(aside);
      await fresh.rename(path);
    } on _SimulatedPowerLoss {
      rethrow;
    } on FileSystemException catch (e) {
      debugPrint('DataRootMigrator: 链接改不了 $path → $target: $e');
      if (!await _exists(path) && await _exists(aside)) {
        await Link(aside).rename(path);
      }
      if (await FileSystemEntity.isLink(fresh.path)) {
        await _deleteQuietly(fresh);
      }
      session.brokenLinks.add('$path → $sourceTarget');
    }
  }

  /// 改写链接时原来那条的暂存位置。
  static String _linkAside(String path) => '$path.fushi-link-old';

  /// 提交成功：原来那些链接不再需要。
  Future<void> _discardLinkAsides(_MovePlan plan) async {
    for (final _MoveUnit unit in plan.units) {
      for (final _RewrittenLink link in unit.rewrittenLinks) {
        await _deleteQuietly(Link(_linkAside(link.under(unit.dst))));
      }
    }
  }

  /// 回滚：把 [unit] 里改写过的链接换回原来那条，可以重复执行。
  ///
  /// 搬回之前先在新位置原地换（[report] 为 null），之后搬的就是原来那些链接；那一遍没换成的
  /// 搬回之后再试，此时暂存的那条可能跟着目录回了旧位置，也可能还留在新位置（搬的就是这条
  /// 链接本身时），都换到旧位置去。还不行才记进 [report]。
  Future<void> _restoreRewrittenLinks(
    _MoveUnit unit,
    _RollbackReport? report,
  ) async {
    for (final _RewrittenLink link in unit.rewrittenLinks) {
      final String moved = link.under(unit.dst);
      final String back = link.under(unit.src);
      final List<String> places = <String>[moved, if (report != null) back];
      for (final String place in places) {
        final String aside = _linkAside(place);
        try {
          if (!await _exists(aside)) continue;
          testHooks.onStep?.call(DataRootMigrationStep.restoreLink, back);
          for (final String path in places) {
            if (!await _exists(path)) continue;
            final bool ours =
                await FileSystemEntity.isLink(path) &&
                p.equals(await Link(path).target(), link.target);
            if (!ours) {
              throw FileSystemException('replaced by something else', path);
            }
            await Link(path).delete();
          }
          final bool toBack = report != null && await _exists(p.dirname(back));
          await Link(aside).rename(toBack ? back : place);
        } on FileSystemException catch (e) {
          debugPrint('DataRootMigrator: 链接换不回去 $aside → $back: $e');
          report?.retained.add((from: aside, to: back));
          report?.retainedRoots.add((from: aside, to: back));
        }
      }
    }
  }

  /// 确认 [target] 是空位，之后写在那里的一切才都算本次迁移的。
  ///
  /// 已经被占（[_validateTarget] 之后才冒出来的内容、或目标文件系统把两个源名字当成同一个）
  /// 就拒绝：`File.rename` 会直接覆盖同名文件，回滚按名字清理还会把别人的内容删掉。只有
  /// 目录、没有任何文件的空壳可以让位，删掉的空目录记进 [_MovePlan.removedEmptyDirectories]，
  /// 回滚时建回来。
  Future<void> _claimTarget(
    _MovePlan plan,
    String target, {
    _MoveJournalWriter? journal,
  }) async {
    final FileSystemEntityType type = await FileSystemEntity.type(
      target,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) return;
    for (final _MoveUnit other in plan.units) {
      if (other.state != _MoveUnitState.untouched &&
          other.dst.toLowerCase() == target.toLowerCase()) {
        throw DataRootNameCollisionException(
          relativePath: p.basename(target),
          collidesWith: p.basename(other.dst),
        );
      }
    }
    if (type != FileSystemEntityType.directory) {
      throw DataRootMigrationException('目标位置已有同名内容，拒绝覆盖：$target');
    }
    final List<String> empties = <String>[target];
    await for (final FileSystemEntity e in listTree(target)) {
      if (e is! Directory) {
        throw DataRootMigrationException('目标位置已有同名内容，拒绝覆盖：$target');
      }
      empties.add(e.path);
    }
    // 由深到浅、非递归地删：列举之后若又有文件写进来，删除会失败而不是带走它。
    empties.sort((String a, String b) => b.length.compareTo(a.length));
    for (final String dir in empties) {
      try {
        testHooks.onStep?.call(DataRootMigrationStep.clearEmptyDirectory, dir);
        await journal?.recordRemovedEmptyDir(plan.journalIndex, dir);
        await Directory(dir).delete();
      } on _SimulatedPowerLoss {
        rethrow;
      } on FileSystemException catch (e) {
        // Windows 对只读目录与被占用的目录报同一个「拒绝访问」。空目录里没有文件可占用，
        // 按「文件被占用」报会让用户去关程序，怎么关都没用。
        throw DataRootMigrationException(
          '目标位置已有一个删不掉的空目录（可能是只读或没有权限），请先手动删除它：$dir'
          '（${e.osError ?? e.message}）',
        );
      }
      plan.removedEmptyDirectories.add(dir);
    }
  }

  /// 选择性搬移：逐个搬 [plan] 源根顶层项到目标根，跳过 [_MovePlan.shouldMoveTopLevel]
  /// 判为不搬的项（平台固定项 / TODO-1226 白名单外的用户文件与 junction，留在源根
  /// 原地）。每个顶层项优先同卷 `rename`；跨卷退回 copy+verify+delete（子目录整树、
  /// 文件逐个），保持与整目录搬移一致的字节校验与跨盘语义。不搬的项既不复制也不删除。
  Future<void> _moveTreeSelective(_MovePlan plan, _CopySession session) async {
    final Directory src = plan.src;
    final Directory dst = plan.dst;
    await plan.ensureDestination(journal: session.journal);
    // 顶层项列举（非递归）：仅一层、成本低，保持同步无碍主 isolate。递归大树的开销在
    // _copyTreeVerified 的 _preflightCopySource（已异步化）里，不在此。
    for (final FileSystemEntity entity in src.listSync(
      recursive: false,
      followLinks: false,
    )) {
      final String name = p.basename(entity.path);
      if (!plan.shouldMoveTopLevel(name)) continue; // 白名单外 / 平台固定项留原地。
      await _moveUnit(plan, entity, p.join(dst.path, name), session);
    }
  }

  // POSIX EXDEV=18；Windows ERROR_NOT_SAME_DEVICE=17。
  static bool _isCrossDeviceErrorCode(int? code) => code == 18 || code == 17;

  static bool _shouldCopyAfterRenameFailure(FileSystemException e) {
    return _shouldCopyAfterRenameErrorCode(
      e.osError?.errorCode,
      isMacOS: Platform.isMacOS,
    );
  }

  static bool _shouldCopyAfterRenameErrorCode(
    int? code, {
    required bool isMacOS,
  }) {
    // macOS sandboxed apps can receive EPERM/EACCES for directory rename into
    // a user-selected security-scoped folder. File Provider-backed Documents
    // (notably iCloud Drive) can instead time out the domain-crossing rename
    // with ETIMEDOUT=60. In both cases individual file copy/delete still works.
    // Falling back is safe: if copy or source delete fails, the caller rolls the
    // new root back and leaves the old root intact.
    return _isCrossDeviceErrorCode(code) ||
        code == 1 ||
        code == 13 ||
        (isMacOS && code == 60);
  }

  @visibleForTesting
  static bool shouldCopyAfterRenameFailureForTesting(
    int errorCode, {
    bool isMacOS = false,
  }) => _shouldCopyAfterRenameErrorCode(errorCode, isMacOS: isMacOS);

  /// 仅供单测：直接驱动跨盘复制 + 进度回报，不依赖伪造 EXDEV/EXDEV-17 错误。复制 [src]
  /// 整树到 [dst] 并按真实文件数回报 (copied, total)，与生产跨盘路径走同一份逻辑。
  @visibleForTesting
  Future<void> copyTreeWithProgressForTesting(
    Directory src,
    Directory dst,
    void Function(int copied, int total) onProgress,
  ) async {
    final _CopySession session = _CopySession(
      const <_MovePlan>[],
      _CopyProgress(onProgress),
      flushes: FileFlushBatch(),
    );
    await _copyTreeVerified(src, dst, session, <_CopiedEntry>[]);
    await _createPendingLinks(session);
    await session.flushes.drain();
  }

  Future<void> _copyTreeVerified(
    Directory src,
    Directory dst,
    _CopySession session,
    List<_CopiedEntry> ledger, {
    int planIndex = 0,
    int unitIndex = 0,
  }) async {
    await dst.parent.create(recursive: true);
    if (!await dst.exists()) {
      final int entryIndex = ledger.length;
      ledger.add(_CopiedEntry.directory(src.path, dst.path));
      await session.journal?.recordCopiedDirectory(
        planIndex,
        unitIndex,
        entryIndex,
        src.path,
        dst.path,
      );
      await dst.create();
    }
    // 复制前先把源过一遍（一次异步遍历）：数文件给进度分母，同时在一个字节都没复制之前
    // 拒掉「搬过去会丢」的源——目标不区分大小写时只差大小写的两项。
    // TODO-1324：用**异步** list——搬大库时同步 listSync(recursive) 会把主 isolate 卡到
    // OS 层遍历完（黑屏/转圈冻结、进度条不动、被误判死机）。
    final bool targetFoldsCase =
        testHooks.targetFoldsCase ??
        await _directoryFoldsCase(
          dst,
          ledger,
          journal: session.journal,
          planIndex: planIndex,
          unitIndex: unitIndex,
        );
    final int fileCount = await _preflightCopySource(
      src,
      targetFoldsCase: targetFoldsCase,
    );
    // 数清的总数并入全局分母，逐文件复制时累加分子。
    session.progress.addToTotal(fileCount);
    await for (final FileSystemEntity entity in listTree(src.path)) {
      final String rel = p.relative(entity.path, from: src.path);
      final String target = p.join(dst.path, rel);
      if (entity is Directory) {
        // 目标子树是本次新建的空目录，目录项在建之前就「已经在」，只能是目标文件系统把它
        // 和前面某个源项当成了同一个名字（大小写之外还有 Unicode 归一，预检按小写比对覆盖
        // 不全）。照建就是把两个目录静默并成一个，所以兜底拒绝；文件的同一检查在
        // [_copyFileVerified] 里。递归列举先给出目录、后给出其中内容，父目录一定由本循环
        // 先建好。
        if (await FileSystemEntity.type(target, followLinks: false) !=
            FileSystemEntityType.notFound) {
          throw DataRootNameCollisionException(
            relativePath: rel,
            collidesWith: _existingNameAt(target, dst.path) ?? rel,
          );
        }
        final int entryIndex = ledger.length;
        ledger.add(_CopiedEntry.directory(entity.path, target));
        await session.journal?.recordCopiedDirectory(
          planIndex,
          unitIndex,
          entryIndex,
          entity.path,
          target,
        );
        await Directory(target).create();
      } else if (entity is Link) {
        session.pendingLinks.add(
          _PendingLink.copy(
            entity.path,
            target,
            ledger: ledger,
            planIndex: planIndex,
            unitIndex: unitIndex,
          ),
        );
      } else if (entity is File) {
        final int bytes = await _copyFileVerified(
          entity,
          File(target),
          rel,
          ledger: ledger,
          journal: session.journal,
          planIndex: planIndex,
          unitIndex: unitIndex,
        );
        await session.flushes.add(target, bytes);
        session.progress.fileCopied(bytes);
      }
    }
  }

  /// [dir]（已存在、可写）所在文件系统是否不区分大小写：建一个带大写字母的探针文件，
  /// 看小写名能不能找到它。Android `/storage/emulated`（`/data/media` casefold）、Windows
  /// NTFS、macOS APFS 默认都不区分；Android 内部存储与 Linux ext4 区分。探测失败按「不
  /// 区分」处理——宁可预检多拦，复制循环里的逐项兜底仍然保证不覆盖。
  static Future<bool> _directoryFoldsCase(
    Directory dir,
    List<_CopiedEntry> ledger, {
    _MoveJournalWriter? journal,
    int planIndex = 0,
    int unitIndex = 0,
  }) async {
    final String stamp = DateTime.now().microsecondsSinceEpoch.toString();
    final File probe = File(p.join(dir.path, '.Fushi-Case-Probe-$stamp'));
    final int entryIndex = ledger.length;
    ledger.add(_CopiedEntry.file(null, probe.path));
    await journal?.recordCopiedFileStart(
      planIndex,
      unitIndex,
      entryIndex,
      null,
      probe.path,
      null,
    );
    try {
      await probe.writeAsBytes(const <int>[], flush: true);
      return await File(p.join(dir.path, '.fushi-case-probe-$stamp')).exists();
    } on FileSystemException {
      return true;
    } finally {
      try {
        if (await probe.exists()) await probe.delete();
      } on FileSystemException {
        // 探针删不掉不影响迁移；它在账本上，失败回滚会再清一次。
      }
    }
  }

  /// 复制前遍历 [src]：返回普通文件数；[targetFoldsCase] 时两个相对路径只差大小写就抛
  /// [DataRootNameCollisionException]。链接不追、不计进度（TODO-1226），但会在目标上照样
  /// 建出来，所以参与撞名比对。
  static Future<int> _preflightCopySource(
    Directory src, {
    required bool targetFoldsCase,
  }) async {
    int files = 0;
    final Map<String, String> byFoldedPath = <String, String>{};
    // followLinks: false —— 绝不追 symlink/junction：用户 Documents 里的 shell junction
    // （My Music 等）ACL 全拒，追进去 list 直接 errno 5 硬炸（TODO-1226）。
    await for (final FileSystemEntity e in listTree(src.path)) {
      final String rel = p.relative(e.path, from: src.path);
      if (e is File) files++;
      if (!targetFoldsCase) continue;
      final String first = byFoldedPath.putIfAbsent(
        foldedRelativePathForCollision(rel),
        () => rel,
      );
      if (first != rel) {
        throw DataRootNameCollisionException(
          relativePath: rel,
          collidesWith: first,
        );
      }
    }
    return files;
  }

  /// 不区分大小写的文件系统上两个相对路径是否算同一个名字的比对键：分隔符归一 + 小写。
  /// 只是预检的近似（不做 Unicode 归一 / 全量 casefold），漏掉的由复制循环逐项兜底。
  @visibleForTesting
  static String foldedRelativePathForCollision(String relativePath) =>
      relativePath.replaceAll('\\', '/').toLowerCase();

  /// [target] 在目标上实际占着的那一项的相对路径（目录里按不区分大小写找回真实名字），
  /// 找不到返回 null。只用于报错信息。
  static String? _existingNameAt(String target, String dstRoot) {
    try {
      final Directory parent = File(target).parent;
      final String wanted = p.basename(target).toLowerCase();
      for (final FileSystemEntity e in parent.listSync(followLinks: false)) {
        if (p.basename(e.path).toLowerCase() == wanted) {
          return p.relative(e.path, from: dstRoot);
        }
      }
    } on FileSystemException {
      return null;
    }
    return null;
  }

  /// 跨盘复制的最小单元：单文件 copy + 字节数校验，返回字节数。[label] 只进错误信息
  /// （相对路径或顶层名）。整树路径与选择性搬移的顶层单文件共用，两边校验口径不可能漂移。
  ///
  /// [dst] 必须还不存在：目标都是本次迁移新建的子树，写之前就在的同名项只能来自目标文件
  /// 系统把两个源名字当成同一个（见 [DataRootNameCollisionException]）。`File.copy` 会
  /// 直接覆盖，事后的字节数校验比的是**后写的那份**，发现不了前一份被冲掉。
  ///
  /// 给了 [ledger] 就在写之前记账，写完补上两边的大小与修改时间，之后据此认出「还是不是
  /// 本次写的那份」「源有没有再被改过」。
  Future<int> _copyFileVerified(
    File src,
    File dst,
    String label, {
    DataRootMigrationStep step = DataRootMigrationStep.moveCopy,
    List<_CopiedEntry>? ledger,
    _MoveJournalWriter? journal,
    int planIndex = 0,
    int unitIndex = 0,
  }) async {
    await dst.parent.create(recursive: true);
    if (await FileSystemEntity.type(dst.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw DataRootNameCollisionException(
        relativePath: label,
        collidesWith: _existingNameAt(dst.path, dst.parent.path) ?? label,
      );
    }
    final int entryIndex = ledger?.length ?? -1;
    final _CopiedEntry entry = _CopiedEntry.file(src.path, dst.path);
    ledger?.add(entry);
    entry.sourceStamp = await _stampOf(src.path);
    if (ledger != null) {
      await journal?.recordCopiedFileStart(
        planIndex,
        unitIndex,
        entryIndex,
        src.path,
        dst.path,
        entry.sourceStamp,
      );
    }
    await src.copy(dst.path);
    testHooks.onStep?.call(step, src.path);
    final int srcLen = await src.length();
    final int dstLen = await dst.length();
    if (srcLen != dstLen) {
      throw DataRootMigrationException(
        '跨盘复制校验失败：$label 字节数不一致（$srcLen != $dstLen）',
      );
    }
    if (ledger != null) {
      entry.stamp = await _stampOf(dst.path);
      journal?.recordCopiedFileDone(
        planIndex,
        unitIndex,
        entryIndex,
        entry.stamp,
      );
    }
    return srcLen;
  }

  Future<void> _flush(DataRootMigrationStep step, String path) async {
    testHooks.onStep?.call(step, path);
    await flushFileToDisk(path);
  }

  /// 三个失败出口（搬移 / 续传改写 / 提交）共用：回滚，再按回滚的真实结果抛错。全部搬回、
  /// 副本也清干净了才说「已回滚到旧根」（BUG-2071 / BUG-2072）；其余情形具体位置在异常字段
  /// 里，由界面按用户语言写出来。
  Future<Never> _rollbackAndThrow(
    List<_MovePlan> moves,
    String reason,
    Object cause,
    StackTrace stackTrace, {
    _MoveJournalWriter? journal,
  }) async {
    _RollbackReport report = _RollbackReport();
    for (int pass = 0; pass < testHooks.rollbackPasses; pass++) {
      report = await _rollbackMoves(moves);
    }
    // 只有没有唯一一份滞留新位置时才删账本；否则留着给下次启动继续恢复并阻止开空库（BUG-6371）。
    if (report.retained.isEmpty) {
      await journal?.delete();
    } else {
      await journal?.close();
    }
    if (report.retained.isNotEmpty || report.leftovers.isNotEmpty) {
      Error.throwWithStackTrace(
        DataRootMigrationException(
          report.retained.isNotEmpty
              ? '$reason，且部分数据没能搬回旧位置'
              : '$reason，旧位置的数据完整，但新位置有副本没能删掉',
          cause: cause,
          retained: List<DataRootRetainedMove>.unmodifiable(report.retained),
          retainedRoots: List<DataRootRetainedMove>.unmodifiable(
            report.retainedRoots,
          ),
          leftoverPaths: List<String>.unmodifiable(report.leftovers),
        ),
        stackTrace,
      );
    }
    // 撞名拒绝原样上抛：调用方要给用户讲清是哪两个文件，包成泛化的「搬动失败」就只剩
    // 一句看不出原因的话。
    if (cause is DataRootNameCollisionException) {
      Error.throwWithStackTrace(cause, stackTrace);
    }
    Error.throwWithStackTrace(
      DataRootMigrationException('$reason，已回滚到旧根', cause: cause),
      stackTrace,
    );
  }

  /// 按账本倒序撤销 [moves]，返回没能还原干净的部分。绝不抛错：
  /// 单项失败不影响其余项。可以重复执行——判断依据是磁盘上的现状，已经还原的项是空操作。
  ///
  /// 只删两种东西：源仍在旧根、确实是本次写出的副本（[_MoveUnit.copied]），和本次自建且已经
  /// 空了的目标目录。用户选定的 newRoot 本体（TODO-1182）、合并搬入时先于迁移就在的内容（BUG-1188）
  /// 都不在账本上，碰不到。
  Future<_RollbackReport> _rollbackMoves(List<_MovePlan> moves) async {
    final _RollbackReport report = _RollbackReport();
    for (final _MovePlan plan in moves.reversed) {
      for (final _MoveUnit unit in plan.units.reversed) {
        await _rollbackUnit(unit, report);
      }
      try {
        // 非递归：还有东西（没搬回的数据、别人放进来的文件）就删不掉，正是要的结果。
        if (plan.createdDestination && await plan.dst.exists()) {
          await plan.dst.delete();
        }
      } on FileSystemException catch (e) {
        debugPrint('DataRootMigrator: 目标目录未清空，保留 ${plan.dst.path}: $e');
      }
      for (final String dir in plan.removedEmptyDirectories) {
        try {
          if (!await _exists(dir)) await Directory(dir).create(recursive: true);
        } on FileSystemException catch (e) {
          debugPrint('DataRootMigrator: 重建原有空目录失败 $dir: $e');
        }
      }
    }
    return report;
  }

  Future<void> _rollbackUnit(_MoveUnit unit, _RollbackReport report) async {
    switch (unit.state) {
      case _MoveUnitState.untouched:
        return;
      case _MoveUnitState.moved:
        await _restoreRewrittenLinks(unit, null);
        if (!await _restoreEntry(unit.dst, unit.src, report, topLevel: true)) {
          report.retainedRoots.add((from: unit.dst, to: unit.src));
        }
        await _restoreRewrittenLinks(unit, report);
      case _MoveUnitState.copied:
        // 提交前绝不删源（TODO-1324），源理应还在；万一不在，副本就是唯一一份。
        if (!await _exists(unit.src)) {
          if (await _exists(unit.dst)) {
            report.retained.add((from: unit.dst, to: unit.src));
            report.retainedRoots.add((from: unit.dst, to: unit.src));
          }
          return;
        }
        report.leftovers.addAll(
          await _deleteLedgerEntries(
            unit.copied,
            pathOf: (_CopiedEntry e) => e.path,
            isOurs: _isUntouchedCopy,
            step: DataRootMigrationStep.discardCopy,
          ),
        );
    }
  }

  /// 删掉账本 [entries] 上的东西：先文件与链接，再由深到浅非递归删目录。[isOurs] 不认的
  /// （别的程序改过）与账本之外的一概不动，装着它们的目录自然也删不掉。
  ///
  /// 返回该删却删不掉的路径。锁按整批等，不是每个文件各等一遍：几千个文件同时被占时不会
  /// 等上几小时。
  Future<List<String>> _deleteLedgerEntries(
    List<_CopiedEntry> entries, {
    required String? Function(_CopiedEntry entry) pathOf,
    required Future<bool> Function(_CopiedEntry entry) isOurs,
    DataRootMigrationStep? step,
  }) async {
    List<_CopiedEntry> pending = <_CopiedEntry>[
      for (final _CopiedEntry e in entries.reversed)
        if (e.type != FileSystemEntityType.directory && pathOf(e) != null) e,
    ];
    for (int attempt = 0; pending.isNotEmpty; attempt++) {
      final List<_CopiedEntry> failed = <_CopiedEntry>[];
      bool locked = false;
      for (final _CopiedEntry e in pending) {
        final String path = pathOf(e)!;
        try {
          if (!await _exists(path)) continue;
          if (!await isOurs(e)) {
            debugPrint('DataRootMigrator: 已被别的程序改过，保留 $path');
            continue;
          }
          if (step != null) testHooks.onStep?.call(step, path);
          await (await _entityAt(path)).delete();
        } on FileSystemException catch (error) {
          debugPrint('DataRootMigrator: 删不掉 $path: $error');
          locked = locked || _isWindowsLockCode(error.osError?.errorCode);
          failed.add(e);
        }
      }
      pending = failed;
      if (!locked || attempt >= _lockRetryAttempts) break;
      await Future<void>.delayed(_lockRetryBackoff * (attempt + 1));
    }
    final List<String> undeleted = <String>[
      for (final _CopiedEntry e in pending) pathOf(e)!,
    ];
    for (final _CopiedEntry e in entries.reversed) {
      final String? path = pathOf(e);
      if (e.type != FileSystemEntityType.directory || path == null) continue;
      if (!await _deleteIfEmpty(path)) undeleted.add(path);
    }
    return undeleted;
  }

  /// 删掉空目录 [path]。里面还有东西（或已经不在）不算失败；空着却删不掉返回 false。
  static Future<bool> _deleteIfEmpty(String path) async {
    final Directory dir = Directory(path);
    try {
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.directory) {
        return true;
      }
      if (!await dir.list(followLinks: false).isEmpty) return true;
      await _withLockRetry(() => dir.delete());
      return true;
    } on FileSystemException catch (e) {
      debugPrint('DataRootMigrator: 空目录删不掉 $path: $e');
      return false;
    }
  }

  /// 目标上的这一项还是不是本次写出来的那份。没写完的（没有 [_CopiedEntry.stamp]）必是；
  /// 大小或修改时间变了再比一遍内容——续传文件改写后又写回原字节的，内容仍与源一致。
  static Future<bool> _isUntouchedCopy(_CopiedEntry e) async {
    if (e.type == FileSystemEntityType.link) {
      return await FileSystemEntity.type(e.path, followLinks: false) ==
              FileSystemEntityType.link &&
          p.equals(await Link(e.path).target(), e.target!);
    }
    final _Stamp? stamp = e.stamp;
    if (stamp == null || await _stampOf(e.path) == stamp) return true;
    final String? source = e.source;
    return source != null && await _sameFileContent(File(e.path), File(source));
  }

  /// 源在复制之后没有再被改过，也就是新根里那份仍是最新的，可以删源。
  static Future<bool> _isUntouchedSource(_CopiedEntry e) async =>
      e.type == FileSystemEntityType.link
      ? await FileSystemEntity.type(e.source!, followLinks: false) ==
                FileSystemEntityType.link &&
            await Link(e.source!).target() == e.sourceTarget
      : await _stampOf(e.source!) == e.sourceStamp;

  static Future<_Stamp?> _stampOf(String path) async {
    final FileStat stat = await FileStat.stat(path);
    return stat.type == FileSystemEntityType.file
        ? (size: stat.size, modified: stat.modified)
        : null;
  }

  /// 把 [from] 搬回 [back]，返回是否已经没有数据只剩在 [from] 里。
  ///
  /// 先整项改名；改不动（锁、权限、旧位置又被建出了同名目录）就逐个子项搬，单个文件再退到
  /// 「复制 → 校验 → 删副本」。任何时刻每个文件都至少有一份完整的：旧位置上已有的内容不
  /// 覆盖、不删除（那可能是搬走之后新写的），写坏的半份只删自己刚写的那份。
  Future<bool> _restoreEntry(
    String from,
    String back,
    _RollbackReport report, {
    bool topLevel = false,
  }) async {
    bool keep(String why) {
      debugPrint('DataRootMigrator: $why，保留 $from');
      report.retained.add((from: from, to: back));
      return false;
    }

    try {
      final FileSystemEntityType type = await FileSystemEntity.type(
        from,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) {
        // 两边都看不到（如外接盘掉线）不能当成「已搬回」。
        return await _exists(back) || keep('两边都看不到');
      }
      final FileSystemEntity entity = await _entityAt(from);
      if (!await _exists(back)) {
        Future<void> rename() async {
          testHooks.onStep?.call(DataRootMigrationStep.restoreRename, from);
          await Directory(p.dirname(back)).create(recursive: true);
          await entity.rename(back);
        }

        try {
          // 只有整项值得等锁释放；拆开后逐个子项再各等几秒，坏盘上会等到没有尽头。
          await (topLevel ? _withLockRetry(rename) : rename());
          return true;
        } on FileSystemException catch (e) {
          debugPrint('DataRootMigrator: 改名搬回失败，改为逐项搬回 $from: $e');
          if (!await _exists(from)) {
            return await _exists(back) || keep('两边都看不到');
          }
        }
      }
      if (entity is Directory) {
        final FileSystemEntityType backType = await FileSystemEntity.type(
          back,
          followLinks: false,
        );
        if (backType != FileSystemEntityType.notFound &&
            backType != FileSystemEntityType.directory) {
          return keep('旧位置已被别的内容占用');
        }
        await Directory(back).create(recursive: true);
        bool restored = true;
        for (final FileSystemEntity child
            in await entity.list(followLinks: false).toList()) {
          if (!await _restoreEntry(
            child.path,
            p.join(back, p.basename(child.path)),
            report,
          )) {
            restored = false;
          }
        }
        if (restored && !await _deleteIfEmpty(from)) report.leftovers.add(from);
        return restored;
      }
      if (entity is Link) {
        if (await _exists(back)) return keep('旧位置已有同名内容');
        await Link(back).create(await entity.target());
        await _discardRestored(entity, report);
        return true;
      }
      final File file = File(from);
      if (await _exists(back)) {
        // 上一遍回滚已经写回、只是副本没删掉：内容一致就算搬回。
        if (!await _sameFileContent(file, File(back))) {
          return keep('旧位置已有内容不同的同名文件');
        }
        await _discardRestored(file, report);
        return true;
      }
      try {
        await _copyFileVerified(
          file,
          File(back),
          from,
          step: DataRootMigrationStep.restoreCopy,
        );
        await _flush(DataRootMigrationStep.restoreFlush, back);
      } on DataRootNameCollisionException {
        rethrow; // 刚被别人占上的位置，不是自己写的半份。
      } catch (_) {
        if (await _exists(back)) await File(back).delete();
        rethrow;
      }
      await _discardRestored(file, report);
      return true;
    } catch (e) {
      return keep('搬回失败（$e）');
    }
  }

  /// 删掉已经在旧位置有完整一份的副本；删不掉不影响数据，记进报告。
  static Future<void> _discardRestored(
    FileSystemEntity entity,
    _RollbackReport report,
  ) async {
    if (!await _deleteQuietly(entity)) report.leftovers.add(entity.path);
  }

  static Future<bool> _deleteQuietly(FileSystemEntity entity) async {
    try {
      if (await _exists(entity.path)) await entity.delete();
      return true;
    } on FileSystemException catch (e) {
      debugPrint('DataRootMigrator: 删不掉 ${entity.path}: $e');
      return false;
    }
  }

  static Future<bool> _sameFileContent(File a, File b) async {
    if (await FileSystemEntity.type(b.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return false;
    }
    if (await a.length() != await b.length()) return false;
    const int chunk = 1 << 20;
    final RandomAccessFile ra = await a.open();
    try {
      final RandomAccessFile rb = await b.open();
      try {
        while (true) {
          final Uint8List ba = await ra.read(chunk);
          final Uint8List bb = await rb.read(chunk);
          if (!listEquals(ba, bb)) return false;
          if (ba.isEmpty) return true;
        }
      } finally {
        await rb.close();
      }
    } finally {
      await ra.close();
    }
  }

  static Future<bool> _exists(String path) async =>
      await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.notFound;

  static Future<FileSystemEntity> _entityAt(String path) async =>
      switch (await FileSystemEntity.type(path, followLinks: false)) {
        FileSystemEntityType.directory => Directory(path),
        FileSystemEntityType.link => Link(path),
        _ => File(path),
      };

  /// TODO-1182：判断异常是否为「文件被占用」类（仅 Windows 有意义）。搬移/删源时若目标位置
  /// 或源文件被其它句柄（词典/音频/杀软/资源管理器）锁住，Windows 返回
  /// ERROR_ACCESS_DENIED(5) / ERROR_SHARING_VIOLATION(32) / ERROR_LOCK_VIOLATION(33)。
  /// 命中则由 [migrate] 抛出明确的「文件被占用」提示，而非静默回滚成泛化失败。
  static bool _isFileInUseError(Object? e) {
    if (!Platform.isWindows) return false;
    if (e is DataRootMigrationException) return _isFileInUseError(e.cause);
    if (e is FileSystemException) {
      return _isWindowsLockCode(e.osError?.errorCode);
    }
    return false;
  }

  /// Windows「文件被占用」错误码：ERROR_ACCESS_DENIED(5) / ERROR_SHARING_VIOLATION(32)
  /// / ERROR_LOCK_VIOLATION(33)。与平台判定分离，便于跨平台单测分类逻辑。
  static bool _isWindowsLockCode(int? code) =>
      code == 5 || code == 32 || code == 33;

  @visibleForTesting
  static bool isWindowsLockCodeForTesting(int code) => _isWindowsLockCode(code);

  /// 有界退避重试次数与基础退避。迁移整库时至少有一个文件被短暂锁住的概率不低
  /// （我方刚关闭的句柄异步释放滞后、Defender 实时扫描刚复制的大文件、资源管理器/
  /// 索引器持句柄）——这些锁通常数百毫秒内自行释放。与词典导入 BUG-050 的 rename
  /// 抗锁重试同构：只对 Windows 锁码 5/32/33 重试，非锁错误立即上抛。
  static const int _lockRetryAttempts = 6;
  static const Duration _lockRetryBackoff = Duration(milliseconds: 250);

  /// 对可能命中 Windows 文件锁的文件系统操作做有界退避重试。仅当异常是
  /// [FileSystemException] 且错误码是 Windows 锁码（[_isWindowsLockCode]）时重试；
  /// 跨盘 EXDEV(17/18)、POSIX EPERM/EACCES(1/13) 等**非锁**错误立即上抛（不无谓重试，
  /// 保留原有的跨盘 copy 回退 / 校验失败语义）。POSIX 生产永不产出 5/32/33，故此路径
  /// 在非 Windows 上透明无副作用。
  static Future<void> _withLockRetry(
    Future<void> Function() op, {
    int maxAttempts = _lockRetryAttempts,
    Duration backoff = _lockRetryBackoff,
  }) async {
    for (int attempt = 0; ; attempt++) {
      try {
        await op();
        return;
      } on FileSystemException catch (e) {
        final bool lock = _isWindowsLockCode(e.osError?.errorCode);
        if (!lock || attempt >= maxAttempts) rethrow;
        await Future<void>.delayed(backoff * (attempt + 1));
      }
    }
  }

  @visibleForTesting
  static Future<void> withLockRetryForTesting(
    Future<void> Function() op, {
    int maxAttempts = 3,
    Duration backoff = Duration.zero,
  }) => _withLockRetry(op, maxAttempts: maxAttempts, backoff: backoff);

  /// 提交成功后清掉 [plan] 的旧位置，返回搬走之后又在那里出现、不在新根里的文件。
  ///
  /// 只删两种东西：账本上确认已在新根、之后没再被改过的源，和空目录。旧实现整棵递归删，
  /// 搬移期间别的程序往旧位置写的文件会一起没掉。共享的用户 `Documents`（TODO-1226）只看
  /// 本次搬走的那几项，目录本体与其余内容不碰。没参与搬移的（平台固定项，app 迁移中途就在
  /// 往里写日志）留着，也不当成要用户处理的内容回报。
  Future<List<String>> _clearOldLocation(_MovePlan plan) async {
    final Set<String> redundant = <String>{};
    for (final _MoveUnit unit in plan.units) {
      if (unit.state == _MoveUnitState.copied) {
        redundant.addAll(await _deleteSourceAfterVerifiedCopy(unit));
      }
    }
    final List<String> remaining = <String>[];
    try {
      if (plan.includeTopLevelNames != null) {
        for (final _MoveUnit unit in plan.units) {
          remaining.addAll(await _sweepEmptyDirectories(unit.src));
        }
      } else if (await plan.src.exists()) {
        for (final FileSystemEntity top
            in await plan.src.list(followLinks: false).toList()) {
          if (!plan.shouldMoveTopLevel(p.basename(top.path))) continue;
          remaining.addAll(await _sweepEmptyDirectories(top.path));
        }
        await _deleteIfEmpty(plan.src.path);
      }
    } on FileSystemException catch (e) {
      // 已经提交：清理出什么错都不能再说成迁移失败。
      debugPrint('DataRootMigrator: 旧位置清理中断 ${plan.src.path}: $e');
    }
    // 删不掉的源在新根里已有完整一份，是多余的残留，不是新内容。
    return <String>[
      for (final String path in remaining)
        if (!redundant.contains(path)) path,
    ];
  }

  /// 跨盘 copy+verify **已成功**并提交后删源，返回删不掉的（被占用等；数据已在新根，不判迁移
  /// 失败，TODO-935 授权的次级降级，避免「整库已复制完却因删源被占用而回滚、位置没变」）。
  /// 复制之后又被改过的源不删：新根里那份不是最新的。
  Future<List<String>> _deleteSourceAfterVerifiedCopy(_MoveUnit unit) =>
      _deleteLedgerEntries(
        unit.copied,
        pathOf: (_CopiedEntry e) => e.source,
        isOurs: _isUntouchedSource,
      );

  /// 删掉 [path] 底下的空目录（含它自己），返回剩下的文件与链接。
  static Future<List<String>> _sweepEmptyDirectories(String path) async {
    final FileSystemEntityType type = await FileSystemEntity.type(
      path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) return const <String>[];
    if (type != FileSystemEntityType.directory) return <String>[path];
    final List<String> remaining = <String>[];
    try {
      for (final FileSystemEntity child in await Directory(
        path,
      ).list(followLinks: false).toList()) {
        remaining.addAll(await _sweepEmptyDirectories(child.path));
      }
    } on FileSystemException catch (e) {
      debugPrint('DataRootMigrator: 旧位置读不了，保留 $path: $e');
      return <String>[...remaining, path];
    }
    await _deleteIfEmpty(path);
    return remaining;
  }

  /// TODO-1324：**异步** list（非 listSync）——绝不在主 isolate 上同步递归列大目录（冻结 UI）。
  ///
  /// BUG-1188：[ignoreTopLevel] 认的**顶层**项整棵跳过（目标 support 根里不参与搬移的那些）。
  /// 只看顶层，子目录里的同名文件照常算数据。
  static Future<bool> _hasAnyFileAsync(
    Directory dir, {
    bool Function(String name)? ignoreTopLevel,
  }) async {
    // followLinks: false —— 同 [_preflightCopySource]：不追 junction/symlink（TODO-1226）。
    await for (final FileSystemEntity e in dir.list(
      recursive: false,
      followLinks: false,
    )) {
      if (ignoreTopLevel?.call(p.basename(e.path)) ?? false) continue;
      // 链接也算已有内容：它是别人放在这里的，迁移不能当空位占用。
      if (e is! Directory) return true;
      await for (final FileSystemEntity nested in listTree(e.path)) {
        if (nested is! Directory) return true;
      }
    }
    return false;
  }

  /// 目录是否**存在且含任何顶层项**（文件/目录/链接都算）。BUG-1188 用它判定目标 support
  /// 根需不需要走「合并搬入」——目标已有内容时整目录 rename 在 Windows 上必失败。
  static Future<bool> _hasAnyEntryAsync(Directory dir) async {
    if (!await dir.exists()) return false;
    await for (final FileSystemEntity _ in dir.list(
      recursive: false,
      followLinks: false,
    )) {
      return true;
    }
    return false;
  }

  /// 内置 torrent 引擎的 fast-resume 目录 `<documents>/anime_downloads/resume`
  /// （[EngineStorageArea.torrentFastResume] 在 app 上的落点，
  /// `DownloadCenterHost.startDownloadCenter` 取的是同一个区域）。
  static String embeddedTorrentFastResumeDirectory(String documentsRoot) =>
      EngineStorageArea.torrentFastResume.pathUnder(documentsRoot);

  /// BUG-3541：把 [documentsRoot] 下内置引擎 fast-resume 文件里的绝对 `save_path`
  /// 按 [docs] 改写。
  ///
  /// `ht_load_resume_dir` 原样读回 resume 里记的 save_path；默认下载根
  /// `<documents>/anime_downloads/content` 随数据根搬走后不改写，种子就指向已搬空的
  /// 旧目录。作用域判据与 DB 路径改写是同一个 [DocumentsPathRebaser]：用户自选的
  /// 外部下载根不在搬移作用域内，原样保留；已改写过的路径首段不在白名单里，天然
  /// 幂等。
  ///
  /// 先在内存里算好全部新字节，再逐个「写临时文件 → 原子替换」；中途写失败就把
  /// 已替换的文件写回原字节再抛出——要么全改、要么全不改。不是合法 resume 的文件
  /// （libtorrent 本来也加载不了）原样跳过。返回值可在后续步骤失败时 [DataRootPathRebase.revert]。
  /// 本构建不带内置引擎（iOS）时没有这种文件，什么都不做。
  ///
  /// 调用方必须保证引擎已经停下（`DownloadCenterHost.releaseEmbeddedTorrentForDataRootMove`
  /// 先强制落一次 resume 再关 session）：否则引擎之后的落盘会把旧路径写回来。
  static Future<DataRootPathRebase> rebaseEmbeddedTorrentFastResume({
    required String documentsRoot,
    required DocumentsPathRebaser docs,
    Future<void> Function(File file, Uint8List originalBytes)? beforeWrite,
  }) async =>
      await downloadsFeature.orNull?.rebaseTorrentFastResume(
        embeddedTorrentFastResumeDirectory(documentsRoot),
        docs.rebase,
        beforeWrite: beforeWrite,
      ) ??
      const _NothingRebased();
}

/// 没有要改写的文件。
final class _NothingRebased implements DataRootPathRebase {
  const _NothingRebased();

  @override
  Future<void> revert() async {}
}

/// 一项搬移的真实状态，决定回滚怎么撤。
enum _MoveUnitState {
  /// 还没动，或改名失败、什么都没搬：回滚不碰目标位置。
  untouched,

  /// 已改名过去：数据只在目标位置，必须搬回。
  moved,

  /// 复制过去（可能只写了一半）：源仍在旧根，目标上的是可以删的副本。
  copied,
}

class _MoveUnit {
  _MoveUnit(this.src, this.dst);
  final String src;
  final String dst;
  _MoveUnitState state = _MoveUnitState.untouched;

  /// 复制时本次在目标上建出来的每一样东西，按建的先后（父目录在前）。
  final List<_CopiedEntry> copied = <_CopiedEntry>[];

  /// 改名搬走之后改指过的链接。
  final List<_RewrittenLink> rewrittenLinks = <_RewrittenLink>[];
}

/// 一条改指过的链接：[rel] 是相对搬移单位的路径（单位本身就是链接时为空），[target] 是改写
/// 后的目标，回滚靠它认出「这条是本次写的」。
typedef _RewrittenLink = ({String rel, String target});

extension on _RewrittenLink {
  String under(String root) => rel.isEmpty ? root : p.join(root, rel);
}

typedef _Stamp = ({int size, DateTime modified});

/// 复制出来的一个文件 / 目录 / 链接。
class _CopiedEntry {
  _CopiedEntry.file(this.source, this.path)
    : type = FileSystemEntityType.file,
      sourceTarget = null,
      target = null;
  _CopiedEntry.directory(this.source, this.path)
    : type = FileSystemEntityType.directory,
      sourceTarget = null,
      target = null;
  _CopiedEntry.link(
    this.source,
    this.path, {
    required this.sourceTarget,
    required this.target,
  }) : type = FileSystemEntityType.link;

  /// null = 没有对应的源（探针文件）。
  final String? source;
  final String path;
  final FileSystemEntityType type;

  /// 源在开始复制那一刻、目标在校验通过那一刻的大小与修改时间；后者为 null = 没写完。
  _Stamp? sourceStamp;
  _Stamp? stamp;

  /// 链接在两边各指向哪里。
  final String? sourceTarget;
  final String? target;
}

/// 等文件都就位再处理的一条链接：跨盘复制要在 [path] 新建的，或随目录改名搬到了 [path]、
/// 要改指的（[unit] 非 null）。[source] 是它在旧位置的路径。
class _PendingLink {
  _PendingLink.copy(
    this.source,
    this.path, {
    required this.ledger,
    required this.planIndex,
    required this.unitIndex,
  }) : sourceTarget = null,
       unit = null;
  _PendingLink.rewrite(
    this.source,
    this.path, {
    required String target,
    required this.unit,
    required this.planIndex,
    required this.unitIndex,
  }) : sourceTarget = target,
       ledger = null;
  final String source;
  final String path;
  final int planIndex;
  final int unitIndex;

  /// 原来的目标；复制的从源上现读。
  final String? sourceTarget;
  final List<_CopiedEntry>? ledger;
  final _MoveUnit? unit;
}

/// 一次迁移里所有复制共用的状态。
class _CopySession {
  _CopySession(
    this.plans,
    this.progress, {
    required this.flushes,
    this.journal,
  });
  final List<_MovePlan> plans;
  final _CopyProgress progress;
  final _MoveJournalWriter? journal;

  /// 复制好、还没落盘的目标文件；提交前必须刷空。
  final FileFlushBatch flushes;
  final List<_PendingLink> pendingLinks = <_PendingLink>[];
  bool linksChecked = false;

  /// 没能改指到新位置的链接，成功后告诉用户。
  final List<String> brokenLinks = <String>[];

  /// 旧位置上的链接 [source] 搬到 [path] 之后该写什么目标，才与原来指向同一样东西：目标在
  /// 本次搬走的内容里就指它的新位置（旧位置提交后会删掉，照抄就成了断链），否则指原处。相对
  /// 目标在新位置仍对得上就原样照抄，对不上才换成绝对路径。
  String relocateLink(
    String target, {
    required String source,
    required String path,
  }) {
    if (p.isAbsolute(target)) return _movedLocation(target);
    final String from = p.dirname(source);
    final String to = p.dirname(path);
    final String wanted = _movedLocation(p.normalize(p.join(from, target)));
    return p.equals(p.normalize(p.join(to, target)), wanted) ? target : wanted;
  }

  String _movedLocation(String target) {
    for (final _MovePlan plan in plans) {
      if (p.equals(plan.src.path, target)) return plan.dst.path;
      if (!p.isWithin(plan.src.path, target)) continue;
      final String rel = p.relative(target, from: plan.src.path);
      if (!plan.shouldMoveTopLevel(p.split(rel).first)) continue;
      return p.join(plan.dst.path, rel);
    }
    return target;
  }
}

/// 回滚之后没还原干净的部分，见 [DataRootMigrationException] 的同名字段。
class _RollbackReport {
  final List<DataRootRetainedMove> retained = <DataRootRetainedMove>[];
  final List<DataRootRetainedMove> retainedRoots = <DataRootRetainedMove>[];
  final List<String> leftovers = <String>[];
}

class _MovePlan {
  _MovePlan(
    this.src,
    this.dst, {
    required this.includeTopLevelNames,
    this.staysBehind,
    this.mergeIntoDestination = false,
  });
  final Directory src;
  final Directory dst;

  /// BUG-1188：目标目录**已有内容**（归一化回默认位置时 = 平台固定落点里的 prefs 文件）。
  /// 为真 ⇒ 强制走逐顶层项搬移（整目录 rename 到非空 dst 在 Windows 上必失败），且回滚
  /// **绝不删除 dst 本体**——它先于本次迁移就存在，里面躺着用户的 prefs。
  final bool mergeIntoDestination;

  /// 本 plan 动过手的每一项（整树搬移恰好一项，选择性搬移每个顶层项一项）。搬移与回滚的
  /// 唯一账本：计划级不再另存「搬完没有 / 是不是复制」这类会与逐项事实脱节的状态
  /// （BUG-2071 / BUG-2072 都是账本比搬移粗造成的）。
  final List<_MoveUnit> units = <_MoveUnit>[];

  /// 为给搬移腾位置删掉的、迁移前就在的空目录；回滚时建回来。
  final List<String> removedEmptyDirectories = <String>[];

  /// [dst] 是不是本次建出来的；只有是，回滚才会在它空了之后删掉。
  bool createdDestination = false;

  /// 该 plan 在持久化账本里的下标。
  int journalIndex = 0;

  Future<void> ensureDestination({_MoveJournalWriter? journal}) async {
    if (await dst.exists()) return;
    await journal?.recordPlanCreatedDestination(journalIndex);
    await dst.create(recursive: true);
    createdDestination = true;
  }

  /// TODO-1226：只允许搬移的顶层项基名白名单；null = 全部可搬（Fushi 专属根整树
  /// 语义）。非 null（共享用户 `Documents`）⇒ 白名单外的顶层项（用户文件、shell
  /// junction）绝不触碰，回滚同样走合并式搬回。
  final Set<String>? includeTopLevelNames;

  /// 源根顶层的这一项留在原地不搬（平台固定项、锁文件）。非 null ⇒ 走选择性搬移（非整
  /// 目录 rename），它们不进账本，回滚也碰不到。
  final bool Function(String name)? staysBehind;

  /// 有没有哪一项走了「跨盘复制、源延迟到提交后才删」（只进取证摘要）。
  bool get deferredCopy =>
      units.any((_MoveUnit unit) => unit.state == _MoveUnitState.copied);

  bool get isSelective =>
      includeTopLevelNames != null ||
      staysBehind != null ||
      mergeIntoDestination;

  /// 顶层项 [name] 是否应被搬移：命中白名单（或无白名单）且不是留在原地的。
  bool shouldMoveTopLevel(String name) =>
      (includeTopLevelNames?.contains(name) ?? true) &&
      !(staysBehind?.call(name) ?? false);
}

/// 跨盘复制进度累加器：把多个子树的文件总数累进 [_total]，每复制完一个文件 [_copied]++
/// 并向注入的回调回报 (copied, total)。同盘 rename 路径永不触碰它（回调不会被调用）。
class _CopyProgress {
  _CopyProgress(this._onProgress);
  final void Function(int copied, int total)? _onProgress;
  int _copied = 0;
  int _total = 0;
  int _bytes = 0;

  void addToTotal(int count) {
    _total += count;
    // 数清新子树总数后立即回报一次（分子不变、分母变大），让 UI 早早呈现进度条。
    _onProgress?.call(_copied, _total);
  }

  void fileCopied(int bytes) {
    _copied++;
    _bytes += bytes;
    _onProgress?.call(_copied, _total);
  }

  /// 已复制的文件数 / 字节数（迁移结束时写进取证摘要）。
  int get copiedFiles => _copied;
  int get copiedBytes => _bytes;
}

/// 内置引擎 fast-resume 文件里绝对 `save_path` 的根搬移改写器（数据根迁移、Android 散书
/// 并回）。库里存逻辑路径，不经它；它只服务 libtorrent 自己记的库外绝对路径。
///
/// BUG-1174 ③：**本质幂等**。
///
/// 旧写法的判据是 `startsWith(oldRoot)`。当新根落在旧根**内部**时（正是
/// `<Documents>` → `<Documents>/Fushi/data` 这种形态），一条已经改写过的路径**仍然**
/// 以旧根开头，再跑一次就变成 `Documents/Fushi/data/Fushi/data/...` —— 全库路径当场
/// 作废、且不抛任何异常，**静默毁库**。同型的坑在 iOS 容器重定位上已经踩过一次
/// （BUG-1115）。
///
/// 这里不靠「保证只跑一次」的流程来回避（那是把正确性押在流程上），而是**把判据改对**：
/// 作用域谓词收窄为「相对旧根的**首段**命中 [scopeTopLevelNames]」，也就是**本次搬移
/// 真正会动的那些顶层项**。`Fushi` 不在白名单里（`isSafeNestedTargetInSharedDocuments`
/// 靠的就是这一点），所以已改写过的路径首段是 `Fushi` → 天然跳过。「跑没跑过」这个
/// 问题因此**消失**，而不是被判断掩盖。
///
/// [scopeTopLevelNames] 必须与 `DataRootMigrationRequest.documentsTopLevelIncludeNames`
/// **同源**：改写作用域与搬移作用域一旦漂开，就会出现「文件搬走了但路径没改」或反过来
/// 「路径改了但文件还在旧位置」。`null`（Fushi 专属根的整树搬移语义）= 无首段限制；
/// 那条路径上 `_validateTarget` 已禁止新根落在旧根内部，故同样幂等。
@immutable
class DocumentsPathRebaser {
  const DocumentsPathRebaser({
    required this.oldRoot,
    required this.newRoot,
    required this.scopeTopLevelNames,
  });

  final String oldRoot;
  final String newRoot;

  /// 本次搬移真正会动的顶层项基名集合；null = 整树搬移（无首段限制）。
  final Set<String>? scopeTopLevelNames;

  static String _stripTrailingSeparator(String value) =>
      (value.endsWith('/') || value.endsWith('\\'))
      ? value.substring(0, value.length - 1)
      : value;

  /// [path] 是否落在本次改写的作用域内。分隔符归一与边界判据与 [rebasePath] 逐字节一致
  /// （`/a/books_extra` 不算在 `/a/books` 下）。首段比较**大小写不敏感**——`p.canonicalize`
  /// 在 Windows 上转小写，原样比对会让 `hibikiExport` 漏网（它会被搬走、路径却不改 = 数据
  /// 分家）。在 Linux 上大小写不敏感只会更宽松几个名字。
  bool isInScope(String path) {
    final String root = _stripTrailingSeparator(oldRoot.replaceAll('\\', '/'));
    final String normalized = path.replaceAll('\\', '/');
    if (normalized == root) return true;
    final String? rest = slashPathUnder(root, normalized);
    if (rest == null) return false;
    final Set<String>? scope = scopeTopLevelNames;
    if (scope == null) return true;
    final String first = rest.split('/').first.toLowerCase();
    return scope.any((String owned) => owned.toLowerCase() == first);
  }

  /// 作用域内 → rebase 到新根；作用域外（用户外部路径 / 已改写过的路径）→ 原样返回。
  String rebase(String path) =>
      isInScope(path) ? rebasePath(path, oldRoot, newRoot) : path;
}

// ── 持久化搬移账本（BUG-6371）：单文件 JSONL，头行原子写、后续事件 O(1) 追加并刷盘 ──

enum _MoveJournalPhase { moving, rebasing, committing, committed }

class _SavedResumeFile {
  const _SavedResumeFile(this.path, this.originalBytes);
  final String path;
  final Uint8List originalBytes;
}

class _ParsedMoveJournal {
  _ParsedMoveJournal({
    required this.oldDocumentsRoot,
    required this.oldSupportRoot,
    required this.newDocumentsRoot,
    required this.newSupportRoot,
    required this.supportUnchanged,
    required this.target,
    required this.moves,
    required this.phase,
    required this.resumes,
  });

  final String oldDocumentsRoot;
  final String oldSupportRoot;
  final String newDocumentsRoot;
  final String newSupportRoot;
  final bool supportUnchanged;
  final DataRootMoveTargetSnapshot target;
  final List<_MovePlan> moves;
  final _MoveJournalPhase phase;
  final List<_SavedResumeFile> resumes;
}

class _MoveJournalWriter {
  _MoveJournalWriter(this.file, {this.crashHook});

  final File file;
  final bool Function(String event)? crashHook;
  RandomAccessFile? _handle;

  /// 已校验完、还没落盘的「这个文件复制完了」。不单独写一行、单独刷一次盘，而是并进下一条
  /// 记录的同一行（跨盘复制几万个小文件时少一半刷盘）。
  ///
  /// 崩溃时丢掉它是安全的：没有完成记录的副本按「没写完、必是本次写的」删掉，源仍在旧根；
  /// 进入 `committing` 之前必有一条刷盘的记录把它带下去。之所以并进同一行而不是先写后不刷：
  /// 没刷盘的尾巴因此始终只有一行，断电时损坏的也只会是末行（[_readMoveJournal] 只容忍它）。
  final List<Map<String, Object?>> _pendingDone = <Map<String, Object?>>[];

  Future<void> writeHeader({
    required String oldDocumentsRoot,
    required String oldSupportRoot,
    required String newDocumentsRoot,
    required String newSupportRoot,
    required bool supportUnchanged,
    required DataRootMoveTargetSnapshot target,
    required List<_MovePlan> plans,
  }) async {
    await file.parent.create(recursive: true);
    final List<Map<String, Object?>> serializedPlans = <Map<String, Object?>>[];
    for (int i = 0; i < plans.length; i++) {
      final _MovePlan plan = plans[i];
      plan.journalIndex = i;
      serializedPlans.add(<String, Object?>{
        'src': plan.src.path,
        'dst': plan.dst.path,
        'include': plan.includeTopLevelNames?.toList(growable: false),
        'hasStaysBehind': plan.staysBehind != null,
        'merge': plan.mergeIntoDestination,
      });
    }
    final Map<String, Object?> header = <String, Object?>{
      't': 'init',
      'v': 1,
      'oldDocs': oldDocumentsRoot,
      'oldSupport': oldSupportRoot,
      'newDocs': newDocumentsRoot,
      'newSupport': newSupportRoot,
      'supportUnchanged': supportUnchanged,
      'target': <String, Object?>{
        'dataRoot': target.dataRootPrefValue,
        'androidLocation': target.androidDocumentsLocation,
        'isDefault': target.isDefaultLocation,
      },
      'plans': serializedPlans,
    };
    final File temp = File('${file.path}.tmp');
    try {
      await temp.writeAsString('${jsonEncode(header)}\n', flush: true);
      await temp.rename(file.path);
    } catch (_) {
      if (await temp.exists()) await temp.delete();
      rethrow;
    }
    _handle = await file.open(mode: FileMode.append);
    _checkCrash('init');
  }

  Future<void> _append(String event, Map<String, Object?> payload) async {
    final RandomAccessFile handle = _handle ??= await file.open(
      mode: FileMode.append,
    );
    final Uint8List bytes = utf8.encode(
      '${jsonEncode(<String, Object?>{
        ...payload, //
        if (_pendingDone.isNotEmpty) 'done': _pendingDone,
      })}\n',
    );
    await handle.writeFrom(bytes);
    await handle.flush();
    _pendingDone.clear();
    _checkCrash(event);
  }

  void _checkCrash(String event) {
    if (crashHook?.call(event) ?? false) {
      _pendingDone.clear(); // 断电时内存里的东西就没了，[close] 不能替它补写。
      throw _SimulatedPowerLoss(event);
    }
  }

  Future<void> recordPlanCreatedDestination(int planIndex) => _append(
    'plan_created_dst',
    <String, Object?>{'t': 'plan_created_dst', 'p': planIndex},
  );

  Future<void> recordRemovedEmptyDir(int planIndex, String path) => _append(
    'empty_dir',
    <String, Object?>{'t': 'empty_dir', 'p': planIndex, 'path': path},
  );

  Future<void> recordUnit(
    int planIndex,
    int unitIndex,
    String src,
    String dst,
    _MoveUnitState state,
  ) => _append('unit', <String, Object?>{
    't': 'unit',
    'p': planIndex,
    'u': unitIndex,
    'src': src,
    'dst': dst,
    'state': state.name,
  });

  Future<void> recordCopiedDirectory(
    int planIndex,
    int unitIndex,
    int entryIndex,
    String? src,
    String dst,
  ) => _append('copied', <String, Object?>{
    't': 'copied',
    'p': planIndex,
    'u': unitIndex,
    'e': entryIndex,
    'kind': 'dir',
    'src': src,
    'dst': dst,
  });

  Future<void> recordCopiedFileStart(
    int planIndex,
    int unitIndex,
    int entryIndex,
    String? src,
    String dst,
    _Stamp? sourceStamp,
  ) => _append('copied', <String, Object?>{
    't': 'copied',
    'p': planIndex,
    'u': unitIndex,
    'e': entryIndex,
    'kind': 'file',
    'src': src,
    'dst': dst,
    if (sourceStamp != null) 'srcSize': sourceStamp.size,
    if (sourceStamp != null)
      'srcMtimeUs': sourceStamp.modified.microsecondsSinceEpoch,
  });

  /// 记下一个文件复制并校验完；何时落盘见 [_pendingDone]。
  void recordCopiedFileDone(
    int planIndex,
    int unitIndex,
    int entryIndex,
    _Stamp? stamp,
  ) {
    if (stamp == null) return;
    _pendingDone.add(<String, Object?>{
      'p': planIndex,
      'u': unitIndex,
      'e': entryIndex,
      'size': stamp.size,
      'mtimeUs': stamp.modified.microsecondsSinceEpoch,
    });
    _checkCrash('copied_done');
  }

  Future<void> recordCopiedLink(
    int planIndex,
    int unitIndex,
    int entryIndex, {
    required String source,
    required String dst,
    required String sourceTarget,
    required String target,
  }) => _append('copied', <String, Object?>{
    't': 'copied',
    'p': planIndex,
    'u': unitIndex,
    'e': entryIndex,
    'kind': 'link',
    'src': source,
    'dst': dst,
    'srcTarget': sourceTarget,
    'target': target,
  });

  Future<void> recordRewrittenLink(
    int planIndex,
    int unitIndex,
    String rel,
    String target,
  ) => _append('link_rw', <String, Object?>{
    't': 'link_rw',
    'p': planIndex,
    'u': unitIndex,
    'rel': rel,
    'target': target,
  });

  Future<void> recordResumeOriginal(String path, Uint8List originalBytes) =>
      _append('resume', <String, Object?>{
        't': 'resume',
        'path': path,
        'origB64': base64Encode(originalBytes),
      });

  Future<void> recordPhase(_MoveJournalPhase phase) => _append(
    'phase:${phase.name}',
    <String, Object?>{'t': 'phase', 'phase': phase.name},
  );

  /// 关掉账本文件并留着它给下次启动恢复用；还没落盘的完成记录先写下去。
  Future<void> close() async {
    if (_pendingDone.isNotEmpty) {
      try {
        await _append('copied_done', <String, Object?>{'t': 'copied_done'});
      } on FileSystemException catch (e) {
        debugPrint('DataRootMigrator: 补写复制完成记录失败: $e');
      }
    }
    await _closeHandle();
  }

  Future<void> _closeHandle() async {
    final RandomAccessFile? handle = _handle;
    _handle = null;
    await handle?.close();
  }

  Future<void> delete() async {
    _pendingDone.clear();
    await _closeHandle();
    await DataRootMigrator._deleteQuietly(file);
  }
}

/// 按换行字节切出账本的非空行，不解码。整个文件一次解码会让末行那半个被断电截断的多字节
/// 字符（中日文路径）把前面完好的记录一起变成「读不了」；UTF-8 多字节序列里不会出现
/// `0x0A`，按字节切行是安全的。
List<Uint8List> _splitJournalLines(Uint8List bytes) {
  final List<Uint8List> lines = <Uint8List>[];
  int start = 0;
  while (start < bytes.length) {
    final int newline = bytes.indexOf(0x0A, start);
    final int end = newline < 0 ? bytes.length : newline;
    if (end > start) lines.add(Uint8List.sublistView(bytes, start, end));
    start = end + 1;
  }
  return lines;
}

Future<_ParsedMoveJournal> _readMoveJournal(File file) async {
  final List<Uint8List> lines = _splitJournalLines(await file.readAsBytes());
  if (lines.isEmpty) {
    throw const FormatException('empty data root move journal');
  }
  final Object? rawHeader = jsonDecode(utf8.decode(lines.first));
  if (rawHeader is! Map<String, Object?> ||
      rawHeader['t'] != 'init' ||
      rawHeader['v'] != 1) {
    throw const FormatException('invalid data root move journal header');
  }
  final String oldDocs = rawHeader['oldDocs']! as String;
  final String oldSupport = rawHeader['oldSupport']! as String;
  final String newDocs = rawHeader['newDocs']! as String;
  final String newSupport = rawHeader['newSupport']! as String;
  final bool supportUnchanged = rawHeader['supportUnchanged']! as bool;
  final Map<String, Object?> rawTarget =
      rawHeader['target']! as Map<String, Object?>;
  final DataRootMoveTargetSnapshot target = DataRootMoveTargetSnapshot(
    dataRootPrefValue: rawTarget['dataRoot'] as String?,
    androidDocumentsLocation: rawTarget['androidLocation'] as String?,
    isDefaultLocation: rawTarget['isDefault']! as bool,
  );
  final List<Object?> rawPlans = rawHeader['plans']! as List<Object?>;
  final List<_MovePlan> moves = <_MovePlan>[];
  for (int i = 0; i < rawPlans.length; i++) {
    final Map<String, Object?> rp = rawPlans[i]! as Map<String, Object?>;
    final List<Object?>? inc = rp['include'] as List<Object?>?;
    final _MovePlan plan = _MovePlan(
      Directory(rp['src']! as String),
      Directory(rp['dst']! as String),
      includeTopLevelNames: inc == null
          ? null
          : <String>{for (final Object? x in inc) x! as String},
      staysBehind: (rp['hasStaysBehind'] as bool? ?? false)
          ? DataRootMigrator.staysInSupportRoot
          : null,
      mergeIntoDestination: rp['merge'] as bool? ?? false,
    )..journalIndex = i;
    moves.add(plan);
  }

  _MoveJournalPhase phase = _MoveJournalPhase.moving;
  final List<_SavedResumeFile> resumes = <_SavedResumeFile>[];

  for (int i = 1; i < lines.length; i++) {
    final Map<String, Object?> rec;
    try {
      final Object? decoded = jsonDecode(utf8.decode(lines[i]));
      if (decoded is! Map<String, Object?>) {
        throw const FormatException('journal line is not an object');
      }
      rec = decoded;
    } on FormatException {
      // 仅容忍末尾被断电截断的那一行（对应操作尚未开始执行），截在多字节字符中间也算；
      // 中间行损坏视为账本损坏。
      if (i == lines.length - 1) break;
      rethrow;
    }
    for (final Object? raw
        in rec['done'] as List<Object?>? ?? const <Object?>[]) {
      final Map<String, Object?> done = raw! as Map<String, Object?>;
      moves[done['p']! as int]
          .units[done['u']! as int]
          .copied[done['e']! as int]
          .stamp = (
        size: done['size']! as int,
        modified: DateTime.fromMicrosecondsSinceEpoch(done['mtimeUs']! as int),
      );
    }
    switch (rec['t']) {
      case 'copied_done':
        break; // 内容全在上面的 done 里。
      case 'plan_created_dst':
        moves[rec['p']! as int].createdDestination = true;
      case 'empty_dir':
        moves[rec['p']! as int].removedEmptyDirectories.add(
          rec['path']! as String,
        );
      case 'unit':
        final _MovePlan plan = moves[rec['p']! as int];
        final int uIdx = rec['u']! as int;
        final String src = rec['src']! as String;
        final String dst = rec['dst']! as String;
        final _MoveUnitState state = _MoveUnitState.values.byName(
          rec['state']! as String,
        );
        while (plan.units.length <= uIdx) {
          plan.units.add(_MoveUnit(src, dst));
        }
        plan.units[uIdx].state = state;
      case 'copied':
        final _MovePlan plan = moves[rec['p']! as int];
        final _MoveUnit unit = plan.units[rec['u']! as int];
        final int eIdx = rec['e']! as int;
        final String kind = rec['kind']! as String;
        final String? src = rec['src'] as String?;
        final String dst = rec['dst']! as String;
        final _CopiedEntry entry = switch (kind) {
          'dir' => _CopiedEntry.directory(src, dst),
          'link' => _CopiedEntry.link(
            src,
            dst,
            sourceTarget: rec['srcTarget']! as String,
            target: rec['target']! as String,
          ),
          _ => _CopiedEntry.file(src, dst),
        };
        if (rec['srcSize'] is int && rec['srcMtimeUs'] is int) {
          entry.sourceStamp = (
            size: rec['srcSize']! as int,
            modified: DateTime.fromMicrosecondsSinceEpoch(
              rec['srcMtimeUs']! as int,
            ),
          );
        }
        if (eIdx == unit.copied.length) {
          unit.copied.add(entry);
        } else if (eIdx >= 0 && eIdx < unit.copied.length) {
          unit.copied[eIdx] = entry;
        } else {
          unit.copied.add(entry);
        }
      case 'link_rw':
        final _MovePlan plan = moves[rec['p']! as int];
        final _MoveUnit unit = plan.units[rec['u']! as int];
        unit.rewrittenLinks.add((
          rel: rec['rel']! as String,
          target: rec['target']! as String,
        ));
      case 'resume':
        resumes.add(
          _SavedResumeFile(
            rec['path']! as String,
            base64Decode(rec['origB64']! as String),
          ),
        );
      case 'phase':
        phase = _MoveJournalPhase.values.byName(rec['phase']! as String);
      default:
        throw FormatException('unknown journal record type: ${rec['t']}');
    }
  }

  return _ParsedMoveJournal(
    oldDocumentsRoot: oldDocs,
    oldSupportRoot: oldSupport,
    newDocumentsRoot: newDocs,
    newSupportRoot: newSupport,
    supportUnchanged: supportUnchanged,
    target: target,
    moves: moves,
    phase: phase,
    resumes: resumes,
  );
}
