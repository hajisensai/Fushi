import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
// 旧路径改写器的 [PathValueShape] 在 path_rebase_coverage.dart（随 D2-app 删除）。
import 'package:fushi_core/fushi_core.dart' hide PathValueShape;
import 'package:path/path.dart' as p;

import 'package:drift/drift.dart' show QueryRow, Variable;

import 'package:fushi_engine/media/media_pref_keys.dart' show dbSourcePrefKey;
import 'package:fushi_engine/media/video/video_subtitle_source.dart'
    show SubtitleSource;
import 'package:fushi/src/models/local_audio_manager.dart'
    show LocalAudioManager;
import 'package:fushi/src/profile/profile_keys.dart' show ProfileKeys;
import 'package:fushi/src/storage/app_database_host_context.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/path_rebase_coverage.dart';
import 'package:fushi_engine/media/torrent/torrent_fast_resume.dart';
import 'package:fushi/src/sync/backup_path_rebase.dart'
    show
        joinPrefTag,
        normalizeAudioSourceConfigsJson,
        normalizeLocalAudioDbsJson,
        rebaseFontCatalogJson,
        rebaseFontListJson,
        rebasePath,
        splitPrefTag;

/// TODO-935 E1：把应用「数据存储位置」整目录迁到新 dataRoot 的引擎（仅桌面）。
///
/// **本类只负责把数据从旧根搬到新根并把 DB 内绝对路径改写为新根**；它不接 UI、不重启
/// 进程、不在移动端调用（沙箱固定）。设置 UI（E2）/ 重启换根（E3）在后续阶段。
///
/// 设计准则：
///  - **可纯单测**：引擎不直接持有 `AppModel` / 全局单例。需要先关闭的运行时句柄
///    （Drift DB / 词典 FFI / 音频）作为 [DataRootMigrationRequest.closeResources]
///    回调传入；引擎只负责「确保关闭已发生」并执行文件系统 + DB 文件级改写。
///  - **失败回滚铁律**：迁移前**绝不删**旧目录；新根校验通过 + DB rebase 成功，才删旧
///    根。任一步失败 → 保留旧根、清理新根半成品、抛错、**不写 data_root**（断电/跨盘安全）。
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
  // 根」会被误判成默认位置。该不变量由 `data_root_default_location_test.dart` 守卫。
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
    required this.closeResources,
    required this.commitLocation,
    required this.documentsTopLevelIncludeNames,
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

  /// 迁移前**必须**完成的运行时关闭：checkpoint+关 Drift DB、关词典 FFI 句柄、停音频。
  /// 引擎在搬任何文件前 `await` 它；调用方负责真正关闭全局单例（保持引擎可纯测）。
  final Future<void> Function() closeResources;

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

/// 沙箱重定位台账（`SandboxRelocation`）：上次启动时的 documents / support 根，存在
/// DB 的 `preferences` 表里。定义在这里而不是 `sandbox_relocation.dart`：迁移引擎改写库内
/// 路径时要一并改写台账，而 `sandbox_relocation.dart` 已经 import 本文件。
const String kSandboxLedgerDocumentsRootPrefKey = 'sandbox_last_documents_root';
const String kSandboxLedgerSupportRootPrefKey = 'sandbox_last_support_root';

/// 迁移过程中可恢复的失败：旧根保持完整、未切换、新根半成品已清理。
class DataRootMigrationException implements Exception {
  const DataRootMigrationException(this.message, {this.cause});
  final String message;
  final Object? cause;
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

  /// 仅供单测（BUG-1174 ④）：在 DB 路径改写事务里、改完 video_books 之后抛错，用来
  /// 确定性验证「整段改写在单事务里，中途失败整体回滚、不留半改状态」。生产恒 false。
  @visibleForTesting
  static bool debugFailMidRebase = false;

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

  /// BUG-1174：所有承载路径的 pref key（含它们的值形态与改写理由）已收敛到
  /// `path_rebase_coverage.dart` 的 [kPathRebasePrefs]，这里不再重复声明。字体 key 的
  /// 字面值与单一真相编码器 [dbSourcePrefKey] 的一致性由
  /// `path_rebase_coverage_guard_test.dart` 锁定（与 `backup_service.dart` 同款做法）。

