import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, immutable, kDebugMode, visibleForTesting;
import 'package:fushi_platform/fushi_channels.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:fushi/src/media/import/external_storage_access.dart';
import 'package:fushi/src/platform/file_picker_failure_notice.dart';
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:path/path.dart' as p;
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 真应用集成测试的目录选择结果注入；release 构建恒忽略。
@visibleForTesting
String? debugRealDirectoryPathOverride;

/// 集成测试是否注入了目录选择结果（release 构建恒 false）。给要绕开平台专用选择器
/// （如 iOS 来源书签选择器，BUG-3697）、改走 [pickRealDirectoryPath] 吃注入值的调用方用。
bool get isRealDirectoryPathOverridden =>
    kDebugMode && debugRealDirectoryPathOverride != null;

/// [pickRealDirectoryPath] 交回的目录能不能被 `dart:io` **原地、反复**列出：桌面 /
/// 安卓（全文件访问 + 真实路径）能；iOS 交回的是没激活的安全作用域路径，列目录直接
/// 被拒（BUG-2786），只能走 [pickImportDirectory] 当场整卷拷贝。给「记住一个外部目录、
/// 之后反复去里面找文件」的入口判断该不该露出来（视频字幕文件夹，反馈 0PZAhFd1RO）。
bool get canRelistPickedDirectoryInPlace =>
    defaultTargetPlatform != TargetPlatform.iOS ||
    isRealDirectoryPathOverridden;

/// 「选一个文件夹并返回它的**真实文件系统绝对路径**」的统一入口。
///
/// 为什么不直接到处调 `FilePicker.getDirectoryPath()`：在安卓上 file_picker 的
/// `getDirectoryPath()` 返回的是 tree content URI 解析出的字符串，对受保护目录还
/// 会退化成 `/` 或不可用路径。下游 `listVideoFilesInDirectory` / sidecar 扫描 /
/// 封面 / 制卡 / 播放全是 `dart:io` 真实路径语义，content URI 串喂进去恒空
/// （TODO-949 的根因）。
///
/// 安卓改为：先确保 `MANAGE_EXTERNAL_STORAGE`（全文件访问）→ 调**系统原生 SAF**
/// 目录选择器（`ACTION_OPEN_DOCUMENT_TREE`，原生 handler 见 MainActivity 的
/// `pickRealDirectory`）→ 原生用 `DocumentsContract` 把 tree URI 解析回真实绝对
/// 路径。app 持全文件访问，`dart:io` 可直接读该真实路径，下游全部不变。
/// **桌面维持 `getDirectoryPath()`**（本就返回真实路径）。
///
/// 🔴 **iOS 上这里交回的路径 `dart:io` 读不了**（BUG-2786）：file_picker 的
/// `getDirectoryPath()` 返回沙盒外的安全作用域路径，却从不调
/// `startAccessingSecurityScopedResource()`，列目录直接被拒。要**读目录内容**
/// 的导入入口一律改走 [pickImportDirectory]（iOS 在访问窗口内整卷拷进 app 容器）。
///
/// 只有 externalstorage provider（设备存储/SD 卡）能映射出真实路径；云盘/虚拟
/// provider 无真实路径 → 原生返回 null → 这里取消（与旧自绘浏览器同样不可达，无退化）。
///
/// [dialogTitle] 只对桌面 / iOS 的 `getDirectoryPath()` 生效（SAF 不接受标题）。
/// [initialDirectory] 桌面 / iOS 原样透传；安卓交给原生换成 `EXTRA_INITIAL_URI`
/// ——不在共享存储下（或为 null）时原生退回内部存储根目录。安卓**必须**给选择器
/// 一个起点：裸 `ACTION_OPEN_DOCUMENT_TREE` 在部分 ROM 上停在「最近」，目录模式下
/// 那里空无一物、也没有「使用此文件夹」按钮，用户一个目录都选不了（BUG-2646）。
Future<String?> pickRealDirectoryPath({
  required BuildContext context,
  required ExternalStorageAccess appModel,
  String? dialogTitle,
  String? initialDirectory,
}) async {
  if (kDebugMode && debugRealDirectoryPathOverride != null) {
    return debugRealDirectoryPathOverride;
  }
  // 桌面（Windows/macOS/Linux）：`getDirectoryPath()` 已返回真实路径。
  // iOS 也走这里，但交回的是读不了的安全作用域路径——见函数注释与 [pickImportDirectory]。
  if (defaultTargetPlatform != TargetPlatform.android) {
    return FilePicker.platform.getDirectoryPath(
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
    );
  }

  // 安卓：先确保 MANAGE_EXTERNAL_STORAGE（全文件访问）已授权——下游 dart:io 读盘需要。
  await appModel.requestExternalStoragePermissions();
  final bool granted = await appModel.hasExternalStoragePermission();
  if (!granted) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        FushiSnackBar(content: Text(t.folder_picker_permission_required)),
      );
    }
    return null;
  }

  // 原生 SAF 目录选择器 → 原生把 tree URI 解析成真实绝对路径（不复制）。
  return _pickRealPathViaSaf('pickRealDirectory', <String, Object?>{
    'initialDirectory': initialDirectory,
  });
}

