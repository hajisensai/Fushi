import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart'
    show DatabaseSwapLease, kDatabaseOpenLockFileName;
import 'package:fushi_engine/storage/path_containment.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi_engine/media/torrent/torrent_fast_resume.dart';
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
///  - **回滚只动账本上的东西**（BUG-2071 / BUG-2072）：每搬一项先记一条 [_MoveUnit]，回滚
///    按它把改名走的搬回、把复制出来的删掉；账本之外的内容一概不碰，没有「整棵新子树递归
///    删掉」这种兜底。搬不回来的留在新根，异常里写明位置
///    （[DataRootMigrationException.retainedPaths]）。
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
  });

  /// 迁移**成功提交并删完旧根之后**回报一行取证摘要（每个根怎么搬的、复制了多少文件 /
  /// 字节、耗时）。调用方写进诊断日志：用户报「迁移后书库空了」时，没有这一行就分不清
  /// 「迁移根本没复制到」和「复制完了、之后被别的东西删掉」（反馈：3.2 GB → 400 MB）。
  /// 引擎 await 它再返回：迁移后紧接着重启，调用方要来得及把摘要落盘。
  final Future<void> Function(String summary)? onDiagnostic;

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

/// 迁移过程中可恢复的失败：未切换位置。[retainedPaths] 为空 = 旧根完整、新根半成品已清理。
class DataRootMigrationException implements Exception {
  const DataRootMigrationException(
    this.message, {
    this.cause,
    this.retainedPaths = const <String>[],
  });
  final String message;
  final Object? cause;

  /// 回滚时没能搬回旧根、仍留在新位置的数据所在路径。那里可能是唯一一份，调用方必须让
  /// 用户看到（[message] 里已经写上）。
  final List<String> retainedPaths;

  @override
  String toString() =>
      'DataRootMigrationException: $message${cause == null ? '' : ' ($cause)'}';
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

/// 仅供单测：[DataRootMigrator.debugFaultInjector] 的注入点。
@visibleForTesting
enum DataRootMigrationStep {
  /// 搬移：一项改名之前。
  moveRename,

  /// 搬移：一个文件写到目标之后、校验之前（目标上已有半成品）。
  moveCopy,

  /// 回滚：一项改名搬回之前。
  restoreRename,

  /// 回滚：一个文件写回旧根之后、校验之前。
  restoreCopy,

  /// 回滚：删掉一项复制出来的副本之前。
  discardCopy,
}

class DataRootMigrator {
  const DataRootMigrator();

  /// 仅供单测：强制走「跨盘 copy + 延迟删源」分支（跳过同盘 rename 快路径），
  /// 让 TODO-1324 的中断安全（提交前绝不删源）在单卷临时目录里可确定性验证。
  /// 生产恒 false。测试须在 try/finally 里复位，避免污染其它用例。
  @visibleForTesting
  static bool debugForceCopyFallback = false;

  /// 仅供单测：覆盖「目标文件系统是否不区分大小写」的探测结果（null = 真探测）。单卷临时
  /// 目录造不出「源区分、目标不区分」（Android 内部 ext4 → `/data/media` casefold），
  /// 测试在区分大小写的临时目录里放好只差大小写的两个源文件，再把目标声明为不区分。
  @visibleForTesting
  static bool? debugTargetFoldsCaseOverride;

  /// 仅供单测：在每个 [DataRootMigrationStep] 执行时被调用（参数是该步骤的源路径），抛错
  /// 即模拟该步骤失败。生产恒 null。测试须用 `addTearDown` 复位。
  @visibleForTesting
  static void Function(DataRootMigrationStep step, String path)?
  debugFaultInjector;

  /// 仅供单测：回滚跑几遍，用来验证重复回滚不丢数据。生产恒 1。
  @visibleForTesting
  static int debugRollbackPasses = 1;