  /// 执行迁移。成功返回新 dataRoot 派生的 (documents, support) 根。
  ///
  /// 步骤：① await 关闭运行时句柄；② 校验新 dataRoot 可建且为空（不覆盖已有数据）；
  /// ③ 把旧 documents/support 整目录搬进新根的 documents/support；④ 在已搬过去的
  /// `fushi.db` 上把所有绝对路径列从旧根 rebase 到新根（含 prefs 里的字体 / 本地音频
  /// 库 JSON）；⑤ 写 data_root pref；⑥ pref 已写成功后尽力删除旧根。pref 写入前任一
  /// 步失败抛 [DataRootMigrationException]，旧根原样保留、新根半成品清理、不写 pref。
  Future<(Directory documents, Directory support)> migrate(
    DataRootMigrationRequest req,
  ) async {
    final Stopwatch elapsed = Stopwatch()..start();
    final Directory newRoot = Directory(req.target.pickedPath);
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
    await req.closeResources();

    // ② 整目录搬动（同盘 rename / 跨盘 copy+verify+delete）。先 documents 再 support；
    //    任一失败 → 回滚已搬的部分，清理新根半成品。
    //
    // **prefs 例外**：默认根迁移时 oldSupportRoot == 平台固定落点，内含活的
    // `shared_preferences.json`（data_root 配置本身就存在这里）。它必须留在原地——否则
    // 迁移后固定落点读不到 data_root，重启回退默认根（TODO-935/959 根因）。故对 support
    // 搬移排除源根顶层的 prefs 文件族；从自定义根迁移时源根顶层无 prefs → 排除集为空 →
    // 走原子 rename 快路径，行为不变。
    final Set<String> supportExclude = supportUnchanged
        ? const <String>{}
        : _prefsFileNamesToPreserveAt(req.oldSupportRoot);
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
    // BUG-1188：回滚时可以**整目录清掉**的「本次迁移自建子树」。support 根在两种情况下
    // 绝不能进这个列表：① 未变（它就是活着的平台固定落点，里面还躺着刚 rebase 完的
    // fushi.db）；② 合并搬入（里面有先于本次迁移就存在的 `shared_preferences.json`）。
    // 整目录删掉等于抹掉用户的全部设置与 data_root 配置本身。
    final List<Directory> createdSubtrees = <Directory>[
      newDocs,
      if (!supportUnchanged && !mergeSupport) newSupport,
    ];
    final List<_MovePlan> done = <_MovePlan>[];
    // TODO-1324（数据完整性铁律）：跨盘复制阶段**刻意保留的源**，只有在 DB rebase + pref
    // 提交都成功后才删除。任何在提交前的中断（崩溃 / 用户强杀卡住的迁移 / 任一步抛错）都能
    // 从**完整未删的旧根**恢复；旧实现在搬移阶段就 `_deleteSourceAfterVerifiedCopy` 删源，
    // 违反本类文档声明的「新根校验通过 + DB rebase 成功，才删旧根」，中断即丢已删源数据。
    final List<FileSystemEntity> deferredSourceDeletions = <FileSystemEntity>[];
    // 跨盘复制的进度状态：累积已复制文件数 + 两子树总文件数（同盘 rename 不计）。
    // 跨盘搬移前一次性数清总数，便于 UI 显示稳定的百分比；同盘搬移此对象不被用到。
    final _CopyProgress progress = _CopyProgress(req.onProgress);
    try {
      newRoot.createSync(recursive: true);
      for (final _MovePlan m in moves) {
        await _moveTree(m, progress, deferredSourceDeletions);
        done.add(m);
      }
    } catch (e) {
      await _rollbackMoves(done);
      // TODO-1182：回滚只清理迁移自己创建的 documents/support 子树，**绝不**删用户选定的
      // 整个 newRoot（它可能是安装目录或含用户其它文件）；newRoot 本体一律保留。
      await _cleanupCreatedSubtrees(createdSubtrees);
      if (_isFileInUseError(e)) {
        throw DataRootMigrationException(
          '有文件被占用，无法迁移数据（请关闭正在使用书库/音频的功能后重试），已回滚到旧根',
          cause: e,
        );
      }
      // 撞名拒绝原样上抛：调用方要给用户讲清是哪两个文件，包成泛化的「搬动失败」就只剩
      // 一句看不出原因的话。
      if (e is DataRootNameCollisionException) rethrow;
      throw DataRootMigrationException('搬动数据目录失败，已回滚到旧根', cause: e);
    }

    // ③ 在新根上把绝对路径从旧根 rebase 到新根：先内置引擎 fast-resume 文件
    //    （BUG-3541，失败可逐文件写回），再新 support 根的 fushi.db（单事务）。
    FastResumeRebase? fastResumeRebase;
    try {
      fastResumeRebase = await rebaseEmbeddedTorrentFastResume(
        documentsRoot: newDocs.path,
        docs: DocumentsPathRebaser(
          oldRoot: req.oldDocumentsRoot.path,
          newRoot: newDocs.path,
          scopeTopLevelNames: req.documentsTopLevelIncludeNames,
        ),
      );
      await _rebaseDatabasePaths(
        dbDirectory: newSupport.path,
        oldDocumentsRoot: req.oldDocumentsRoot.path,
        newDocumentsRoot: newDocs.path,
        newSupportRoot: newSupport.path,
        documentsScopeEntries: req.documentsTopLevelIncludeNames,
      );
    } catch (e) {
      // DB 改写失败：resume 先写回原字节（文件此刻还在新根），再把已搬目录搬回旧根、
      // 只清迁移自建子树（不删用户选定的 newRoot 本体）。
      await fastResumeRebase?.revert();
      await _rollbackMoves(done);
      await _cleanupCreatedSubtrees(createdSubtrees);
      throw DataRootMigrationException('改写数据库内绝对路径失败，已回滚到旧根', cause: e);
    }

    // ④ 全成功：先提交新位置（自定义根写 data_root / 默认位置清它并锚 nested 布局）；只有
    // 提交成功后才删除旧根。若提交失败，先把新 DB 路径 rebase 回旧根，再把目录搬回旧位置，
    // 避免下次启动仍按旧配置解析、而旧 DB 里已指向新根。提交成功后删旧根时，oldSupportRoot
    // 若保留了 prefs 文件（默认根迁移），只删非 prefs 残留、保住 prefs 本体（那正是持久化
    // data_root / documents_layout 的地方）。
    try {
      await req.commitLocation(req.target);
    } catch (e) {
      // BUG-3269：先把文件搬回旧根、再在 DB **此刻所在**的根上把路径反向改写——与正向
      // 「先搬再改写」、备份还原「先解出再改写」同一顺序。本地发音库的路径改写要看副本
      // 实际落在哪个根（[LocalAudioManager.resolveInternalPath]），先改写后搬回会把
      // 路径留在即将被清掉的新根。跨盘复制时旧根完好、旧 DB 从未改写过（反向改写是
      // 空操作）；同盘 rename 时 DB 随目录回到旧根；搬回失败时 DB 仍在新根，就地改写，
      // 绝不在没有主库的旧根上打开 [FushiDatabase]（那会新建一个空库）。
      await _rollbackMoves(done);
      final String dbHome =
          File(
            AppStorageArea.mainDatabase.pathUnder(req.oldSupportRoot.path),
          ).existsSync()
          ? req.oldSupportRoot.path
          : newSupport.path;
      try {
        await _rebaseDatabasePaths(
          dbDirectory: dbHome,
          oldDocumentsRoot: newDocs.path,
          newDocumentsRoot: req.oldDocumentsRoot.path,
          newSupportRoot: req.oldSupportRoot.path,
          documentsScopeEntries: req.documentsTopLevelIncludeNames,
        );
      } catch (rollbackError) {
        debugPrint(
          'DataRootMigrator: 写入 pref 失败后的 DB 路径回滚失败: '
          '$rollbackError',
        );
      }
      // fast-resume 同理：在文件**此刻所在**的根上反向改写（跨盘复制时旧根从未改写，
      // 反向改写是空操作；同盘 rename 时文件已随目录回到旧根）。
      final String resumeHome =
          Directory(
            embeddedTorrentFastResumeDirectory(req.oldDocumentsRoot.path),
          ).existsSync()
          ? req.oldDocumentsRoot.path
          : newDocs.path;
      try {
        await rebaseEmbeddedTorrentFastResume(
          documentsRoot: resumeHome,
          docs: DocumentsPathRebaser(
            oldRoot: newDocs.path,
            newRoot: req.oldDocumentsRoot.path,
            scopeTopLevelNames: req.documentsTopLevelIncludeNames,
          ),
        );
      } catch (rollbackError) {
        debugPrint(
          'DataRootMigrator: 写入 pref 失败后的 fast-resume 回滚失败: '
          '$rollbackError',
        );
      }
      await _cleanupCreatedSubtrees(createdSubtrees);
      throw DataRootMigrationException('写入新数据根设置失败，已回滚到旧根', cause: e);
    }

    // pref 已成功写入（提交完成）。此刻才删除跨盘复制阶段刻意保留的源——遵守本类的
    // 「失败回滚铁律」：DB rebase + pref 提交成功前绝不删源。删源属提交后的清理，不再属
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
    // 而此时源根就是目标根（刚 rebase 好的 fushi.db 正躺在里面）。
    if (!supportUnchanged) {
      await _deleteOldSupportPreservingPrefs(
        req.oldSupportRoot,
        supportExclude,
      );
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
        (p.isWithin(p.canonicalize(req.oldDocumentsRoot.path), canonNew) &&
            !nestedInSharedDocuments) ||
        p.isWithin(p.canonicalize(req.oldSupportRoot.path), canonNew)) {
      throw const DataRootMigrationException('新数据根不能位于旧数据目录内部');
    }
    // TODO-1182：拒绝把含正在运行 exe 的目录（安装目录）或其祖先目录当数据根。否则搬大库
    // 遇文件锁失败回滚时会试图删掉含运行程序的整个安装目录（删不掉、留半状态、pref 没写）。
    final String? exe = req.resolvedExecutablePath;
    if (exe != null && exe.trim().isNotEmpty) {
      final String canonExe = p.canonicalize(exe);
      if (p.isWithin(canonNew, canonExe)) {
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
      await dst.create(recursive: true);
      return;
    }
    if (plan.isSelective) {
      // 选择性搬移：白名单外 / 被排除的顶层项留在原地（TODO-1226 / prefs 例外）。
      await _moveTreeSelective(plan, progress, deferredSourceDeletions);
      return;
    }
    await dst.parent.create(recursive: true);
    if (!debugForceCopyFallback) {
      try {
        // Windows 上刚关闭的 DB/音频/FFI 句柄可能滞后释放，或 Defender/索引器短暂锁住
        // 树里某个文件 → rename 返回锁码 5/32/33；有界退避重试把瞬态锁转成成功。
        // 同盘原子 rename：源随之移走（单条 syscall、near-instant），无需延迟删源。
        await _withLockRetry(() => src.rename(dst.path));
        return;
      } on FileSystemException catch (e) {
        if (!_shouldCopyAfterRenameFailure(e)) rethrow;
      }
    }
    // 跨卷或 rename 被沙箱/权限层拒绝：copy + verify，**不立即删源**。TODO-1324：把源
    // 记入 deferredSourceDeletions，只有 DB rebase + pref 提交成功后才删（中断安全）。
    await _copyTreeVerified(src, dst, progress);
    plan.deferredCopy = true;
    deferredSourceDeletions.add(src);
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
    await dst.create(recursive: true);
    // 顶层项列举（非递归）：仅一层、成本低，保持同步无碍主 isolate。递归大树的开销在
    // _copyTreeVerified 的 _preflightCopySource（已异步化）里，不在此。
    for (final FileSystemEntity entity in src.listSync(
      recursive: false,
      followLinks: false,
    )) {
      final String name = p.basename(entity.path);
      if (!plan.shouldMoveTopLevel(name)) continue; // 白名单外 / prefs 留原地。
      final String target = p.join(dst.path, name);
      if (!debugForceCopyFallback) {
        try {
          // 同盘 rename：源随之移走（原子、near-instant），无需延迟删源。
          await _withLockRetry(() => entity.rename(target));
          plan.movedTopLevelNames.add(name);
          continue;
        } on FileSystemException catch (e) {
          if (!_shouldCopyAfterRenameFailure(e)) rethrow;
        }
      }
      // 跨卷或沙箱/权限拒绝 rename：整树复制校验（目录）/ 单文件复制校验，**不立即删源**。
      // TODO-1324：把源记入 deferredSourceDeletions，只有 pref 提交成功后才删（中断安全）。
      if (entity is Directory) {
        await _copyTreeVerified(entity, Directory(target), progress);
        plan.deferredCopy = true;
        deferredSourceDeletions.add(entity);
      } else if (entity is File) {
        // BUG-1869：顶层单文件也是一个进度单元——先计入分母再复制，否则分子会越过分母
        //（support 根顶层的 fushi.db / -wal / -shm 各多算一次 → 「623 / 620」）。
        progress.addToTotal(1);
        progress.fileCopied(
          await _copyFileVerified(entity, File(target), name),
        );
        plan.deferredCopy = true;
        deferredSourceDeletions.add(entity);
      }
    }
  }

  static bool _isCrossDevice(FileSystemException e) {
    return _isCrossDeviceErrorCode(e.osError?.errorCode);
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
    Directory dst, [
    _CopyProgress? progress,
  ]) async {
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
    // 进度模式：数清的总数并入全局分母，逐文件复制时累加分子。null（回滚路径）时不报告
    // 进度——回滚是异常清理，没有 UI 等它。
    progress?.addToTotal(fileCount);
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
        progress?.fileCopied(bytes);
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
  static Future<int> _copyFileVerified(File src, File dst, String label) async {
    await dst.parent.create(recursive: true);
    if (await FileSystemEntity.type(dst.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw DataRootNameCollisionException(
        relativePath: label,
        collidesWith: _existingNameAt(dst.path, dst.parent.path) ?? label,
      );
    }
    await src.copy(dst.path);
    final int srcLen = await src.length();
    final int dstLen = await dst.length();
    if (srcLen != dstLen) {
      throw DataRootMigrationException(
        '跨盘复制校验失败：$label 字节数不一致（$srcLen != $dstLen）',
      );
    }
    return srcLen;
  }

  Future<void> _rollbackMoves(List<_MovePlan> done) async {
    // 把已搬到新根的子树搬回旧根原位（尽力而为）。选择性搬移的 plan（support + prefs
    // 例外）：src 里还留着 prefs 文件，不能整目录 rename 覆盖 → 逐顶层项合并搬回。
    for (final _MovePlan m in done.reversed) {
      if (m.deferredCopy) {
        // TODO-1324：跨盘复制且源尚未删除（延迟到提交后）——源在旧根**完好无损**，无需搬回。
        // 新根里的副本由随后的 _cleanupCreatedSubtrees 整目录清除。这是本次修复的核心不变量：
        // 提交前绝不删源 → 任何失败/中断都能从完整旧根恢复，回滚只是清掉新根半成品。
        continue;
      }
      if (m.isSelective) {
        await _rollbackSelective(m);
        continue;
      }
      try {
        if (await m.dst.exists()) {
          if (await m.src.exists()) await m.src.delete(recursive: true);
          await m.dst.rename(m.src.path);
        }
      } on FileSystemException catch (e) {
        if (_shouldCopyAfterRenameFailure(e)) {
          try {
            await _copyTreeVerified(m.dst, m.src);
            await m.dst.delete(recursive: true);
          } catch (e2) {
            debugPrint('DataRootMigrator: 跨盘回滚失败 ${m.dst.path}: $e2');
          }
        } else {
          debugPrint('DataRootMigrator: 回滚失败 ${m.dst.path}: $e');
        }
      }
    }
  }

  /// 选择性搬移的回滚：把**本次真正搬进去**的顶层项（[_MovePlan.movedTopLevelNames]）
  /// 逐个从 [m.dst] 搬回 [m.src]，同卷 rename / 跨卷 copy+delete；搬完删掉本次自建的 dst
  /// 目录。尽力而为——回滚是异常清理，任何一步失败只记日志不再抛。
  ///
  /// BUG-1188：判据从「列 dst 的全部顶层项」改成「本次搬进去的那些项」，并在
  /// [_MovePlan.mergeIntoDestination] 时保留 dst 本体。旧实现假设 dst 是迁移自建的空目录，
  /// 合并搬入（归一化回默认位置，dst = 平台固定落点）下会把用户的 `shared_preferences.json`
  /// 一起搬进即将被删的旧根、再把 dst 整个删掉 = 抹掉全部设置。
  Future<void> _rollbackSelective(_MovePlan m) async {
    try {
      if (!await m.dst.exists()) return;
      await m.src.create(recursive: true);
      for (final String name in m.movedTopLevelNames) {
        final String from = p.join(m.dst.path, name);
        final FileSystemEntity entity = await FileSystemEntity.isDirectory(from)
            ? Directory(from)
            : File(from);
        if (!await entity.exists()) continue;
        final String back = p.join(m.src.path, name);
        try {
          await entity.rename(back);
        } on FileSystemException catch (e) {
          if (!_isCrossDevice(e)) rethrow;
          if (entity is Directory) {
            await _copyTreeVerified(entity, Directory(back));
            await entity.delete(recursive: true);
          } else if (entity is File) {
            await entity.copy(back);
            await entity.delete();
          }
        }
      }
      if (!m.mergeIntoDestination) await _deleteIfPresent(m.dst);
    } catch (e) {
      debugPrint('DataRootMigrator: 选择性回滚失败 ${m.dst.path}: $e');
    }
  }

  static Future<void> _deleteIfPresent(Directory dir) async {
    if (await dir.exists()) {
      // 迁移末尾删旧根同样可能撞瞬态锁（AV 扫刚搬完的文件）：有界重试后仍锁则由调用方
      // 的 best-effort catch 记日志放行（数据已在新根，残留可后续清）。
      await _withLockRetry(() => dir.delete(recursive: true));
    }
  }

  /// TODO-1182：回滚时只删迁移**自己创建**的目标子树，**绝不**触碰用户选定的根本体（它可能
  /// 是安装目录或含用户其它文件）。[_validateTarget] 已保证迁移前这些子树为空或不存在，故此处
  /// 清掉的必然是本次迁移搬进去的数据（正常路径下 `_rollbackMoves` 已把它们搬回旧根、这里是
  /// 幂等兜底）。尽力而为：任一子树删不掉只记日志不抛（数据已回滚在旧根，用户根保留完整）。
  ///
  /// BUG-1188：[subtrees] 由 `migrate` 计算——support 根未变 / 合并搬入时它**不在列表里**
  /// （那是活着的平台固定落点，删掉等于抹掉用户全部设置）。
  static Future<void> _cleanupCreatedSubtrees(List<Directory> subtrees) async {
    for (final Directory sub in subtrees) {
      try {
        await _deleteIfPresent(sub);
      } catch (e) {
        debugPrint('DataRootMigrator: 清理迁移自建子树失败 ${sub.path}: $e');
      }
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
      if (e is File) return true;
      if (e is Directory && await _hasAnyFileAsync(e)) return true;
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

  /// 在 [dbDirectory] 的 `fushi.db` 上把所有数据根内绝对路径从旧根 rebase 到新根。
  ///
  /// 覆盖清单的**单一真相源**是 `path_rebase_coverage.dart`（[kPathRebaseColumns] /
  /// [kPathRebasePrefs]），守卫测试 `path_rebase_coverage_guard_test.dart` 双向比对
  /// 源码与声明——新增一列存路径而忘了这里，CI 会红。
  ///
  /// 三条 BUG-1174 的铁律：
  ///  1. **作用域谓词 = 搬移作用域**（[DocumentsPathRebaser]）。判据不是「以旧根开头」
  ///     而是「相对旧根的首段命中本次真正会被搬走的顶层项集合」。新根落在旧根内部
  ///     （`<Documents>` → `<Documents>/Fushi/data`）时，已改写过的路径首段是
  ///     `Fushi`（不在白名单里）→ 天然跳过，函数**本质幂等**，跑几遍结果一样。
  ///  2. **单事务**：整段改写包在 `db.transaction()` 里，中途失败整体回滚，绝不留
  ///     「一半指新根、一半指旧根」的半状态（外层回滚只搬文件，救不了半改的 DB）。
  ///  3. **prefs 与 profile_settings 共用同一个改写函数**（[rebaseMigratedPrefValue]）。
  ///     `profile_settings` 是每 Profile 的 pref 全量副本，只改 `preferences` 的话用户
  ///     切一次 Profile 就把旧根路径整体写回来。
  ///
  /// `MediaSources.rootPath` / `Galgames.exePath` 等**外部**路径不改写（理由逐列写在
  /// [kPathRebaseColumns] 里）。
  Future<void> _rebaseDatabasePaths({
    required String dbDirectory,
    required String oldDocumentsRoot,
    required String newDocumentsRoot,
    required String newSupportRoot,
    required Set<String>? documentsScopeEntries,
  }) async {
    final FushiDatabase db = FushiDatabase(
      dbDirectory,
      hostContext: AppDatabaseHostContexts.live,
    );
    try {
      await rebaseOpenDatabasePaths(
        db: db,
        docs: DocumentsPathRebaser(
          oldRoot: oldDocumentsRoot,
          newRoot: newDocumentsRoot,
          scopeTopLevelNames: documentsScopeEntries,
        ),
        newSupportRoot: newSupportRoot,
      );
      // 库里的路径此刻已指向新根：沙箱重定位台账（上次启动的根）同步记成新根，与路径
      // 「同生共死」。不记的话下次启动台账 ≠ 解析出的根，会把刚改写好的全库再按台账
      // 重基一遍、留下一条「rebased ledger」——改写本身是空操作，但取证时看起来就像根
      // 无故跳了一次。回滚路径同样经这里（新旧对调），台账跟着回到旧根。
      await db.setPref(kSandboxLedgerDocumentsRootPrefKey, newDocumentsRoot);
      await db.setPref(kSandboxLedgerSupportRootPrefKey, newSupportRoot);
    } finally {
      await db.close();
    }
  }

  /// 同一段改写，作用在**已经打开**的 [db] 上。
  ///
  /// 抽出来是因为它有第二个调用者：启动期的沙箱重定位自愈
  /// （`sandbox_relocation.dart`）。那条路径里 app 正握着这个库，不能像
  /// [_rebaseDatabasePaths] 那样按目录另开一个 [FushiDatabase] 连接。
  ///
  /// **两条路径必须共用这一份调用清单**——覆盖面的真相源是
  /// `path_rebase_coverage.dart`，各自抄一份表就等于给「新增路径列」留了两个
  /// 会漂开的登记处。
  ///
  /// [includePreferences]=false 只改写表、不碰 `preferences` / `profile_settings`：
  /// 第三个调用者——改下载根时搬已下载内容（`download_root_migrator.dart`）——发生在
  /// app 运行中，偏好仓库握着内存副本，直接改库会被下一次写偏好覆盖回去；那条路径
  /// 搬的是下载域子目录，偏好里也没有指向它们的路径。
  static Future<void> rebaseOpenDatabasePaths({
    required FushiDatabase db,
    required DocumentsPathRebaser docs,
    required String newSupportRoot,
    bool includePreferences = true,
  }) async {
    await db.transaction(() async {
      await _rebaseEpubBooks(db, docs);
      await _rebaseAudiobooks(db, docs);
      await _rebaseSrtBooks(db, docs);
      await _rebaseVideoBooks(db, docs);
      if (debugFailMidRebase) {
        throw StateError('debugFailMidRebase');
      }
      await _rebaseVideoFileSpecs(db, docs);
      await _rebaseAnidbFileIdentities(db, docs);
      await _rebaseGalgames(db, docs);
      await _rebaseMusicAlbums(db, docs);
      await _rebaseMusicTracks(db, docs);
      await _rebaseMediaCollections(db, docs);
      await _rebaseCollectionScrapeMeta(db, docs);
      await _rebaseCollectionRelations(db, docs);
      await _rebaseMediaImages(db, docs);
      await _rebaseItemImages(db, docs);
      await _rebaseVideoMetadataExtras(db, docs);
      await _rebaseVideoDownloadJobs(db, docs);
      await _rebaseVideoDownloadJobFiles(db, docs);
      await _rebaseVideoDownloadJobSubtitles(db, docs);
      await _rebaseMediaOpenHistory(db, docs);
      if (includePreferences) {
        await _rebasePreferences(db, docs, newSupportRoot);
        await _rebaseProfileSettings(db, docs, newSupportRoot);
      }
    });
    // checkpoint 必须在事务**外**：SQLite 不允许在活动事务里 wal_checkpoint。
    await db.customStatement('PRAGMA wal_checkpoint(TRUNCATE)');
  }

  /// epub_books：epubPath / extractDir / coverPath。前者与 coverPath 按声明其实不是
  /// 数据根内路径（裸文件名 / 相对 href），改写是防御性 no-op，保留调用与历史行为一致。
  /// 编码 / JSON 路径列（[PathValueConverter]）的行值是**解析后**的本机形态；裸 SQL 写回前
  /// 换回库内形态（[storeRawPathColumns]）。
  static String? _storedJson(
    FushiDatabase db,
    String table,
    String column,
    String? value,
  ) =>
      storeRawPathColumns(db, table, <String, Object?>{column: value})[column]
          as String?;

  static Future<void> _rebaseEpubBooks(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final EpubBookRow b in await db.getAllEpubBooks()) {
      await db.updateEpubBookContentPaths(
        b.bookKey,
        epubPath: docs.rebase(b.epubPath),
        extractDir: docs.rebaseStoredNullable(b.extractDir),
        coverPath: docs.rebaseNullable(b.coverPath),
      );
    }
  }

  /// audiobooks：audioRoot / audioPathsJson（列表）/ alignmentPath。
  static Future<void> _rebaseAudiobooks(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final AudiobookRow a in await db.getAllAudiobooks()) {
      await db.updateAudiobookPaths(
        a.bookKey,
        audioRoot: docs.rebaseStoredNullable(a.audioRoot),
        audioPathsJson: _rebaseJsonStringList(a.audioPathsJson, docs),
        alignmentPath: docs.rebaseStoredNullable(a.alignmentPath),
      );
    }
  }

  /// srt_books（独立 SRT/有声书，无 epub 背书）：四列都在 documents 根下。
  static Future<void> _rebaseSrtBooks(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final SrtBookRow s in await db.getAllSrtBooks()) {
      await db.customStatement(
        'UPDATE srt_books SET '
        'audio_root = ?, audio_paths_json = ?, srt_path = ?, cover_path = ? '
        'WHERE id = ?',
        <Object?>[
          docs.rebaseStoredNullable(s.audioRoot)?.encode(),
          _storedJson(
            db,
            'srt_books',
            'audio_paths_json',
            _rebaseJsonStringList(s.audioPathsJson, docs),
          ),
          docs.rebaseStoredNullable(s.srtPath)?.encode(),
          docs.rebaseStoredNullable(s.coverPath)?.encode(),
          s.id,
        ],
      );
    }
  }

  /// video_books：video_path / playlist_json / cover_path / subtitle_source ×2。
  ///
  /// - cover_path 是应用自有资产（`<documents>/video_covers`），TODO-1255 补的漏项。
  /// - **subtitle_source / secondary_subtitle_source 是 BUG-1174 补的漏项**：四态编码
  ///   里只有「外挂绝对路径」态该改写，`embedded:<n>` / `off:` 两个哨兵显式判掉。
  ///   `video_subtitles/` 在搬移白名单里，不改写 = 所有外挂字幕失联。
  static Future<void> _rebaseVideoBooks(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final VideoBookRow v in await db.allVideoBooks()) {
      final String? newVideoPath = docs
          .rebaseStoredNullable(v.videoPath)
          ?.encode();
      final String? newPlaylist = _rebasePlaylistJson(v.playlistJson, docs);
      final String? newCover = docs.rebaseStoredNullable(v.coverPath)?.encode();
      final String? newSubtitle = rebaseSubtitleSource(v.subtitleSource, docs);
      final String? newSecondary = rebaseSubtitleSource(
        v.secondarySubtitleSource,
        docs,
      );
      if (newVideoPath == v.videoPath?.encode() &&
          newPlaylist == v.playlistJson &&
          newCover == v.coverPath?.encode() &&
          newSubtitle == v.subtitleSource &&
          newSecondary == v.secondarySubtitleSource) {
        continue;
      }
      await db.customStatement(
        'UPDATE video_books SET video_path = ?, playlist_json = ?, '
        'cover_path = ?, subtitle_source = ?, secondary_subtitle_source = ? '
        'WHERE book_uid = ?',
        <Object?>[
          newVideoPath,
          _storedJson(db, 'video_books', 'playlist_json', newPlaylist),
          newCover,
          _storedJson(db, 'video_books', 'subtitle_source', newSubtitle),
          _storedJson(
            db,
            'video_books',
            'secondary_subtitle_source',
            newSecondary,
          ),
          v.bookUid,
        ],
      );
    }
  }

  /// video_file_specs：file_path（v95 规格探测缓存的**主键**）。
  ///
  /// 这张表是可重建缓存，理论上不改写也不会丢数据——但键指向旧路径就永远命不中，用户
  /// 换完数据位置后整个库的清晰度/HDR 角标会集体消失，然后几百个文件挨个重新 ffprobe
  /// 才慢慢长回来。改写只是一条 UPDATE，没有理由让用户白等这一轮。
  ///
  /// 用 `UPDATE OR REPLACE`：主键改写理论上可能撞上一条已存在的目标行（旧根与新根
  /// 嵌套时两条路径可能归一到同一新值），撞了就让后写的覆盖，**不让整个迁移事务因为
  /// 一条缓存行的主键冲突而回滚**——缓存的正确性远低于迁移本身。
  static Future<void> _rebaseVideoFileSpecs(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect('SELECT file_path FROM video_file_specs')
        .get();
    for (final QueryRow row in rows) {
      final String oldPath = row.read<String>('file_path');
      final String newPath = docs.rebaseStoredText(oldPath);
      if (newPath == oldPath) continue;
      await db.customStatement(
        'UPDATE OR REPLACE video_file_specs SET file_path = ? '
        'WHERE file_path = ?',
        <Object?>[newPath, oldPath],
      );
    }
  }

  /// anidb_file_identities：file_path（v106 文件级 AniDB 身份的路径提示，非主键）。
  ///
  /// 主键是 (ed2k, file_size)，路径只服务「同路径同大小同 mtime 免重算哈希」的快路径。
  /// 不改写不丢身份（哈希后按内容键仍命中），但数据根搬家后每个文件都要重算一遍
  /// ED2K——几十 GB 的顺序读——才能命中；改写只是一条 UPDATE。
  static Future<void> _rebaseAnidbFileIdentities(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT ed2k, file_size, file_path FROM anidb_file_identities '
          'WHERE file_path IS NOT NULL',
        )
        .get();
    for (final QueryRow row in rows) {
      final String oldPath = row.read<String>('file_path');
      final String newPath = docs.rebaseStoredText(oldPath);
      if (newPath == oldPath) continue;
      await db.customStatement(
        'UPDATE anidb_file_identities SET file_path = ? '
        'WHERE ed2k = ? AND file_size = ?',
        <Object?>[
          newPath,
          row.read<String>('ed2k'),
          row.read<int>('file_size'),
        ],
      );
    }
  }