/// 一次「为导入而选目录」的结果（BUG-2786）。
///
/// [path] 是**要读的那棵树的根**——调用方只能用它，不许自己拼：Android / 桌面是用户
/// 原始位置的真实路径；iOS 是拷进 app 容器后的 `<暂存根>/<文件夹名>`（保留卷名，
/// 标题派生照旧取目录名）。
///
/// [stagingRoot] 非 null = 这是一份**暂存拷贝**，导入结束（成功或失败）后调用方必须
/// 用 [discardStaging] 删掉；null = 原位路径，不许删。
@immutable
class PickedImportDirectory {
  const PickedImportDirectory({required this.path, this.stagingRoot});

  /// 要导入的目录树根（绝对路径，`dart:io` 可直接读）。
  final String path;

  /// 暂存拷贝的根；null = [path] 是用户原位目录。
  final Directory? stagingRoot;

  /// 删掉暂存拷贝（原位目录时什么都不做）。
  ///
  /// 删除失败只记诊断不抛：暂存在系统临时目录下，系统会回收；把一次已经成功的导入
  /// 因为清理失败报成失败才是错的。
  Future<void> discardStaging() async {
    final Directory? root = stagingRoot;
    if (root == null) return;
    try {
      if (await root.exists()) await root.delete(recursive: true);
    } on FileSystemException catch (e) {
      debugPrint('[fushi-import] staging cleanup failed: ${root.path}: $e');
    }
  }
}

/// iOS 目录导入的整卷拷贝失败（原生报错 / 原生半边缺失）。
///
/// 与「用户取消」必须区分（同 BUG-446 的纪律）：取消静默返回 null，这个要让用户看见。
class DirectoryImportCopyException implements Exception {
  const DirectoryImportCopyException(this.message);

  /// 原生侧给出的原因（诊断用）。
  final String message;

  @override
  String toString() => 'DirectoryImportCopyException($message)';
}

/// 暂存根所在的子目录名（在 app 临时目录下）。
final String kImportStagingDirName =
    AppStorageArea.importStagingTemp.relativePath;

/// 「选一个目录来**导入**（读内容）」的统一入口（BUG-2786）。
///
/// 与 [pickRealDirectoryPath] 的区别只在 iOS：那边交回的沙盒外路径 `dart:io` 读不了，
/// 这里改调原生 `pickAndCopyDirectory`（`ios/Runner/FushiDirectoryImport.swift`）——
/// 在安全作用域访问窗口内把整个文件夹拷到 `<临时目录>/import_staging/<stagingName>/`，
/// 交回拷贝后的根。`.mokuro` + 同级页图文件夹因此能一起过来。
///
/// 其它平台原样委托 [pickRealDirectoryPath]（`stagingRoot` 为 null）；集成测试的
/// [debugRealDirectoryPathOverride] 在任何平台都优先生效（同样不产生暂存）。
///
/// 返回 null = 用户取消；拷贝失败抛 [DirectoryImportCopyException]。
/// [stagingName] 每个导入入口一个固定名（如 `manga`）：同一入口的上一次残留在下次
/// 选择时由原生先删后建，不会越积越多。
Future<PickedImportDirectory?> pickImportDirectory({
  required BuildContext context,
  required ExternalStorageAccess appModel,
  required String stagingName,
  String? dialogTitle,
  String? initialDirectory,
}) async {
  if (defaultTargetPlatform != TargetPlatform.iOS ||
      (kDebugMode && debugRealDirectoryPathOverride != null)) {
    final String? path = await pickRealDirectoryPath(
      context: context,
      appModel: appModel,
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
    );
    return path == null ? null : PickedImportDirectory(path: path);
  }

  final Directory tempRoot = await AppPaths.tempRootDirectory();
  final Directory staging = Directory(
    p.join(
      AppStorageArea.importStagingTemp.pathUnder(tempRoot.path),
      stagingName,
    ),
  );
  final String? copiedRoot;
  try {
    copiedRoot = await FushiChannels.saf.invokeMethod<String>(
      'pickAndCopyDirectory',
      <String, Object?>{'destPath': staging.path},
    );
  } on PlatformException catch (e) {
    throw DirectoryImportCopyException('${e.code}: ${e.message ?? ''}');
  } on MissingPluginException catch (e) {
    // 原生半边没注册 = 这条功能在本构建里不存在，不是用户取消。
    throw DirectoryImportCopyException('$e');
  }
  if (copiedRoot == null) return null;
  return PickedImportDirectory(path: copiedRoot, stagingRoot: staging);
}