  /// SharedPreferences 落盘文件的**文件名前缀**族。桌面默认根迁移时，`oldSupportRoot`
  /// 恰好等于平台固定落点 `getApplicationSupportDirectory()`，`shared_preferences_windows`
  /// 插件把 `shared_preferences.json` 就存这个目录（见 `app_paths.dart:65-70` 的鸡生蛋
  /// 铁律：data_root 配置必须在被迁移的 DB 打开*之前*从这个固定落点可读，故 prefs 文件
  /// **不能**随数据根搬走）。用前缀而非精确名，覆盖插件可能派生的 sidecar（`.json` /
  /// `.json.lock` / journal / `.bak` 等同名族），且只在源根**顶层**匹配（prefs 恒在根
  /// 顶层，不在子目录），避免误伤子目录里恰好同名前缀的用户数据。
  static const List<String> _prefsFileNamePrefixes = <String>[
    'shared_preferences',
  ];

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
    // （rename 到自己），也绝不能跑迁移末尾的 `_deleteOldSupportPreservingPrefs`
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
    // **prefs 例外**：默认根迁移时 oldSupportRoot == 平台固定落点，内含活的
    // `shared_preferences.json`（data_root 配置本身就存在这里）。它必须留在原地——否则
    // 迁移后固定落点读不到 data_root，重启回退默认根（TODO-935/959 根因）。故对 support
    // 搬移排除源根顶层的 prefs 文件族；从自定义根迁移时源根顶层无 prefs → 排除集为空 →
    // 走原子 rename 快路径，行为不变。
    final Set<String> supportPrefs = supportUnchanged
        ? const <String>{}
        : _prefsFileNamesToPreserveAt(req.oldSupportRoot);
    // 开库 / 换库锁文件是旧位置上的协调文件、不是数据：搬移期间换库方持着它（Windows 上
    // 持着的文件所在目录改不了名），不搬；新位置提交后放锁、随旧根一起删（见 [swapLease]）。
    final Set<String> supportExclude = supportUnchanged
        ? const <String>{}
        : <String>{...supportPrefs, kDatabaseOpenLockFileName};
    final List<_MovePlan> moves = <_MovePlan>[
      // documents：共享默认根（白名单非 null）只搬 Fushi 自有顶层项；自定义根整树搬。
      _MovePlan(
        req.oldDocumentsRoot,
        newDocs,
        includeTopLevelNames: req.documentsTopLevelIncludeNames,
        excludeTopLevelNames: const <String>{},
      ),
      // BUG-1188：support 根未变（默认位置归一化）⇒ 一个搬移计划都不建。
      if (!supportUnchanged)
        _MovePlan(
          req.oldSupportRoot,
          newSupport,
          includeTopLevelNames: null,
          excludeTopLevelNames: supportExclude,
          mergeIntoDestination: mergeSupport,
        ),
    ];
    // TODO-1324（数据完整性铁律）：跨盘复制阶段**刻意保留的源**，只有在 fast-resume 改写 +
    // pref 提交都成功后才删除。任何在提交前的中断（崩溃 / 用户强杀卡住的迁移 / 任一步抛错）都能
    // 从**完整未删的旧根**恢复；旧实现在搬移阶段就 `_deleteSourceAfterVerifiedCopy` 删源，
    // 违反本类文档声明的「新根校验通过 + 提交成功，才删旧根」，中断即丢已删源数据。
    final List<FileSystemEntity> deferredSourceDeletions = <FileSystemEntity>[];
    // 跨盘复制的进度状态：累积已复制文件数 + 两子树总文件数（同盘 rename 不计）。
    // 跨盘搬移前一次性数清总数，便于 UI 显示稳定的百分比；同盘搬移此对象不被用到。
    final _CopyProgress progress = _CopyProgress(req.onProgress);
    try {
      for (final _MovePlan m in moves) {
        await _moveTree(m, progress, deferredSourceDeletions);
      }
    } catch (e, st) {
      await _rollbackAndThrow(
        moves,
        _isFileInUseError(e)
            ? '有文件被占用，无法迁移数据（请关闭正在使用书库/音频的功能后重试）'
            : e is DataRootMigrationException
            ? '搬动数据目录失败（${e.message}）'
            : '搬动数据目录失败',
        e,
        st,
      );
    }

    // ③ 新根里内置引擎 fast-resume 文件的绝对 save_path 改写到新根（BUG-3541；改写失败时
    //    已写的文件逐个写回原字节）。库不改写：库里的路径是逻辑路径，重启后按新根解析。
    final FastResumeRebase resumeRebase;
    try {
      resumeRebase = await rebaseEmbeddedTorrentFastResume(
        documentsRoot: newDocs.path,
        docs: DocumentsPathRebaser(
          oldRoot: req.oldDocumentsRoot.path,
          newRoot: newDocs.path,
          scopeTopLevelNames: req.documentsTopLevelIncludeNames,
        ),
      );
    } catch (e, st) {
      await _rollbackAndThrow(moves, '改写下载续传文件里的路径失败', e, st);
    }

    // ④ 全成功：先提交新位置（自定义根写 data_root / 默认位置清它并锚 nested 布局）；只有
    // 提交成功后才删除旧根。若提交失败，把目录搬回旧位置、fast-resume 改回旧根。提交成功后
    // 删旧根时，oldSupportRoot 若保留了 prefs 文件（默认根迁移），只删非 prefs 残留、保住
    // prefs 本体（那正是持久化 data_root / documents_layout 的地方）。
    try {
      await req.commitLocation(req.target);
    } catch (e, st) {
      // 按做的倒序撤：先按第 ③ 步的记录把改写过的 resume 文件写回原字节（它们此刻还在新根
      // 里），再把文件搬回旧根（BUG-3269）。不再对搬回去的文件跑一遍「新根 → 旧根」的反向
      // 规则：正向改写会规范化路径写法（分隔符等），反向规则还原不出原字节；正向改写前就
      // 指在新根位置的值也会被反向规则误改。跨盘复制时旧根从未改写，写回的是随后被清掉的
      // 新根副本，同样无害。
      await resumeRebase.revert();
      await _rollbackAndThrow(moves, '写入新数据根设置失败', e, st);
    }

