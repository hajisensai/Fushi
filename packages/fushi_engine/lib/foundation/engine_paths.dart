/// 引擎侧数据根目录装配点。
///
/// app 的 `AppPaths`（path_provider + shared_preferences）是各根目录的唯一真相源；
/// 引擎只需要宿主给三个根（documents / support / temp；专属临时根 scratch 不经宿主），子目录登记在 [StorageArea]
/// （`storage_area.dart`）上，所以派生方法放在这里、实现方只提供根：
/// - Flutter app：`AppPathsEngineBridge`，三个根委派 `AppPaths.*RootDirectory()`。
/// - 无头服务端：配置文件里的 `data_dir` 下 `documents/` / `support/` / `tmp/`。
///
/// 未装配就调用是编程错误（[UninstalledEnginePaths] 直接抛），不做静默兜底：
/// 落错目录比抛异常更难查。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart'
    show scratchRootDirectory, InvariantError, ContractError;
import 'package:fushi_engine/foundation/storage_area.dart';

export 'package:fushi_engine/foundation/engine_host_bindings.dart'
    show enginePaths;

/// 名字固定的临时目录 / 文件 [purpose] 的绝对路径（D5）。[purpose] 必须是登记在专属
/// 临时根（[StorageRootId.scratch]）下的区域：固定名字的临时落点先登记、再从这里取，
/// 不许拿根自己拼。同步、任何 isolate 里结果一致（见 fushi_core `scratch_root.dart`）。
///
/// 名字运行时才定的一次性工作目录不登记，用 `createScratchTemp(prefix)`。
String appScratchPath(StorageArea purpose) {
  if (purpose.root != StorageRootId.scratch) {
    throw ContractError(
      'storage area ${purpose.id} lives under ${purpose.root.name}, not the '
      'scratch root: resolve it through EnginePaths / AppPaths.areaDirectory',
    );
  }
  return purpose.pathUnder(scratchRootDirectory().path);
}

/// [appScratchPath] 的目录形态（不创建）。
Directory appScratchDirectory(StorageArea purpose) =>
    Directory(appScratchPath(purpose));

abstract class EnginePaths {
  const EnginePaths();

  /// 内容/书库根（等价 `getApplicationDocumentsDirectory()`）。
  Future<Directory> documentsRootDirectory();

  /// 数据库/模型根（等价 `getApplicationSupportDirectory()`）。
  Future<Directory> supportRootDirectory();

  /// 临时目录（等价 `getTemporaryDirectory()`）。
  Future<Directory> tempRootDirectory();

  /// 区域 [area] 的绝对路径目录（不创建）。区域的根与相对路径只登记在
  /// [StorageArea] 上（`storage_area.dart`），这里只做根解析，保证 app 与服务端对
  /// 同一区域拿到逐字节一致的路径。
  Future<Directory> areaDirectory(StorageArea area) async {
    final Directory root = await rootDirectory(area.root);
    return Directory(area.pathUnder(root.path));
  }

  /// [root] 的绝对路径。三个通用根由上面的抽象方法给出；其余根只有部分宿主有
  /// （app 的平台 support / 缓存 / 导出根、服务端的 `data_dir`），宿主覆写 [hostRootDirectory]。
  Future<Directory> rootDirectory(StorageRootId root) => switch (root) {
    StorageRootId.documents => documentsRootDirectory(),
    StorageRootId.support => supportRootDirectory(),
    StorageRootId.temp => tempRootDirectory(),
    // 专属临时根不经宿主解析：两个宿主、任何 isolate 都是同一个落点。
    StorageRootId.scratch => Future<Directory>.value(scratchRootDirectory()),
    StorageRootId.platformSupport ||
    StorageRootId.appCache ||
    StorageRootId.userExports ||
    StorageRootId.hostData ||
    StorageRootId.androidAltDocuments => hostRootDirectory(root),
    // 由库里的下载根偏好定义（fushi_core `buildStoredPathMapper`），只经根注册表解析。
    StorageRootId.downloads => throw StateError(
      'storage root ${root.name} is defined by the database; resolve it through '
      'rootRegistry',
    ),
  };