/// 「选一个**文件**并返回它的真实文件系统绝对路径」的统一入口（board 1112）。
///
/// 与 [pickRealDirectoryPath] 同源同哲学，只是叶子是文件而非目录：安卓上
/// `FilePicker.pickFiles()` 会把选中文件**复制一份到 app cache** 再返回缓存路径
/// ——手机存储/IO 差时白拷一份大视频，且清缓存后该路径失效、videoPath 引用悬空。
/// 视频导入本就只存绝对路径不复制（见 video_import_dialog），这个缓存副本是唯一
/// 残留的「变相复制」。
///
/// 授予 `MANAGE_EXTERNAL_STORAGE`（全文件访问）后，`dart:io` 可全盘读真实路径，
/// 于是安卓改为：先确保权限 → 调**系统原生 SAF** 文件选择器
/// （`ACTION_OPEN_DOCUMENT`，原生 handler 见 MainActivity 的 `pickRealFile`）→
/// 原生把 document URI 解析回真实绝对路径；无法解析的 provider 则复制到缓存。
/// 需要长期持有文件的调用方必须用 [pickRealFilePathDetailed] 检查出处，缓存要复制
/// 进应用持久存储；本入口只丢弃出处，不承诺返回路径可长期引用。
///
/// **降级逃生口**：安卓未授予全文件访问时，回退到 `FilePicker.pickFiles()`（仍复制到
/// cache，但功能可用）——不硬性要求授权。**桌面维持 `pickFiles()`**（本就返回真实
/// 路径、不复制）。**iOS 也走 `pickFiles()`，但那是 import 模式**：选中的文件被挪进
/// `NSTemporaryDirectory()`，只有这一个文件、没有同级兄弟（BUG-2786），出处如实标
/// `isRealPath: false`。
///
/// [allowedExtensions] 为不带点的小写扩展名集（如 `{'srt','ass'}`）；null = 不过滤
/// （任意文件，用于视频）。原生 SAF 选到的文件若带过滤集，则按扩展名在 Dart 端校验。
Future<String?> pickRealFilePath({
  required BuildContext context,
  required ExternalStorageAccess appModel,
  Set<String>? allowedExtensions,
}) async {
  try {
    final PickedFilePath? picked = await pickRealFilePathDetailed(
      context: context,
      appModel: appModel,
      allowedExtensions: allowedExtensions,
    );
    return picked?.path;
  } on PickedFileWithoutPathException {
    // 本入口的既有契约是「拿不到就返回 null」，既有调用方并不 catch。
    // 想区分「取消」与「选了但没 path」的调用方改用 [pickRealFilePathDetailed]。
    return null;
  }
}

/// 平台交回了条目、却没有一条带可用路径（部分平台只回 bytes 不回 path）。
///
/// 与「用户取消」必须区分（BUG-446）：取消是静默返回，这个是**失败**，调用方要记
/// 诊断并给用户可见反馈。压成同一个 null 就等于把一类失败伪装成一次取消。
class PickedFileWithoutPathException implements Exception {
  const PickedFileWithoutPathException({required this.count});

  /// 平台交回的条目数（用于诊断日志）。
  final int count;

  @override
  String toString() => 'PickedFileWithoutPathException(count: $count)';
}

/// 一次文件选择的结果：路径 **+ 这条路径是不是用户原始位置的真实路径**。
///
/// 为什么需要它（BUG-1667）：「选到的文件能不能长期引用」此前是调用点**按平台猜**的
/// ——本地音频库导入的「引用原文件不复制」开关直接写死 `isDesktopPlatform`，理由是
/// 「移动端 file_picker 给的是会被系统清掉的缓存临时副本」。可 [pickRealFilePath]
/// 落地后，安卓拿到全文件访问就走 SAF 解析真实路径、根本不产生副本，那条平台前提
/// 就不成立了。**平台不是判据，路径的出处才是**：把出处随路径一起返回，调用方按
/// 事实决策，「安卓一律不能引用」这个特例随之消失。
@immutable
class PickedFilePath {
  const PickedFilePath({required this.path, required this.isRealPath});