    // pref 已成功写入（提交完成）。此刻才删除跨盘复制阶段刻意保留的源——遵守本类的
    // 「失败回滚铁律」：pref 提交成功前绝不删源。删源属提交后的清理，不再属
    // 关键路径：源被顽固锁住（删不掉）不判失败——校验过的完整数据已在新根、pref 已写、
    // 重启读新根；旧根残留留待后续清理（best-effort + 有界锁重试，与旧的删源语义一致）。
    for (final FileSystemEntity src in deferredSourceDeletions) {
      await _deleteSourceAfterVerifiedCopy(src);
    }

    // 现在删旧根（prefs-preserving）。
    //
    // TODO-1226：documents 根仅在**整树搬移**（Fushi 专属根）时删除本体。白名单模式
    // 下源根是共享用户 `Documents`——白名单项已随搬移离开源根（同盘 rename 移走 /
    // 跨盘 copy 校验后删源），剩下的全是用户自己的文件，**绝不**删除目录本体或残留。
    if (req.documentsTopLevelIncludeNames == null) {
      await _deleteOldRootAfterSwitch(req.oldDocumentsRoot);
    }
    // BUG-1188：support 根未变时**绝不**跑这一步——它会把源根里除 prefs 外的一切删光，
    // 而此时源根就是目标根（fushi.db 正躺在里面）。
    if (!supportUnchanged) {
      // 库已经整体搬到新位置、新位置已提交：放掉旧根里的开库锁（删掉锁文件），旧根才删得掉。
      req.swapLease?.vacate();
      await _deleteOldSupportPreservingPrefs(req.oldSupportRoot, supportPrefs);
    }

    await req.onDiagnostic?.call(
      describeMigrationForDiagnostics(
        moves: <(String, String, bool)>[
          for (final _MovePlan m in moves)
            (m.src.path, m.dst.path, m.deferredCopy),
        ],
        supportUnchanged: supportUnchanged,
        copiedFiles: progress.copiedFiles,
        copiedBytes: progress.copiedBytes,
        elapsed: elapsed.elapsed,
      ),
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
    //  - 检查目标 support 根时**忽略顶层 prefs 文件**：归一化回默认位置时目标就是平台固定
    //    落点，`shared_preferences.json` 一直住在那儿、且刻意不参与搬移，它的存在不代表
    //    「那里已有一份别的数据」。除 prefs 外的任何残留（比如一个陈旧的 fushi.db）仍照拒。
    if (newDocs.existsSync() && await _hasAnyFileAsync(newDocs)) {
      throw const DataRootMigrationException('目标数据根已存在数据，拒绝覆盖');
    }
    if (!supportUnchanged &&
        newSupport.existsSync() &&
        await _hasAnyFileAsync(
          newSupport,
          ignoreTopLevelNames: _prefsFileNamesToPreserveAt(newSupport),
        )) {
      throw const DataRootMigrationException('目标数据根已存在数据，拒绝覆盖');
    }
  }

  /// 同卷直接 `rename`（原子、瞬时）；跨卷（rename 抛 errno 18 / EXDEV / Windows 17）
  /// 或沙箱/权限层拒绝 rename 但允许逐文件写入时，退回逐文件 copy + 字节数校验，校验
  /// 通过才删源。源不存在 → 视为空内容，建空目标根。
  ///
  /// [_MovePlan.isSelective]（prefs 排除项，或 TODO-1226 共享根白名单）时**不能**用
  /// 整目录 rename（会把不该搬的项一起搬走），退回逐顶层项搬移。非选择性（自定义根的
  /// documents / support 搬移）时保留原子 rename 快路径，行为逐字节不变。
  Future<void> _moveTree(
    _MovePlan plan,
    _CopyProgress progress,
    List<FileSystemEntity> deferredSourceDeletions,
  ) async {
    final Directory src = plan.src;
    final Directory dst = plan.dst;
    if (!await src.exists()) {
      // 旧根某子树不存在（如全新装从未产出有声书目录）：建空目标，无内容可搬。
      await plan.ensureDestination();
      return;
    }
    if (plan.isSelective) {
      // 选择性搬移：白名单外 / 被排除的顶层项留在原地（TODO-1226 / prefs 例外）。
      await _moveTreeSelective(plan, progress, deferredSourceDeletions);
      return;
    }
    await dst.parent.create(recursive: true);
    await _moveUnit(plan, src, dst.path, progress, deferredSourceDeletions);
  }