  /// galgames：cover_path（`<documents>/game_covers/<id>.<ext>`）。BUG-1174 漏项，与
  /// TODO-1255 的 video_books.cover_path 完全同型 —— 不改写 = 整个游戏库封面退化成默认
  /// 手柄图标。exe_path / workdir / launch_args 是用户外部安装位置，**绝不**改写。
  static Future<void> _rebaseGalgames(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final GalgameRow g in await db.getAllGalgames()) {
      final String? newCover = docs.rebaseStoredNullable(g.coverPath)?.encode();
      if (newCover == g.coverPath?.encode()) continue;
      await db.customStatement(
        'UPDATE galgames SET cover_path = ? WHERE id = ?',
        <Object?>[newCover, g.id],
      );
    }
  }

  /// music_albums：cover_path。这一列混放两种路径：扫描到的目录封面（用户曲库里的
  /// `cover.jpg`，外部路径、**绝不**改写）与刮削下载的 Cover Art Archive 封面
  /// （`<documents>/music_covers/<发行 MBID>.jpg`，应用自有资产、必须随根改写）。
  /// [DocumentsPathRebaser.rebaseNullable] 只改写落在旧 documents 根内的值，外部路径原样。
  static Future<void> _rebaseMusicAlbums(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final MusicAlbumRow a in await db.listAllMusicAlbumsForPathRebase()) {
      final String? newCover = docs.rebaseStoredNullable(a.coverPath)?.encode();
      if (newCover == a.coverPath?.encode()) continue;
      await db.customStatement(
        'UPDATE music_albums SET cover_path = ? WHERE album_uid = ?',
        <Object?>[newCover, a.albumUid],
      );
    }
  }

  /// music_tracks：path。曲目几乎都在用户自己的曲库目录（外部路径、**绝不**改写）；
  /// 落在数据根内的只有音频 CD 抓轨（`<documents>/audio_cd/`，登记在搬移白名单里）——
  /// 它们以前按「无画面视频」进 video_books、由 [_rebaseVideoBooks] 改写，纯音频改归
  /// 音乐库（反馈 QAondMh4M5）后改由这里改写，否则换数据根后抓好的 CD 全部失联。
  /// `track_uid` 是身份不是位置，不跟着改（歌单 / 歌词 / 播放记录都挂在它上面）。
  static Future<void> _rebaseMusicTracks(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final MusicTrackRow t in await db.select(db.musicTracks).get()) {
      final String newPath = docs.rebaseStored(t.path).encode();
      if (newPath == t.path.encode()) continue;
      // 路径键跟着改（v145）：扫描落库按它认出「库里已有的同一个文件」。
      await db.customStatement(
        'UPDATE music_tracks SET path = ?, path_key = ? WHERE track_uid = ?',
        <Object?>[
          newPath,
          musicTrackStoredPathKey(StoredPath.parse(newPath)),
          t.trackUid,
        ],
      );
    }
  }

  /// media_collections：cover_path（`<documents>/video_covers/collections/<id>.jpg`）。
  /// BUG-1211 合集自有封面，与 video_books.cover_path / galgames.cover_path 同型 ——
  /// 不改写 = 换过封面的合集在换数据根后全部退回「借成员封面」，用户看到封面自己变了。
  /// cover_source 是成员引用不是路径，绝不改写。
  static Future<void> _rebaseMediaCollections(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final MediaCollectionRow c in await db.getAllMediaCollections()) {
      final String? newCover = docs.rebaseStoredNullable(c.coverPath)?.encode();
      if (newCover == c.coverPath?.encode()) continue;
      await db.customStatement(
        'UPDATE media_collections SET cover_path = ? WHERE id = ?',
        <Object?>[newCover, c.id],
      );
    }
  }

  /// collection_scrape_meta：backdrop_path
  /// （`<documents>/video_covers/collections/<id>_backdrop.jpg`）。BUG-1310 合集横版
  /// 背景，与上面的 media_collections.cover_path 同目录同型 —— 不改写 = 换数据根后
  /// 详情页 hero 背景变死链，静默退回海报模糊垫底，用户看到背景「自己没了」。
  /// source / tags_json / infobox_json / detail_url 不是本机路径，绝不改写。
  static Future<void> _rebaseCollectionScrapeMeta(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final MediaCollectionRow c in await db.getAllMediaCollections()) {
      final CollectionScrapeMetaRow? meta = await db.getCollectionScrapeMeta(
        c.id,
      );
      if (meta == null) continue;
      final String? newBackdrop = docs
          .rebaseStoredNullable(meta.backdropPath)
          ?.encode();
      if (newBackdrop == meta.backdropPath?.encode()) continue;
      await db.customStatement(
        'UPDATE collection_scrape_meta SET backdrop_path = ? '
        'WHERE collection_id = ?',
        <Object?>[newBackdrop, c.id],
      );
    }
  }

  /// media_images：path（v68 附加图组：`<documents>/video_covers/collections/`
  /// 与 `<documents>/video_covers/images/` 两个目录族，与合集封面同型）。
  /// 不改写 = 换数据根后 hero 背景/logo、续播横卡全部变死链，静默退回海报模糊
  /// 垫底。kind / source_url 不是本机路径，绝不改写。
  static Future<void> _rebaseMediaImages(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final MediaImageRow row in await db.getAllMediaImages()) {
      final String newPath = docs.rebaseStored(row.path).encode();
      if (newPath == row.path.encode()) continue;
      await db.customStatement(
        'UPDATE media_images SET path = ? WHERE id = ?',
        <Object?>[newPath, row.id],
      );
    }
  }

  /// item_images：path（v161 单本书 / 字幕书 / 游戏附加图：
  /// `<documents>/video_covers/items/`，与 media_images 同目录族）。不改写 = 换
  /// 数据根后书架 / 游戏库系列色块的横版背景全部变死链、静默退回书封摆法。
  /// media_type / entry_key / kind / source_url 不是本机路径，绝不改写。
  static Future<void> _rebaseItemImages(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final ItemImageRow row in await db.getAllItemImages()) {
      final String newPath = docs.rebaseStored(row.path).encode();
      if (newPath == row.path.encode()) continue;
      await db.customStatement(
        'UPDATE item_images SET path = ? WHERE media_type = ? '
        'AND entry_key = ? AND kind = ? AND position = ?',
        <Object?>[newPath, row.mediaType, row.entryKey, row.kind, row.position],
      );
    }
  }

  /// video_metadata_extras：本地 NCOP/NCED 等附加视频的 thumbnail_path
  /// 直接复用 VideoBook.coverPath，必须与 video_books.cover_path 同步重挂。
  /// 在线项只有 remote_url / thumbnail_url，不参与本机路径改写。
  static Future<void> _rebaseVideoMetadataExtras(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT extra_key, thumbnail_path FROM video_metadata_extras '
          'WHERE thumbnail_path IS NOT NULL',
        )
        .get();
    for (final QueryRow row in rows) {
      final String key = row.read<String>('extra_key');
      final String? current = row.read<String?>('thumbnail_path');
      final String? rebased = docs.rebaseStoredTextNullable(current);
      if (rebased == current) continue;
      await db.customStatement(
        'UPDATE video_metadata_extras SET thumbnail_path = ? '
        'WHERE extra_key = ?',
        <Object?>[rebased, key],
      );
    }
  }

  /// video_download_jobs：observed_save_path（BUG-3542）。
  ///
  /// 后端坐标的保存根。内置引擎用默认下载根 `<documents>/anime_downloads/content`
  /// 时它是数据根内的本机路径：文件随根搬走、引擎 resume 也被改写（BUG-3541），
  /// 这列不改写就停在旧根——已完成任务不再刷新它，任务删除 / 打开位置的兜底与
  /// 持久化详情都会拿着一个不存在的目录。外接远端 qBittorrent 的远端坐标与用户
  /// 自选的外部下载根不在旧根下，[DocumentsPathRebaser] 按搬移作用域原样跳过。
  static Future<void> _rebaseVideoDownloadJobs(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT job_id, observed_save_path FROM video_download_jobs '
          'WHERE observed_save_path IS NOT NULL',
        )
        .get();
    for (final QueryRow row in rows) {
      final String current = row.read<String>('observed_save_path');
      final String rebased = docs.rebaseStoredText(current);
      if (rebased == current) continue;
      await db.customStatement(
        'UPDATE video_download_jobs SET observed_save_path = ? '
        'WHERE job_id = ?',
        <Object?>[rebased, row.read<String>('job_id')],
      );
    }
  }

  /// video_download_job_files：final_absolute_path（下载任务与库行的唯一纽带）。
  ///
  /// 默认下载根是 `<documents>/anime_downloads/content`，`anime_downloads` 在搬移
  /// 白名单里：文件随根搬走、`video_books.video_path` 也被改写，这列不改写就与库行
  /// 对不上（下载后补抓字幕、库侧删除反查任务全部失配）。用户自选的外部下载根不在
  /// 作用域内，[DocumentsPathRebaser] 天然跳过。
  static Future<void> _rebaseVideoDownloadJobFiles(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, final_absolute_path FROM video_download_job_files '
          'WHERE final_absolute_path IS NOT NULL',
        )
        .get();
    for (final QueryRow row in rows) {
      final String current = row.read<String>('final_absolute_path');
      final String rebased = docs.rebaseStoredText(current);
      if (rebased == current) continue;
      await db.customStatement(
        'UPDATE video_download_job_files SET final_absolute_path = ? '
        'WHERE id = ?',
        <Object?>[rebased, row.read<int>('id')],
      );
    }
  }

  /// video_download_job_subtitles：staged_path / final_path。两者都与视频同目录
  /// （sidecar），视频随数据根搬走时它们一起搬；作用域外的外部下载根原样保留。
  static Future<void> _rebaseVideoDownloadJobSubtitles(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT subtitle_id, staged_path, final_path '
          'FROM video_download_job_subtitles '
          'WHERE staged_path IS NOT NULL OR final_path IS NOT NULL',
        )
        .get();
    for (final QueryRow row in rows) {
      final String? staged = row.read<String?>('staged_path');
      final String? finalPath = row.read<String?>('final_path');
      final String? newStaged = docs.rebaseStoredTextNullable(staged);
      final String? newFinal = docs.rebaseStoredTextNullable(finalPath);
      if (newStaged == staged && newFinal == finalPath) continue;
      await db.customStatement(
        'UPDATE video_download_job_subtitles SET staged_path = ?, '
        'final_path = ? WHERE subtitle_id = ?',
        <Object?>[newStaged, newFinal, row.read<String>('subtitle_id')],
      );
    }
  }

  /// collection_relations：cover_path（关联条目封面的本地落盘位，
  /// `<documents>/video_covers/` 目录族，与合集封面同型；schema v66 /
  /// TODO-2484）。当前尚无写入方（封面下载归 UI 接力线程），本改写是
  /// 前置兜底 —— 列一旦开始落值，不改写 = 换数据根后相关作品卡封面死链。
  /// source / cover_url 不是本机路径，绝不改写。整表读：v162 起起点也可以是单视频
  /// （散装电影），按合集逐个取会漏掉这些行。
  static Future<void> _rebaseCollectionRelations(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final CollectionRelationRow r
        in await db.getAllCollectionRelations()) {
      final String? newCover = docs.rebaseStoredNullable(r.coverPath)?.encode();
      if (newCover == r.coverPath?.encode()) continue;
      await db.customStatement(
        'UPDATE collection_relations SET cover_path = ? WHERE id = ?',
        <Object?>[newCover, r.id],
      );
    }
  }

  /// media_items：image_url（本地书封面存 `file://<绝对路径>` URI）。BUG-1174 漏项 ——
  /// 不改写 = 书架/首页「最近」卡片封面全空白，直到该书被重新打开刷新。远端源的
  /// http(s) URL scheme 非 file，[DocumentsPathRebaser.rebaseFileUri] 原样返回。
  static Future<void> _rebaseMediaOpenHistory(
    FushiDatabase db,
    DocumentsPathRebaser docs,
  ) async {
    for (final MediaOpenHistoryRow m in await db.getAllMediaOpenHistory()) {
      // v80：imageUrl 在 snapshot JSON 里，逐行解码改写（行数被 trim 钉死）。
      Map<String, dynamic> snapshot;
      try {
        snapshot = jsonDecode(m.snapshotJson) as Map<String, dynamic>;
      } catch (_) {
        continue;
      }
      final Object? url = snapshot['imageUrl'];
      if (url is! String) continue;
      final String rebased = docs.rebaseFileUri(url);
      if (rebased == url) continue;
      snapshot['imageUrl'] = rebased;
      await db.customStatement(
        'UPDATE media_open_history SET snapshot_json = ? '
        'WHERE media_source = ? AND media_id = ?',
        <Object?>[jsonEncode(snapshot), m.mediaSource, m.mediaId],
      );
    }
  }

  /// preferences：按 [kPathRebasePrefs] 声明逐 key 改写（字体目录 / 本地发音库 /
  /// 游戏库 legacy JSON / 远端字幕 map / 下载根与历史）。
  ///
  /// 低层读口交库内形态（路径类键是逻辑路径文本），改写函数只认本机路径：先经
  /// [FushiDatabase.localPrefValue] 换成本机形态再改写，写回经 [FushiDatabase.setPref]
  /// （写入口自己换回库内形态）。
  static Future<void> _rebasePreferences(
    FushiDatabase db,
    DocumentsPathRebaser docs,
    String newSupportRoot,
  ) async {
    final Map<String, String> prefs = await db.getAllPrefs();
    for (final PathRebasePref spec in kPathRebasePrefs) {
      if (!spec.mustRebase) continue;
      final String? stored = prefs[spec.key];
      if (stored == null) continue;
      final String local = db.localPrefValue(spec.key, stored);
      final String rebased = rebaseMigratedPrefValue(
        spec.key,
        local,
        documents: docs,
        newSupportRoot: newSupportRoot,
      );
      if (rebased != local) await db.setPref(spec.key, rebased);
    }
  }

  /// profile_settings：每个 Profile 的 pref 快照副本。**必须覆盖所有 Profile**，用与
  /// [_rebasePreferences] 完全相同的改写函数。
  ///
  /// 为什么选「迁移时一起改」而不是「让路径 pref 不进快照」：后者会改掉 Profile 的既有
  /// 语义（字体目录、发音库配置现在确实是**每 Profile** 的），等于为了修迁移去动一个与
  /// 迁移无关的功能契约——爆炸半径大得多，且会破坏已按 Profile 分别配字体的用户。
  /// 迁移时一起改是纯增量、零语义变更。
  static Future<void> _rebaseProfileSettings(
    FushiDatabase db,
    DocumentsPathRebaser docs,
    String newSupportRoot,
  ) async {
    final List<QueryRow> rows = await db
        .customSelect(
          'SELECT id, key, value FROM profile_settings WHERE category = ?',
          variables: <Variable<Object>>[
            Variable<String>(ProfileKeys.categoryPref),
          ],
        )
        .get();
    for (final QueryRow row in rows) {
      final String key = row.read<String>('key');
      // 快照行是库内形态（与 preferences 同一编码）：换成本机形态改写、再换回去裸写。
      final String local = db.localPrefValue(key, row.read<String>('value'));
      final String rebased = rebaseMigratedPrefValue(
        key,
        local,
        documents: docs,
        newSupportRoot: newSupportRoot,
      );
      if (rebased == local) continue;
      await db.customStatement(
        'UPDATE profile_settings SET value = ? WHERE id = ?',
        <Object?>[db.storedPrefValue(key, rebased), row.read<int>('id')],
      );
    }
  }

  /// 内置 torrent 引擎的 fast-resume 目录 `<documents>/anime_downloads/resume`
  /// （[HostSubsystemArea.torrentFastResume] 在 app 上的落点，
  /// `AppModel.startDownloadCenter` 取的是同一个区域）。
  static String embeddedTorrentFastResumeDirectory(String documentsRoot) =>
      kAppHostAreas[HostSubsystemArea.torrentFastResume].pathUnder(
        documentsRoot,
      );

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
  /// 调用方必须保证引擎已经停下（`AppModel.releaseEmbeddedTorrentForDataRootMove`
  /// 先强制落一次 resume 再关 session）：否则引擎之后的落盘会把旧路径写回来。
  static Future<FastResumeRebase> rebaseEmbeddedTorrentFastResume({
    required String documentsRoot,
    required DocumentsPathRebaser docs,
  }) async {
    final Directory dir = Directory(
      embeddedTorrentFastResumeDirectory(documentsRoot),
    );
    if (!dir.existsSync()) return const FastResumeRebase._(<_FastResumeFile>[]);
    final List<_FastResumeFile> pending = <_FastResumeFile>[];
    for (final FileSystemEntity entity in dir.listSync(followLinks: false)) {
      if (entity is! File ||
          p.extension(entity.path) != kEmbeddedTorrentFastResumeExtension) {
        continue;
      }
      final Uint8List original = entity.readAsBytesSync();
      final Uint8List? rebased = rebaseFastResumeSavePath(
        original,
        docs.rebase,
      );
      if (rebased == null) continue;
      pending.add(_FastResumeFile(entity, original, rebased));
    }
    final List<_FastResumeFile> written = <_FastResumeFile>[];
    try {
      for (final _FastResumeFile file in pending) {
        _replaceFileBytes(file.file, file.rebased);
        written.add(file);
      }
    } catch (_) {
      await FastResumeRebase._(written).revert();
      rethrow;
    }
    return FastResumeRebase._(written);
  }

  /// 写临时文件再原子替换（同目录 rename），不留半截 resume。
  static void _replaceFileBytes(File file, Uint8List bytes) {
    final File temp = File('${file.path}.rebase-tmp');
    try {
      temp.writeAsBytesSync(bytes, flush: true);
      temp.renameSync(file.path);
    } catch (_) {
      if (temp.existsSync()) temp.deleteSync();
      rethrow;
    }
  }

  /// 仅供单测（BUG-1174 ③）：直接驱动 DB 路径改写，用来验证**幂等性**（同一改写连跑
  /// 两次，第二次必须是 no-op）。生产走 [migrate]，不经此入口。
  @visibleForTesting
  Future<void> rebaseDatabasePathsForTesting({
    required String dbDirectory,
    required String oldDocumentsRoot,
    required String newDocumentsRoot,
    required String newSupportRoot,
    required Set<String>? documentsScopeEntries,
  }) => _rebaseDatabasePaths(
    dbDirectory: dbDirectory,
    oldDocumentsRoot: oldDocumentsRoot,
    newDocumentsRoot: newDocumentsRoot,
    newSupportRoot: newSupportRoot,
    documentsScopeEntries: documentsScopeEntries,
  );

  /// rebase 一个「JSON 字符串数组」里每个绝对路径（如 audioPathsJson）。非 JSON 列表
  /// 原样返回（一个坏行不该中断整次迁移）。
  static String? _rebaseJsonStringList(
    String? json,
    DocumentsPathRebaser docs,
  ) {
    if (json == null) return null;
    return rebaseJsonStringListWith(json, docs);
  }

  /// rebase 视频 playlist JSON 里每个 `path`。结构同 backup_service 的同名逻辑。
  static String? _rebasePlaylistJson(
    String? playlistJson,
    DocumentsPathRebaser docs,
  ) {
    if (playlistJson == null || playlistJson.isEmpty) return playlistJson;
    try {
      final dynamic decoded = jsonDecode(playlistJson);
      if (decoded is! List) return playlistJson;
      bool changed = false;
      final List<dynamic> out = decoded.map<dynamic>((dynamic entry) {
        if (entry is! Map) return entry;
        final Map<String, dynamic> row = Map<String, dynamic>.from(entry);
        final Object? path = row['path'];
        if (path is! String) return row;
        final String rebased = docs.rebase(path);
        if (rebased != path) {
          row['path'] = rebased;
          changed = true;
        }
        return row;
      }).toList();
      return changed ? jsonEncode(out) : playlistJson;
    } catch (_) {
      return playlistJson;
    }
  }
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

  /// 本 plan 实际以 rename 搬进 dst 的顶层项基名。回滚只搬回这些项——merge 模式下 dst 里
  /// 还有先于迁移就存在的项（prefs），照 dst 列目录回滚会把它们一并搬进 src（= 把用户设置
  /// 挪进一个即将被删的目录）。跨盘 copy 分支不记：那条路径源未删、回滚整体跳过（见
  /// [deferredCopy]）。
  final List<String> movedTopLevelNames = <String>[];

  /// TODO-1226：只允许搬移的顶层项基名白名单；null = 全部可搬（Fushi 专属根整树
  /// 语义）。非 null（共享用户 `Documents`）⇒ 白名单外的顶层项（用户文件、shell
  /// junction）绝不触碰，回滚同样走合并式搬回。
  final Set<String>? includeTopLevelNames;

  /// 搬移时需留在源根顶层的文件基名（prefs 文件）。非空 ⇒ 走选择性搬移（非整目录
  /// rename），回滚也走合并式（dst 顶层项逐个搬回 src，不能整目录 rename 覆盖 src——src
  /// 里还留着 prefs）。
  final Set<String> excludeTopLevelNames;

  /// TODO-1324：本 plan 走了「跨盘 copy 且源延迟到提交后才删」的路径。为 true 时源仍在
  /// 旧根完好无损 → 回滚无需搬回（跳过 _rollbackMoves 的搬回逻辑），只清新根半成品。
  bool deferredCopy = false;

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