  /// 选中文件的绝对路径。
  final String path;

  /// true = 用户原始位置的真实路径，可被长期引用（桌面的 `pickFiles()`、
  /// 安卓 SAF 成功解析到原始位置）。全文件访问权限不保证 provider 能解析真实路径。
  ///
  /// false = 平台复制出来的**临时副本**：安卓 SAF / file_picker 的 app cache
  /// （SAF 用 `getCacheDir()/saf_pick/`，file_picker 用 `getCacheDir()/file_picker/`），
  /// 以及 iOS file_picker 的 import 模式（文件被挪进 `NSTemporaryDirectory()`，
  /// 只有被选中的那一个文件，同级兄弟不跟过来——BUG-2786）。
  /// 清缓存即失效，**只能立刻复制消费，不能作为长期引用落库**。
  final bool isRealPath;
}

/// [pickRealFilePath] 的带出处版本：除路径外还告诉调用方这条路径能不能长期引用。
/// 平台分流、权限处理、降级逃生口与 [pickRealFilePath] 完全一致（后者现在只是丢掉
/// 出处的薄封装），差别只在返回类型。
Future<PickedFilePath?> pickRealFilePathDetailed({
  required BuildContext context,
  required ExternalStorageAccess appModel,
  Set<String>? allowedExtensions,
}) async {
  // 桌面（Windows/macOS/Linux）：`pickFiles()` 返回真实路径、不复制。
  // iOS：file_picker 用 import 模式，交回的是 `NSTemporaryDirectory()` 里的临时副本
  // （BUG-2786），出处必须如实标 false。
  if (defaultTargetPlatform != TargetPlatform.android) {
    return _detailedFallback(
      context: context,
      allowedExtensions: allowedExtensions,
      isRealPath: defaultTargetPlatform != TargetPlatform.iOS,
    );
  }

  // 安卓：先尝试确保 MANAGE_EXTERNAL_STORAGE（全文件访问）已授权。
  await appModel.requestExternalStoragePermissions();
  final bool granted = await appModel.hasExternalStoragePermission();
  if (!granted) {
    // 降级逃生口：无全文件访问权限时回退 file_picker（仍复制到 cache 但可用）。
    // 这条路径是 cache 临时副本，出处必须如实标 false——调用方据此禁掉引用。
    if (!context.mounted) return null;
    return _detailedFallback(
      context: context,
      allowedExtensions: allowedExtensions,
      isRealPath: false,
    );
  }

  // 原生同时返回路径与出处；权限只控制能否尝试解析，不能证明没有发生缓存复制。
  final PickedFilePath? picked = await _pickFileViaSaf();
  if (picked == null) return null;
  if (allowedExtensions == null || allowedExtensions.isEmpty) {
    return picked;
  }
  // 带扩展名过滤：原生 SAF 不做扩展名限制，在 Dart 端按集合校验并提示。
  final List<String> accepted = _filterPickedFilesByExtension(
    context: context.mounted ? context : null,
    paths: <String>[picked.path],
    allowedExtensions: _normalizeExtensions(allowedExtensions),
  );
  return accepted.isEmpty ? null : picked;
}

/// [pickRealFilePathDetailed] 的 file_picker 回退分支（桌面 / iOS，以及安卓未授予
/// 全文件访问时的逃生口）：把「取消」「选了但平台没给 path」「扩展名全被过滤」三种
/// 空结果区分开，只有第二种是失败（抛 [PickedFileWithoutPathException]）。
Future<PickedFilePath?> _detailedFallback({
  required BuildContext context,
  required bool isRealPath,
  Set<String>? allowedExtensions,
}) async {
  final _RawPickResult raw = await _fallbackPickRaw(
    context: context,
    allowMultiple: false,
    allowedExtensions: allowedExtensions,
  );
  if (raw.rawCount == 0) return null; // 用户取消：静默。
  if (raw.paths.isEmpty) {
    // 平台交回了条目却没有可用 path = 失败，必须可见（BUG-446）。
    if (raw.missingPathCount > 0) {
      throw PickedFileWithoutPathException(count: raw.rawCount);
    }
    return null; // 扩展名全被过滤掉：过滤处已弹提示，这里静默。
  }
  return PickedFilePath(path: raw.paths.first, isRealPath: isRealPath);
}