  /// 搬一项（整棵子树，或选择性搬移里的一个顶层项），并在动手之前记进 [_MovePlan.units]。
  /// 整树与选择性搬移共用这一条路径，回滚也只认这份账本。
  ///
  /// 优先同卷 `rename`；跨卷或沙箱/权限层拒绝 rename 时复制并校验，**不立即删源**。
  /// TODO-1324：源记入 [deferredSourceDeletions]，只有提交成功后才删（中断安全）。
  Future<void> _moveUnit(
    _MovePlan plan,
    FileSystemEntity entity,
    String target,
    _CopyProgress progress,
    List<FileSystemEntity> deferredSourceDeletions,
  ) async {
    final _MoveUnit unit = _MoveUnit(entity.path, target);
    plan.units.add(unit);
    await _claimTarget(plan, target);
    if (!debugForceCopyFallback) {
      try {
        // Windows 上刚关闭的 DB/音频/FFI 句柄可能滞后释放，或 Defender/索引器短暂锁住
        // 树里某个文件 → rename 返回锁码 5/32/33；有界退避重试把瞬态锁转成成功。
        // 同盘原子 rename：源随之移走（单条 syscall、near-instant），无需延迟删源。
        await _withLockRetry(() async {
          debugFaultInjector?.call(DataRootMigrationStep.moveRename, unit.src);
          await entity.rename(target);
        });
        unit.state = _MoveUnitState.moved;
        return;
      } on FileSystemException catch (e) {
        // 改名报错不等于没改成（File Provider 超时、重试时第一次其实已生效）：以磁盘为准，
        // 源已经不在、目标在，就是搬过去了——不认这笔账，回滚就会漏掉它。
        if (!await _exists(unit.src) && await _exists(target)) {
          unit.state = _MoveUnitState.moved;
          return;
        }
        if (!_shouldCopyAfterRenameFailure(e)) rethrow;
      }
      await _claimTarget(plan, target);
    }
    // 先记账再复制：复制到一半抛错，回滚也知道 target 是本次写出来的半成品。
    if (entity is Directory) {
      unit.state = _MoveUnitState.copied;
      await _copyTreeVerified(entity, Directory(target), progress);
      deferredSourceDeletions.add(entity);
    } else if (entity is File) {
      unit.state = _MoveUnitState.copied;
      // BUG-1869：顶层单文件也是一个进度单元——先计入分母再复制，否则分子会越过分母
      //（support 根顶层的 fushi.db / -wal / -shm 各多算一次 → 「623 / 620」）。
      progress.addToTotal(1);
      progress.fileCopied(
        await _copyFileVerified(entity, File(target), p.basename(target)),
      );
      deferredSourceDeletions.add(entity);
    }
  }

  /// 确认 [target] 是空位，之后写在那里的一切才都算本次迁移的。
  ///
  /// 已经被占（[_validateTarget] 之后才冒出来的内容、或目标文件系统把两个源名字当成同一个）
  /// 就拒绝：`File.rename` 会直接覆盖同名文件，回滚按名字清理还会把别人的内容删掉。只有
  /// 目录、没有任何文件的空壳可以让位，删掉的空目录记进 [_MovePlan.removedEmptyDirectories]，
  /// 回滚时建回来。
  static Future<void> _claimTarget(_MovePlan plan, String target) async {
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
    await for (final FileSystemEntity e in Directory(
      target,
    ).list(recursive: true, followLinks: false)) {
      if (e is! Directory) {
        throw DataRootMigrationException('目标位置已有同名内容，拒绝覆盖：$target');
      }
      empties.add(e.path);
    }
    // 由深到浅、非递归地删：列举之后若又有文件写进来，删除会失败而不是带走它。
    empties.sort((String a, String b) => b.length.compareTo(a.length));
    for (final String dir in empties) {
      await Directory(dir).delete();
      plan.removedEmptyDirectories.add(dir);
    }
  }