/// BUG-1174 ③：数据根迁移期的 documents 根路径改写器。**本质幂等**。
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
/// 一次 fast-resume 改写落盘的文件清单（BUG-3541），供后续步骤失败时写回原字节。
class FastResumeRebase {
  const FastResumeRebase._(this._files);

  final List<_FastResumeFile> _files;

  /// 本次真正改写了的 resume 文件数。
  int get rewrittenCount => _files.length;

  /// 把改写过的文件写回原字节（尽力而为：单个文件写不回不影响其它，记日志）。
  Future<void> revert() async {
    for (final _FastResumeFile file in _files) {
      try {
        DataRootMigrator._replaceFileBytes(file.file, file.original);
      } catch (e) {
        debugPrint('DataRootMigrator: fast-resume 回滚失败 ${file.file.path}: $e');
      }
    }
  }
}

class _FastResumeFile {
  const _FastResumeFile(this.file, this.original, this.rebased);

  final File file;
  final Uint8List original;
  final Uint8List rebased;
}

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

  /// [path] 是否落在本次改写的作用域内。分隔符归一与边界判据与
  /// `backup_service.dart` 的 `rebasePath` 逐字节一致（`/a/books_extra` 不算在
  /// `/a/books` 下）。首段比较**大小写不敏感**——`p.canonicalize` 在 Windows 上转小写，
  /// 原样比对会让 `hibikiExport` 漏网（它会被搬走、路径却不改 = 数据分家）。在 Linux 上
  /// 大小写不敏感只会更宽松几个名字，而那些名字下本来就没有别人写的 DB 路径。
  bool isInScope(String path) {
    final String root = _stripTrailingSeparator(oldRoot.replaceAll('\\', '/'));
    final String normalized = path.replaceAll('\\', '/');
    if (normalized == root) return true;
    if (!normalized.startsWith('$root/')) return false;
    final Set<String>? scope = scopeTopLevelNames;
    if (scope == null) return true;
    final String first = normalized
        .substring(root.length + 1)
        .split('/')
        .first
        .toLowerCase();
    return scope.any((String owned) => owned.toLowerCase() == first);
  }

  /// 作用域内 → rebase 到新根；作用域外（用户外部路径 / 已改写过的路径）→ 原样返回。
  String rebase(String path) =>
      isInScope(path) ? rebasePath(path, oldRoot, newRoot) : path;

  String? rebaseNullable(String? path) => path == null ? null : rebase(path);

  /// 库里的路径值（[StoredPath]）按本机形态判作用域、改写，再换回库内形态。受管根下的
  /// 值（`fushi-root://`）解析出的是**当前**根位置，不在旧根作用域里，原样返回——它们随根
  /// 表搬家，不必逐行改写；改写的只有落在旧根下的外部路径（`fushi-ext:`）。裸 SQL 写回
  /// 用 `.encode()`，与库内文本逐字节一致。
  StoredPath rebaseStored(StoredPath stored) {
    final String local = rootRegistry.readPath(stored);
    final String rebased = rebase(local);
    return rebased == local ? stored : rootRegistry.toStored(rebased);
  }

  StoredPath? rebaseStoredNullable(StoredPath? stored) =>
      stored == null ? null : rebaseStored(stored);

  /// 裸 SQL 读出的路径列库内文本（`StoredPath.encode()` 的形态）的 [rebaseStored]，
  /// 返回同一形态的文本。不能对库内文本直接做前缀替换：外部路径前面带着 `fushi-ext:`，
  /// 受管根下的值根本不是绝对路径。
  String rebaseStoredText(String stored) =>
      rebaseStored(StoredPath.parse(stored)).encode();

  String? rebaseStoredTextNullable(String? stored) =>
      stored == null ? null : rebaseStoredText(stored);

  /// 改写 `file://<绝对路径>` URI（`media_items.image_url`）。必须先解码成文件路径再
  /// 改写、再重新编码：对 URI 字符串直接做前缀替换，分隔符与百分号编码都不对。
  /// 非 `file:` scheme（远端源的 http(s) 封面）原样返回。
  String rebaseFileUri(String value) {
    final Uri? uri = Uri.tryParse(value);
    if (uri == null || uri.scheme != 'file') return value;
    final String filePath;
    try {
      filePath = uri.toFilePath();
    } catch (_) {
      return value; // 畸形 file URI：不猜、不动。
    }
    final String rebased = rebase(filePath);
    if (rebased == filePath) return value;
    return Uri.file(rebased).toString();
  }
}