/// 调原生 SAF 选择器并返回真实绝对路径；null = 用户取消，或云盘/虚拟 provider
/// 无法映射真实路径。仅用于目录；文件走带出处的 [_pickFileViaSaf]。
///
/// 通道出错不是取消：经 [reportFilePickerFailure] 记日志并提示用户后按「没选到」
/// 返回 null（BUG-6284；与 [FilePickerFailureNotice] 同一个上报口）。
Future<String?> _pickRealPathViaSaf(
  String method, [
  Map<String, Object?>? arguments,
]) async {
  try {
    return await FushiChannels.saf.invokeMethod<String>(method, arguments);
  } on PlatformException catch (error, stack) {
    reportFilePickerFailure('SAF.$method', error, stack);
    return null;
  } on MissingPluginException catch (error, stack) {
    reportFilePickerFailure('SAF.$method', error, stack);
    return null;
  }
}

/// BUG-2265：文件 channel 必须显式交回出处。未知/缺失出处不能默认为可引用，
/// 也不能按路径里是否出现 cache 猜测；契约损坏按「选了但无可用路径」报告失败。
Future<PickedFilePath?> _pickFileViaSaf() async {
  final Object? result;
  try {
    result = await FushiChannels.saf.invokeMethod<Object?>('pickRealFile');
  } on PlatformException catch (error, stack) {
    // 通道出错不是取消（BUG-6284），同 [_pickRealPathViaSaf]。
    reportFilePickerFailure('SAF.pickRealFile', error, stack);
    return null;
  } on MissingPluginException catch (error, stack) {
    reportFilePickerFailure('SAF.pickRealFile', error, stack);
    return null;
  }
  if (result == null) return null;
  if (result is! Map<Object?, Object?> ||
      result['path'] is! String ||
      (result['path'] as String).trim().isEmpty ||
      result['isRealPath'] is! bool) {
    throw const PickedFileWithoutPathException(count: 1);
  }
  return PickedFilePath(
    path: result['path'] as String,
    isRealPath: result['isRealPath'] as bool,
  );
}

/// 「选一个文件、走系统文件选择器（安卓 SAF / iOS Files / 桌面原生），返回其路径」。
///
/// 与 [pickRealFilePath] 的分工：[pickRealFilePath] 面向**以绝对路径长期引用、导入时
/// 不复制**的文件（视频——SAF 复制到 cache 的路径清缓存即悬空，故安卓改真实路径）。
/// 而字幕 / 对齐文件（smil/srt/lrc/vtt/ass/json…）在导入时即被解析成 cues / 生成
/// EPUB / 跑 matcher **当场消费**，SAF 复制到 cache 的临时副本读完即弃，不存在悬空问题。
/// 因此这类文件维持系统文件选择器：用户熟悉，且能触达 Downloads / 云盘 / 最近文件等
/// 位置（board 1360——用户报「导入选字幕文件的选择器变了」）。
///
/// 安卓不需要 `MANAGE_EXTERNAL_STORAGE`（SAF 自带授权）；桌面返回真实路径，iOS 返回
/// 临时副本——当场消费的语义下两者都够用。
/// [allowedExtensions] 为不带点的小写扩展名集；iOS 的 `.srt` 等 UTI 解析问题由
/// [_fallbackPickFile] 内部统一处理（先 `FileType.any` 打开 Files，再按扩展名校验）。
Future<String?> pickSystemFilePath({
  required BuildContext context,
  Set<String>? allowedExtensions,
}) => _fallbackPickFile(context: context, allowedExtensions: allowedExtensions);

/// [pickSystemFilePath] 的带出处版本：选择器与交互完全相同（board 1360 的系统选择器），
/// 只是把「这条路径是不是用户原始位置」随路径一起交回（判据同
/// [pickRealFilePathDetailed] 的 file_picker 分支：桌面交回原路径；安卓 file_picker 交回
/// app cache 副本，iOS 交回 import 模式的临时副本，同级兄弟都不在）。
///
/// 给「当场消费，但还想顺带记住它所在目录」的调用方用（视频字幕文件夹记忆，反馈
/// 0PZAhFd1RO）：副本所在的缓存目录不是用户的文件夹，不能记。
Future<PickedFilePath?> pickSystemFilePathDetailed({
  required BuildContext context,
  Set<String>? allowedExtensions,
}) async {
  final String? path = await _fallbackPickFile(
    context: context,
    allowedExtensions: allowedExtensions,
  );
  if (path == null) return null;
  return PickedFilePath(
    path: path,
    isRealPath:
        defaultTargetPlatform != TargetPlatform.android &&
        defaultTargetPlatform != TargetPlatform.iOS,
  );
}