  /// 选择性搬移：逐个搬 [plan] 源根顶层项到目标根，跳过 [_MovePlan.shouldMoveTopLevel]
  /// 判为不搬的项（prefs 排除项 / TODO-1226 白名单外的用户文件与 junction，留在源根
  /// 原地）。每个顶层项优先同卷 `rename`；跨卷退回 copy+verify+delete（子目录整树、
  /// 文件逐个），保持与整目录搬移一致的字节校验与跨盘语义。不搬的项既不复制也不删除。
  Future<void> _moveTreeSelective(
    _MovePlan plan,
    _CopyProgress progress,
    List<FileSystemEntity> deferredSourceDeletions,
  ) async {
    final Directory src = plan.src;
    final Directory dst = plan.dst;
    await plan.ensureDestination();
    // 顶层项列举（非递归）：仅一层、成本低，保持同步无碍主 isolate。递归大树的开销在
    // _copyTreeVerified 的 _preflightCopySource（已异步化）里，不在此。
    for (final FileSystemEntity entity in src.listSync(
      recursive: false,
      followLinks: false,
    )) {
      final String name = p.basename(entity.path);
      if (!plan.shouldMoveTopLevel(name)) continue; // 白名单外 / prefs 留原地。
      await _moveUnit(
        plan,
        entity,
        p.join(dst.path, name),
        progress,
        deferredSourceDeletions,
      );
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
    await _copyTreeVerified(src, dst, _CopyProgress(onProgress));
  }

  Future<void> _copyTreeVerified(
    Directory src,
    Directory dst,
    _CopyProgress progress,
  ) async {
    await dst.create(recursive: true);
    // 复制前先把源过一遍（一次异步遍历）：数文件给进度分母，同时在一个字节都没复制之前
    // 拒掉「搬过去会丢」的源——目标不区分大小写时只差大小写的两项。
    // TODO-1324：用**异步** list——搬大库时同步 listSync(recursive) 会把主 isolate 卡到
    // OS 层遍历完（黑屏/转圈冻结、进度条不动、被误判死机）。
    final bool targetFoldsCase =
        debugTargetFoldsCaseOverride ?? await _directoryFoldsCase(dst);
    final int fileCount = await _preflightCopySource(
      src,
      targetFoldsCase: targetFoldsCase,
    );
    // 数清的总数并入全局分母，逐文件复制时累加分子。
    progress.addToTotal(fileCount);
    await for (final FileSystemEntity entity in src.list(
      recursive: true,
      followLinks: false,
    )) {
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
        await Directory(target).create(recursive: true);
      } else if (entity is File) {
        final int bytes = await _copyFileVerified(entity, File(target), rel);
        progress.fileCopied(bytes);
      }
    }
  }

  /// [dir]（已存在、可写）所在文件系统是否不区分大小写：建一个带大写字母的探针文件，
  /// 看小写名能不能找到它。Android `/storage/emulated`（`/data/media` casefold）、Windows
  /// NTFS、macOS APFS 默认都不区分；Android 内部存储与 Linux ext4 区分。探测失败按「不
  /// 区分」处理——宁可预检多拦，复制循环里的逐项兜底仍然保证不覆盖。
  static Future<bool> _directoryFoldsCase(Directory dir) async {
    final String stamp = DateTime.now().microsecondsSinceEpoch.toString();
    final File probe = File(p.join(dir.path, '.Fushi-Case-Probe-$stamp'));
    try {
      await probe.writeAsBytes(const <int>[], flush: true);
      return await File(p.join(dir.path, '.fushi-case-probe-$stamp')).exists();
    } on FileSystemException {
      return true;
    } finally {
      try {
        if (await probe.exists()) await probe.delete();
      } on FileSystemException {
        // 探针删不掉不影响迁移；它在新建的目标子树里，失败回滚会整树清掉。
      }
    }
  }