  /// 宿主专属根。默认没有：向不具备该根的宿主要它是编程错误。
  Future<Directory> hostRootDirectory(StorageRootId root) async =>
      throw InvariantError('storage root ${root.name} is not available here');

  /// 视频封面目录 `<documents>/video_covers`。
  Future<Directory> videoCoversDirectory() =>
      areaDirectory(EngineStorageArea.videoCovers);

  /// 视频外挂字幕副本目录 `<documents>/video_subtitles`。
  Future<Directory> videoSubtitlesDirectory() =>
      areaDirectory(EngineStorageArea.videoSubtitles);

  /// EPUB 解压正文根 `<documents>/fushi_books`。
  Future<Directory> epubBooksDirectory() =>
      areaDirectory(EngineStorageArea.epubBooks);

  /// 有声书音频持久根 `<documents>/audiobooks`。
  Future<Directory> audiobooksDirectory() =>
      areaDirectory(EngineStorageArea.audiobooks);

  /// 系统文件选择器把用户选中的文件**拷进** app 沙盒时落盘的目录（BUG-2863）。
  ///
  /// 这些目录里的媒体文件不是用户的原件，而是 app 为了能读到它才复制出来的整份
  /// 副本：iOS 的 file_picker 以 `UIDocumentPickerModeImport` 打开，选中的视频被
  /// 搬进容器 `tmp/`（`NSTemporaryDirectory()`），库里 `videoPath` 存的就是这份
  /// 副本。删库条目时它们与封面、字幕副本一样属于 app 自有资产，必须回收——否则
  /// 「删了视频还占储存」。
  ///
  /// 默认只有 [pickedVideoCopiesDirectory]：选择器交回的临时副本在落库前已被挪进
  /// 那里（BUG 见 `adoptPickedVideoCopy`），它和 iOS `tmp/` 一样是 app 自有副本。
  /// 桌面 / Android SAF 解析成功时选择器给的是用户真实路径，根本不进这个目录。
  Future<List<Directory>> pickerImportCopyDirectories() async => <Directory>[
    await pickedVideoCopiesDirectory(),
  ];

  /// 选择器临时副本的持久落点 `<support>/imported_videos`（不创建）。
  ///
  /// iOS file_picker 的 import 模式把选中视频放进 `NSTemporaryDirectory()`，安卓
  /// 无全文件访问 / provider 解析不出真实路径时放进 app cache——两处都会被系统或
  /// `FilePicker.clearTemporaryFiles()` 清空。要长期引用的视频必须在落库前挪到
  /// 这里，`videoPath` 才不会过一阵变成「找不到文件」。
  Future<Directory> pickedVideoCopiesDirectory() =>
      areaDirectory(EngineStorageArea.pickedVideoCopies);
}

/// 固定根目录实现（服务端 / 测试用）。
class FixedEnginePaths extends EnginePaths {
  const FixedEnginePaths({
    required this.documents,
    required this.support,
    required this.temp,
  });

  final Directory documents;
  final Directory support;
  final Directory temp;

  @override
  Future<Directory> documentsRootDirectory() async => documents;

  @override
  Future<Directory> supportRootDirectory() async => support;

  @override
  Future<Directory> tempRootDirectory() async => temp;
}

class UninstalledEnginePaths extends EnginePaths {
  const UninstalledEnginePaths();

  Never _fail() => throw StateError(
    'enginePaths not installed: the host process must assign '
    'fushi_engine `enginePaths` before touching storage.',
  );

  @override
  Future<Directory> documentsRootDirectory() async => _fail();

  @override
  Future<Directory> supportRootDirectory() async => _fail();

  @override
  Future<Directory> tempRootDirectory() async => _fail();
}

// `enginePaths`：本 isolate 的数据根，读 `EngineHostBindings.paths`（宿主经 `installEngine` 装）。
// `enginePaths` 的定义在 foundation/engine_host_bindings.dart（本库在文件头 export）。