/// [pickSystemFilePath] 的多选版：同为「当场消费」语义（选中即读进 app 存储 / 经
/// FFI 导入，与原路径脱钩），因此不申请全文件访问、不走 SAF 真实路径解析——与
/// [pickRealFilePaths] 的分工同 [pickSystemFilePath] vs [pickRealFilePath]。
///
/// 返回列表恒可增长（BUG-1574 纪律，见 [pickRealFilePaths]）。
Future<List<String>> pickSystemFilePaths({
  required BuildContext context,
  Set<String>? allowedExtensions,
}) => _fallbackPickFiles(
  context: context,
  allowedExtensions: allowedExtensions,
  allowMultiple: true,
);

/// 平台安全的「按扩展名选文件」，语义等同
/// `FilePicker.platform.pickFiles(type: FileType.custom, allowedExtensions: …)`，
/// 差别只在**移动端不把扩展名过滤交给平台**（见 [_platformDropsUnknownExtensions]）。
///
/// 什么时候用它、什么时候用 [pickSystemFilePath]：只要路径就用后者（更薄）；需要
/// 平台交回的其它字段（`withData: true` 的 bytes、多选的 `files` 列表）才用这个。
///
/// 返回的 [FilePickerResult] 原样保留平台交回的内容，只是 `files` 已按扩展名过滤；
/// 选中的文件全部不合格时返回 null（并已就地提示），与「用户取消」一样是空结果，
/// 调用方无需区分——需要区分的调用方走 [pickRealFilePathDetailed]。
Future<FilePickerResult?> pickFilesByExtensions({
  required BuildContext? context,
  Iterable<String>? allowedExtensions,
  bool allowMultiple = false,
  bool withData = false,
  String? dialogTitle,
  String? initialDirectory,
}) async {
  final Set<String> extensions = _normalizeExtensions(allowedExtensions);
  final bool filterAfterPick =
      _platformDropsUnknownExtensions && extensions.isNotEmpty;
  final bool nativeFilter = extensions.isNotEmpty && !filterAfterPick;

  final FilePickerResult? result = await FilePicker.platform.pickFiles(
    dialogTitle: dialogTitle,
    initialDirectory: initialDirectory,
    type: nativeFilter ? FileType.custom : FileType.any,
    allowedExtensions: nativeFilter ? extensions.toList() : null,
    allowMultiple: allowMultiple,
    withData: withData,
  );
  if (result == null || !filterAfterPick) return result;

  // 按 `name` 判定而非 `path`：部分平台只回 bytes 不回 path（BUG-446），拿 path
  // 当判据会把那些条目全判成「扩展名不合格」，把一类失败伪装成一次格式不符。
  final List<PlatformFile> accepted = <PlatformFile>[];
  final List<PlatformFile> rejected = <PlatformFile>[];
  for (final PlatformFile file in result.files) {
    if (extensions.contains(_extensionOf(file.name))) {
      accepted.add(file);
    } else {
      rejected.add(file);
    }
  }
  if (rejected.isNotEmpty) {
    _warnUnsupportedPick(
      context: context != null && context.mounted ? context : null,
      name: rejected.first.name,
    );
  }
  return accepted.isEmpty ? null : FilePickerResult(accepted);
}

/// 平台的原生「按扩展名过滤」是否会**静默丢弃**它不认识的扩展名。
///
/// 安卓与 iOS 都会（BUG-2099，详见 [_fallbackPickRaw] 里的完整说明）；桌面三端的
/// 原生对话框直接吃扩展名字符串，过滤可靠，维持原生过滤（选择器里只列相关文件，
/// 体验更好）。
bool get _platformDropsUnknownExtensions =>
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.android;

/// 文件名 / 路径的扩展名，小写、不带点（`a.MDX` → `mdx`；无扩展名 → 空串）。
String _extensionOf(String nameOrPath) =>
    p.extension(nameOrPath).toLowerCase().replaceFirst('.', '');