  /// 复制前遍历 [src]：返回普通文件数；[targetFoldsCase] 时两个相对路径只差大小写就抛
  /// [DataRootNameCollisionException]。链接不追、不计、不复制（TODO-1226），也不参与撞名
  /// 比对。
  static Future<int> _preflightCopySource(
    Directory src, {
    required bool targetFoldsCase,
  }) async {
    int files = 0;
    final Map<String, String> byFoldedPath = <String, String>{};
    // followLinks: false —— 绝不追 symlink/junction：用户 Documents 里的 shell junction
    // （My Music 等）ACL 全拒，追进去 list 直接 errno 5 硬炸（TODO-1226）。
    await for (final FileSystemEntity e in src.list(
      recursive: true,
      followLinks: false,
    )) {
      final String rel = p.relative(e.path, from: src.path);
      if (e is Link) continue;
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
  static Future<int> _copyFileVerified(
    File src,
    File dst,
    String label, {
    DataRootMigrationStep step = DataRootMigrationStep.moveCopy,
  }) async {
    await dst.parent.create(recursive: true);
    if (await FileSystemEntity.type(dst.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw DataRootNameCollisionException(
        relativePath: label,
        collidesWith: _existingNameAt(dst.path, dst.parent.path) ?? label,
      );
    }
    await src.copy(dst.path);
    debugFaultInjector?.call(step, src.path);
    final int srcLen = await src.length();
    final int dstLen = await dst.length();
    if (srcLen != dstLen) {
      throw DataRootMigrationException(
        '跨盘复制校验失败：$label 字节数不一致（$srcLen != $dstLen）',
      );
    }
    return srcLen;
  }

  /// 三个失败出口（搬移 / 续传改写 / 提交）共用：回滚，再按回滚的真实结果抛错。全部搬回才说
  /// 「已回滚到旧根」；有搬不回的就写明数据留在哪里（BUG-2071 / BUG-2072）。
  static Future<Never> _rollbackAndThrow(
    List<_MovePlan> moves,
    String reason,
    Object cause,
    StackTrace stackTrace,
  ) async {
    List<String> retained = const <String>[];
    for (int pass = 0; pass < debugRollbackPasses; pass++) {
      retained = await _rollbackMoves(moves);
    }
    if (retained.isNotEmpty) {
      Error.throwWithStackTrace(
        DataRootMigrationException(
          '$reason，且部分数据没能搬回旧位置。这些数据仍完整保留在下列位置，请不要删除，'
          '关闭占用它们的程序后手动移回原处：${retained.join('；')}',
          cause: cause,
          retainedPaths: List<String>.unmodifiable(retained),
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

  /// 按账本倒序撤销 [moves]，返回没能搬回、仍留在新位置的项（空 = 全部还原）。绝不抛错：
  /// 单项失败不影响其余项。可以重复执行——判断依据是磁盘上的现状，已经还原的项是空操作。
  ///
  /// 只删两种东西：源仍在旧根的副本（[_MoveUnitState.copied]），和本次自建且已经空了的目标
  /// 目录。用户选定的 newRoot 本体（TODO-1182）、合并搬入时先于迁移就在的内容（BUG-1188）
  /// 都不在账本上，碰不到。
  static Future<List<String>> _rollbackMoves(List<_MovePlan> moves) async {
    final List<String> retained = <String>[];
    for (final _MovePlan plan in moves.reversed) {
      for (final _MoveUnit unit in plan.units.reversed) {
        if (!await _rollbackUnit(unit)) retained.add(unit.dst);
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
    return retained;
  }

  /// 撤销一项。返回 false = 新位置上可能还有唯一一份数据。
  static Future<bool> _rollbackUnit(_MoveUnit unit) async {
    switch (unit.state) {
      case _MoveUnitState.untouched:
        return true;
      case _MoveUnitState.moved:
        return _restoreEntry(unit.dst, unit.src, topLevel: true);
      case _MoveUnitState.copied:
        // 提交前绝不删源（TODO-1324），源理应还在；万一不在，副本就是唯一一份。
        if (!await _exists(unit.src)) return !await _exists(unit.dst);
        try {
          if (await _exists(unit.dst)) {
            await _withLockRetry(() async {
              debugFaultInjector?.call(
                DataRootMigrationStep.discardCopy,
                unit.dst,
              );
              await (await _entityAt(unit.dst)).delete(recursive: true);
            });
          }
        } catch (e) {
          debugPrint('DataRootMigrator: 清理已复制的副本失败 ${unit.dst}: $e');
        }
        return true;
    }
  }

  /// 把 [from] 搬回 [back]，返回是否已经没有数据只剩在 [from] 里。
  ///
  /// 先整项改名；改不动（锁、权限、旧位置又被建出了同名目录）就逐个子项搬，单个文件再退到
  /// 「复制 → 校验 → 删副本」。任何时刻每个文件都至少有一份完整的：旧位置上已有的内容不
  /// 覆盖、不删除（那可能是搬走之后新写的），写坏的半份只删自己刚写的那份。
  static Future<bool> _restoreEntry(
    String from,
    String back, {
    bool topLevel = false,
  }) async {
    try {
      final FileSystemEntityType type = await FileSystemEntity.type(
        from,
        followLinks: false,
      );
      if (type == FileSystemEntityType.notFound) {
        // 两边都看不到（如外接盘掉线）不能当成「已搬回」。
        return await _exists(back);
      }
      final FileSystemEntity entity = await _entityAt(from);
      if (!await _exists(back)) {
        Future<void> rename() async {
          debugFaultInjector?.call(DataRootMigrationStep.restoreRename, from);
          await Directory(p.dirname(back)).create(recursive: true);
          await entity.rename(back);
        }

        try {
          // 只有整项值得等锁释放；拆开后逐个子项再各等几秒，坏盘上会等到没有尽头。
          await (topLevel ? _withLockRetry(rename) : rename());
          return true;
        } on FileSystemException catch (e) {
          debugPrint('DataRootMigrator: 改名搬回失败，改为逐项搬回 $from: $e');
          if (!await _exists(from)) return await _exists(back);
        }
      }
      if (entity is Directory) {
        final FileSystemEntityType backType = await FileSystemEntity.type(
          back,
          followLinks: false,
        );
        if (backType != FileSystemEntityType.notFound &&
            backType != FileSystemEntityType.directory) {
          debugPrint('DataRootMigrator: 旧位置已被别的内容占用，保留 $from');
          return false;
        }
        await Directory(back).create(recursive: true);
        bool restored = true;
        for (final FileSystemEntity child
            in await entity.list(followLinks: false).toList()) {
          if (!await _restoreEntry(
            child.path,
            p.join(back, p.basename(child.path)),
          )) {
            restored = false;
          }
        }
        if (restored) await _discardRestored(entity);
        return restored;
      }
      if (entity is Link) {
        if (await _exists(back)) return false;
        await Link(back).create(await entity.target());
        await _discardRestored(entity);
        return true;
      }
      final File file = File(from);
      if (await _exists(back)) {
        // 上一遍回滚已经写回、只是副本没删掉：内容一致就算搬回。
        if (!await _sameFileContent(file, File(back))) {
          debugPrint('DataRootMigrator: 旧位置已有内容不同的同名文件，保留 $from');
          return false;
        }
        await _discardRestored(file);
        return true;
      }
      try {
        await _copyFileVerified(
          file,
          File(back),
          from,
          step: DataRootMigrationStep.restoreCopy,
        );
      } on DataRootNameCollisionException {
        rethrow; // 刚被别人占上的位置，不是自己写的半份。
      } catch (_) {
        if (await _exists(back)) await File(back).delete();
        rethrow;
      }
      await _discardRestored(file);
      return true;
    } catch (e) {
      debugPrint('DataRootMigrator: 搬回失败，数据仍保留在 $from: $e');
      return false;
    }
  }

  /// 删掉已经在旧位置有完整一份的副本。目录非递归删（里面应当已经空了）。删不掉不影响
  /// 数据，只记日志。
  static Future<void> _discardRestored(FileSystemEntity entity) async {
    try {
      await entity.delete();
    } on FileSystemException catch (e) {
      debugPrint('DataRootMigrator: 副本删不掉，保留 ${entity.path}: $e');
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

  static Future<void> _deleteIfPresent(Directory dir) async {
    if (await dir.exists()) {
      // 迁移末尾删旧根同样可能撞瞬态锁（AV 扫刚搬完的文件）：有界重试后仍锁则由调用方
      // 的 best-effort catch 记日志放行（数据已在新根，残留可后续清）。
      await _withLockRetry(() => dir.delete(recursive: true));
    }
  }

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

  /// 跨盘 copy+verify **已成功**后删源。删源属清理、不属迁移关键路径：源被顽固锁住
  /// （删不掉）时**不判迁移失败**——校验过的完整数据已在新根、pref 随后照写、重启读
  /// 新根；旧根残留留待后续清理（TODO-935 授权的次级降级，避免「整库已复制完却因删源
  /// 被占用而回滚、位置没变」）。先做有界退避重试吃掉瞬态锁；仍是锁码则吞并记日志，非锁
  /// 错误照常上抛（真实的 IO 故障不该被掩盖）。
  static Future<void> _deleteSourceAfterVerifiedCopy(
    FileSystemEntity src,
  ) async {
    try {
      await _withLockRetry(() => src.delete(recursive: true));
    } on FileSystemException catch (e) {
      if (_isWindowsLockCode(e.osError?.errorCode)) {
        debugPrint(
          'DataRootMigrator: 跨盘复制已校验完成但源删除被占用，保留旧根残留继续'
          '（数据已在新根）: ${src.path}: $e',
        );
        return;
      }
      rethrow;
    }
  }

  /// 源根 [root] **顶层**里需要留在原地的 prefs 文件基名集合（基名前缀命中
  /// [_prefsFileNamePrefixes]）。默认根迁移时命中 `shared_preferences.json`（及可能的
  /// sidecar）；自定义根 support（`<root>/support`，顶层无 prefs）→ 返回空集，搬移逻辑
  /// 自然走原子 rename 快路径。root 不存在 → 空集。只看顶层文件，不递归、不含目录。
  static Set<String> _prefsFileNamesToPreserveAt(Directory root) {
    if (!root.existsSync()) return const <String>{};
    final Set<String> names = <String>{};
    for (final FileSystemEntity e in root.listSync(
      recursive: false,
      followLinks: false,
    )) {
      if (e is! File) continue;
      final String name = p.basename(e.path);
      if (_isPrefsFileName(name)) names.add(name);
    }
    return names;
  }

  /// 文件基名是否属于 SharedPreferences 落盘族（按 [_prefsFileNamePrefixes] 前缀判定，
  /// 覆盖 `.json` / `.json.lock` / journal / `.bak` 等 sidecar）。
  static bool _isPrefsFileName(String basename) {
    for (final String prefix in _prefsFileNamePrefixes) {
      if (basename.startsWith(prefix)) return true;
    }
    return false;
  }

  /// 迁移成功后删旧 support 根，但**保住**留在原地的 prefs 文件（[preservedNames]）。
  /// 选择性搬移后 [oldSupportRoot] 顶层应只剩这些 prefs 文件——删除其余任何残留（防御性：
  /// 正常情况无残留），保留 prefs 本体（那是持久化 data_root 的地方），且不因目录非空删不掉
  /// 而报错。[preservedNames] 为空（自定义根迁移，无 prefs 需保）→ 退回整目录删除。
  static Future<void> _deleteOldSupportPreservingPrefs(
    Directory oldSupportRoot,
    Set<String> preservedNames,
  ) async {
    if (preservedNames.isEmpty) {
      await _deleteIfPresent(oldSupportRoot);
      return;
    }
    if (!await oldSupportRoot.exists()) return;
    for (final FileSystemEntity e in oldSupportRoot.listSync(
      recursive: false,
      followLinks: false,
    )) {
      final String name = p.basename(e.path);
      if (preservedNames.contains(name)) continue; // 保住 prefs 本体。
      try {
        if (e is Directory) {
          await e.delete(recursive: true);
        } else {
          await e.delete();
        }
      } on FileSystemException catch (err) {
        // 尽力清理残留；删不掉不致命（数据已在新根，prefs 已保）。
        debugPrint('DataRootMigrator: 清理旧 support 残留失败 ${e.path}: $err');
      }
    }
    // 不删 oldSupportRoot 目录本身：它现在承载着 prefs 文件，是固定平台落点。
  }

  /// 新根切换成功（pref 已写）后删旧根，删不掉只记日志不抛（数据已在新根）。
  static Future<void> _deleteOldRootAfterSwitch(Directory dir) async {
    try {
      await _deleteIfPresent(dir);
    } catch (e) {
      debugPrint('DataRootMigrator: 新根已切换，旧根清理失败 ${dir.path}: $e');
    }
  }

  /// TODO-1324：**异步** list（非 listSync）——绝不在主 isolate 上同步递归列大目录（冻结 UI）。
  ///
  /// BUG-1188：[ignoreTopLevelNames] 里的**顶层**项整棵跳过（用于忽略目标 support 根里
  /// 刻意不参与搬移的 `shared_preferences.json` 族）。只忽略顶层同名项，子目录里的同名文件
  /// 照常算数据。
  static Future<bool> _hasAnyFileAsync(
    Directory dir, {
    Set<String> ignoreTopLevelNames = const <String>{},
  }) async {
    // followLinks: false —— 同 [_preflightCopySource]：不追 junction/symlink（TODO-1226）。
    await for (final FileSystemEntity e in dir.list(
      recursive: false,
      followLinks: false,
    )) {
      if (ignoreTopLevelNames.contains(p.basename(e.path))) continue;
      // 链接也算已有内容：它是别人放在这里的，迁移不能当空位占用。
      if (e is! Directory) return true;
      if (await _hasAnyFileAsync(e)) return true;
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
  /// （libtorrent 本来也加载不了）原样跳过。返回值可在后续步骤失败时 [FastResumeRebase.revert]。
  ///
  /// 调用方必须保证引擎已经停下（`DownloadCenterHost.releaseEmbeddedTorrentForDataRootMove`
  /// 先强制落一次 resume 再关 session）：否则引擎之后的落盘会把旧路径写回来。
  static Future<FastResumeRebase> rebaseEmbeddedTorrentFastResume({
    required String documentsRoot,
    required DocumentsPathRebaser docs,
  }) => rebaseFastResumeDirectory(
    embeddedTorrentFastResumeDirectory(documentsRoot),
    docs.rebase,
  );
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
}

class _MovePlan {
  _MovePlan(
    this.src,
    this.dst, {
    required this.includeTopLevelNames,
    required this.excludeTopLevelNames,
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

  Future<void> ensureDestination() async {
    if (await dst.exists()) return;
    await dst.create(recursive: true);
    createdDestination = true;
  }

  /// TODO-1226：只允许搬移的顶层项基名白名单；null = 全部可搬（Fushi 专属根整树
  /// 语义）。非 null（共享用户 `Documents`）⇒ 白名单外的顶层项（用户文件、shell
  /// junction）绝不触碰，回滚同样走合并式搬回。
  final Set<String>? includeTopLevelNames;

  /// 搬移时需留在源根顶层的文件基名（prefs 文件）。非空 ⇒ 走选择性搬移（非整目录
  /// rename），回滚也走合并式（dst 顶层项逐个搬回 src，不能整目录 rename 覆盖 src——src
  /// 里还留着 prefs）。
  final Set<String> excludeTopLevelNames;

  /// 有没有哪一项走了「跨盘复制、源延迟到提交后才删」（只进取证摘要）。
  bool get deferredCopy =>
      units.any((_MoveUnit unit) => unit.state == _MoveUnitState.copied);

  bool get isSelective =>
      includeTopLevelNames != null ||
      excludeTopLevelNames.isNotEmpty ||
      mergeIntoDestination;

  /// 顶层项 [name] 是否应被搬移：命中白名单（或无白名单）且不在排除集。
  bool shouldMoveTopLevel(String name) =>
      (includeTopLevelNames?.contains(name) ?? true) &&
      !excludeTopLevelNames.contains(name);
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