/// 改写一个 `subtitleSource` 四态编码值（`video_books.subtitle_source` /
/// `secondary_subtitle_source` 列，以及 `video_remote_subtitle` pref map 的 value）。
///
/// 只有「外挂绝对路径」态参与改写；`embedded:<n>` 与 `off:` 两个哨兵**显式**判掉。
/// 它们本来也不以旧根开头（作用域谓词天然跳过），但那是巧合——显式判掉才是契约。
String? rebaseSubtitleSource(String? stored, DocumentsPathRebaser docs) {
  if (stored == null || stored.isEmpty) return stored;
  if (SubtitleSource.isOff(stored)) return stored;
  if (SubtitleSource.isEmbeddedPersisted(stored)) return stored;
  return docs.rebase(stored);
}

/// 改写一个「JSON 字符串数组」里每个绝对路径。非 JSON 列表原样返回（一个坏值不该中断
/// 整次迁移）。
String rebaseJsonStringListWith(String json, DocumentsPathRebaser docs) {
  try {
    final dynamic decoded = jsonDecode(json);
    if (decoded is! List) return json;
    return jsonEncode(decoded.whereType<String>().map(docs.rebase).toList());
  } catch (_) {
    return json;
  }
}

/// 改写一个 `{key: subtitleSource 四态编码}` JSON map（`video_remote_subtitle`）。
String rebaseSubtitleSourceMapJson(String json, DocumentsPathRebaser docs) {
  try {
    final dynamic decoded = jsonDecode(json);
    if (decoded is! Map) return json;
    return jsonEncode(
      decoded.map<String, String>(
        (dynamic k, dynamic v) => MapEntry<String, String>(
          k.toString(),
          rebaseSubtitleSource(v.toString(), docs)!,
        ),
      ),
    );
  } catch (_) {
    return json;
  }
}