/// 「选多个文件并返回真实文件系统绝对路径」。
///
/// 多选走 file_picker。iOS 上不能使用 file_picker 的 audio 类型，它会打开
/// `MPMediaPickerController`（资料库）而不是 Files；带扩展名过滤的入口统一由
/// [_fallbackPickFiles] 处理。
///
/// 🔴 **每条返回路径都必须是可增长（growable）的 [List]**，包括「用户取消」「页面已
/// 销毁」这类空结果。调用方（有声书导入 / 书导入 / 阅读器补音频 / 书架重新定位 SRT
/// 音频）拿到列表后**先就地 `sort` 再判空**——而 Dart 的编译期常量列表是
/// `UnmodifiableListMixin`，它的 `sort` **无条件抛 `UnsupportedError`，空列表照抛**
/// （不是「非空才抛」）。BUG-1574 的用户崩溃就是取消文件选择器时返回不可变空列表，
/// 在 `_pickSrtAudioFiles` 的 `paths.sort(...)` 处炸掉。
/// 这里省下的那一次空列表分配，换来的是四个调用点各自加一圈判空补丁——别改回去。
Future<List<String>> pickRealFilePaths({
  required BuildContext context,
  required ExternalStorageAccess appModel,
  Set<String>? allowedExtensions,
}) async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    await appModel.requestExternalStoragePermissions();
  }
  if (!context.mounted) return <String>[];
  return _fallbackPickFiles(
    context: context,
    allowedExtensions: allowedExtensions,
    allowMultiple: true,
  );
}

/// 回退到 file_picker 选单个文件（安卓无全文件访问 / 桌面 / iOS）。
Future<String?> _fallbackPickFile({
  required BuildContext context,
  Set<String>? allowedExtensions,
}) async {
  final List<String> paths = await _fallbackPickFiles(
    context: context,
    allowedExtensions: allowedExtensions,
    allowMultiple: false,
  );
  return paths.isEmpty ? null : paths.single;
}

/// 回退到 file_picker 选文件。iOS 对 `.srt` 等扩展名的 UTI 解析可能返回 dyn.*，
/// 传给 `FileType.custom` 后会被原生插件丢弃；因此 iOS 先用 `FileType.any`
/// 打开 Files，再按扩展名做 Dart 端校验。
Future<List<String>> _fallbackPickFiles({
  required BuildContext context,
  required bool allowMultiple,
  Set<String>? allowedExtensions,
}) async => (await _fallbackPickRaw(
  context: context,
  allowMultiple: allowMultiple,
  allowedExtensions: allowedExtensions,
)).paths;

/// [_fallbackPickRaw] 的返回：过滤后的可用路径 + 平台**原始**交回情况。
///
/// 为什么要留原始情况（BUG-446 / BUG-1667）：「用户取消」与「选了文件但平台没给
/// path」（部分平台只回 bytes）都会让 [paths] 为空，可两者的正确处理完全相反——
/// 前者静默返回，后者是失败必须让用户看见。把它们压成同一个空列表，就等于把一类
/// 失败伪装成一次取消。
class _RawPickResult {
  const _RawPickResult({
    required this.paths,
    required this.rawCount,
    required this.missingPathCount,
  });

  /// 扩展名过滤后的可用绝对路径。
  final List<String> paths;

  /// 平台交回的条目数（含没有 path 的）；0 = 用户取消。
  final int rawCount;

  /// 交回的条目里没有 path 的条目数（部分平台只回 bytes）。
  final int missingPathCount;
}

Future<_RawPickResult> _fallbackPickRaw({
  required BuildContext context,
  required bool allowMultiple,
  Set<String>? allowedExtensions,
}) async {
  final Set<String> normalizedExtensions = _normalizeExtensions(
    allowedExtensions,
  );
  // 移动端一律「先 `FileType.any` 打开选择器、再在 Dart 端按扩展名校验」。两个平台
  // 的原生过滤各有一条**静默丢弃扩展名**的路径，把过滤交给它们的结果不是「少过滤
  // 一点」，而是用户**选不中自己的文件**：
  //
  // - iOS：`.srt` 等扩展名的 UTI 解析可能返回 `dyn.*`，传给 `FileType.custom`
  //   后被原生插件丢弃。
  // - 安卓（BUG-2099）：SAF 只认 MIME、不认扩展名。file_picker 的
  //   `FileUtils.getMimeTypes()` 逐个扩展名查 `MimeTypeMap.getMimeTypeFromExtension()`，
  //   **查不到就 `continue` 跳过**（只打一行 warning），剩下的才进
  //   `Intent.EXTRA_MIME_TYPES`。于是词典导入传的
  //   `['zip','dsl','mdx','ifo','css']` 到了 SAF 只剩 `application/zip` +
  //   `text/css` 两条，`.mdx` / `.dsl` / `.ifo` 在选择器里全部置灰点不动
  //   （用户报「文件选择器直接对 mdx 是灰的」）。
  //
  // 为什么不做「哪些扩展名有 MIME」的白名单：`MimeTypeMap` 是**系统词表**，各
  // 厂商 ROM / 各 Android 版本内容不同，app 侧既改不了也查不到，任何硬编码清单都
  // 只是把下一个扩展名的同款事故推迟发生。一律降级则零特例、零维护面，代价仅是
  // 选择器不再灰掉无关文件（选错时下面的 [_filterPickedFilesByExtension] 会挡住
  // 并提示），比「根本选不到」好得多。
  final bool filterAfterPick =
      _platformDropsUnknownExtensions && normalizedExtensions.isNotEmpty;

  final FilePickerResult? result;
  if (filterAfterPick || normalizedExtensions.isEmpty) {
    result = await FilePicker.platform.pickFiles(
      type: FileType.any,
      allowMultiple: allowMultiple,
    );
  } else {
    result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: normalizedExtensions.toList(),
      allowMultiple: allowMultiple,
    );
  }

  // 不写 `const <PlatformFile>[]`：本文件按 BUG-1574 的纪律一律不产出不可变集合
  // （守卫 real_path_picker_growable_test 整文件盲扫）。这里虽是不外传的局部中间量，
  // 但「省一次空分配」正是那条纪律要挡掉的诱惑，不给下一个人留反例。
  final List<PlatformFile> files = result?.files ?? <PlatformFile>[];
  final int rawCount = files.length;
  final int missingPathCount = files
      .where((PlatformFile f) => f.path == null)
      .length;
  // 取消（`result == null`）时同样返回可增长空列表：调用方会就地 sort（见
  // [pickRealFilePaths] 的说明）。`.toList()` 本身已是可增长的。
  final List<String> paths = files
      .map((PlatformFile file) => file.path)
      .whereType<String>()
      .toList();

  List<String> accepted = paths;
  if (filterAfterPick) {
    // 页面若在原生文件选择器打开期间被销毁，仍按扩展名做纯过滤返回，只是无法
    // 弹「不支持格式」提示（context 传 null，过滤逻辑不依赖 context）。
    accepted = _filterPickedFilesByExtension(
      context: context.mounted ? context : null,
      paths: paths,
      allowedExtensions: normalizedExtensions,
    );
  }
  return _RawPickResult(
    paths: accepted,
    rawCount: rawCount,
    missingPathCount: missingPathCount,
  );
}

Set<String> _normalizeExtensions(Iterable<String>? extensions) {
  // 同上：本文件不向外交出不可变集合（零特例，省得下一个消费方 add 时再炸一次）。
  if (extensions == null || extensions.isEmpty) return <String>{};
  return extensions
      .map((String ext) => ext.toLowerCase().replaceFirst('.', ''))
      .where((String ext) => ext.isNotEmpty)
      .toSet();
}

List<String> _filterPickedFilesByExtension({
  required BuildContext? context,
  required List<String> paths,
  required Set<String> allowedExtensions,
}) {
  final List<String> accepted = <String>[];
  final List<String> rejected = <String>[];
  for (final String path in paths) {
    if (allowedExtensions.contains(_extensionOf(path))) {
      accepted.add(path);
    } else {
      rejected.add(path);
    }
  }
  if (rejected.isNotEmpty) {
    _warnUnsupportedPick(
      context: context != null && context.mounted ? context : null,
      name: rejected.first,
    );
  }
  return accepted;
}

/// 「选中的文件扩展名不在允许集」的统一提示。两条 Dart 端过滤路径（路径版
/// [_filterPickedFilesByExtension] 与结果版 [pickFilesByExtensions]）共用它，
/// 免得同一句提示在两处各写一遍、各自漂移。
///
/// [context] 为 null（页面已在原生选择器打开期间销毁）时只是不提示，过滤本身照常。
void _warnUnsupportedPick({
  required BuildContext? context,
  required String name,
}) {
  if (context == null) return;
  final String ext = p.extension(name).toLowerCase();
  FushiToast.show(
    msg: t.import_unsupported_file_format(
      ext: ext.isEmpty ? p.basename(name) : ext,
    ),
    severity: ToastSeverity.error,
  );
}