/// 改写一个 `{key: [绝对路径...]}` JSON map（`video_remote_subtitle_files`）里每个
/// 路径。非 map / 非列表的 value 原样保留；整体不是 JSON map 时原样返回（一个坏值不该
/// 中断整次迁移）。
String rebaseStringListMapJson(String json, DocumentsPathRebaser docs) {
  try {
    final dynamic decoded = jsonDecode(json);
    if (decoded is! Map) return json;
    return jsonEncode(
      decoded.map<String, dynamic>(
        (dynamic k, dynamic v) => MapEntry<String, dynamic>(
          k.toString(),
          v is List
              ? <dynamic>[
                  for (final dynamic e in v) e is String ? docs.rebase(e) : e,
                ]
              : v,
        ),
      ),
    );
  } catch (_) {
    return json;
  }
}

/// 改写 v55 legacy `galgame_library` JSON 里每条的 `coverPath`。
/// 同条目的 `exePath` / `workdir` 是用户外部安装位置，**绝不**改写。
String rebaseLegacyGalgameLibraryJson(String json, DocumentsPathRebaser docs) {
  try {
    final dynamic decoded = jsonDecode(json);
    if (decoded is! List) return json;
    bool changed = false;
    final List<dynamic> out = decoded.map<dynamic>((dynamic entry) {
      if (entry is! Map) return entry;
      final Map<String, dynamic> row = Map<String, dynamic>.from(entry);
      final Object? cover = row['coverPath'];
      if (cover is! String) return row;
      final String rebased = docs.rebase(cover);
      if (rebased != cover) {
        row['coverPath'] = rebased;
        changed = true;
      }
      return row;
    }).toList();
    return changed ? jsonEncode(out) : json;
  } catch (_) {
    return json;
  }
}

/// BUG-1174 ②：给定 (pref key, 原始值) 返回改写后的值。**纯函数**。
///
/// `preferences` 与 `profile_settings` 两条路都必须调它。历史教训：把改写逻辑抄两份
/// （备份恢复侧与迁移侧）迟早漂开，`srt_books` 四列与 `video_books.cover_path` 就是这么
/// 漂开的。这里只留一份。
///
/// 未登记（[pathRebasePrefFor] 返回 null）或登记为不改写的 key 一律原样返回——
/// `profile_settings` 里躺着**全部**非排除 pref，绝不能对不认识的 key 乱动。
String rebaseMigratedPrefValue(
  String key,
  String value, {
  required DocumentsPathRebaser documents,
  required String newSupportRoot,
}) {
  final PathRebasePref? spec = pathRebasePrefFor(key);
  if (spec == null || !spec.mustRebase) return value;
  switch (spec.shape) {
    // 字体 JSON 复用 backup_service 的遍历器，但**必须注入作用域改写器**：那两个函数
    // 默认走裸 rebasePath（startsWith 判据），新根落在旧根内部时会把已改写过的 path 再
    // 改一遍 → `.../Fushi/data/Fushi/data/custom_fonts/a.ttf`。这是本次被幂等测试
    // **真实抓到**的旁路（BUG-1174 ③）。备份恢复侧不传 rewritePath，行为逐字节不变。
    case PathValueShape.fontCatalogJson:
      return rebaseFontCatalogJson(
        value,
        documents.oldRoot,
        documents.newRoot,
        rewritePath: documents.rebase,
      );
    case PathValueShape.fontListJson:
      return rebaseFontListJson(
        value,
        documents.oldRoot,
        documents.newRoot,
        rewritePath: documents.rebase,
      );
    case PathValueShape.localAudioDbsJson:
      return normalizeLocalAudioDbsJson(value, newSupportRoot);
    case PathValueShape.audioSourceConfigsJson:
      return normalizeAudioSourceConfigsJson(value, newSupportRoot);
    case PathValueShape.legacyGalgameLibraryJson:
      return _withPrefTag(
        value,
        (String body) => rebaseLegacyGalgameLibraryJson(body, documents),
      );
    case PathValueShape.subtitleSourceMapJson:
      return _withPrefTag(
        value,
        (String body) => rebaseSubtitleSourceMapJson(body, documents),
      );
    case PathValueShape.jsonStringList:
      return _withPrefTag(
        value,
        (String body) => rebaseJsonStringListWith(body, documents),
      );
    case PathValueShape.stringListMapJson:
      return _withPrefTag(
        value,
        (String body) => rebaseStringListMapJson(body, documents),
      );
    case PathValueShape.bare:
      // support 根下的旧单库路径按**文件名**重挂（与 local_audio_dbs 同款、天然幂等）；
      // documents 根下的裸路径走作用域改写器。
      return _withPrefTag(
        value,
        (String body) => spec.kind == PathRebaseKind.supportRooted
            ? LocalAudioManager.resolveInternalPath(body, newSupportRoot)
            : documents.rebase(body),
      );
    case PathValueShape.none:
      return value;
  }
}

/// 剥掉 PrefCodec tag（`s:` / `j:`）改写 body 再贴回去。低层 `db.setPref` 写的裸值
/// tag 为空，[joinPrefTag] 原样返回，两种写法都安全。空值直接返回（空串 = 未设置）。
String _withPrefTag(String raw, String Function(String body) rewrite) {
  if (raw.isEmpty) return raw;
  final ({String tag, String body}) split = splitPrefTag(raw);
  if (split.body.isEmpty) return raw;
  return joinPrefTag(split.tag, rewrite(split.body));
}
