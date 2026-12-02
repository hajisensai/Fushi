/// v183 宿主步骤 `d2/layout_app`：把 v182 散在 support 顶层的文件收进登记过的目录（第 3 批
/// D2-app，设计 §2.5 H1）。
///
/// | v182 落点 | 现在 |
/// |---|---|
/// | `<support>/local_audio_<n>.db`（及 `-wal` / `-shm`，复制模式导入的本地发音库副本） | `<support>/local_audio/`（`EngineStorageArea.localAudioLibraries`，与服务端同一个库目录） |
/// | `<平台 support>/window_icon_custom.png`（用户自选的窗口图标） | `<平台 support>/window_icons/custom.png`（`AppStorageArea.windowIcons`） |
/// | `<平台 support>/window_icon_<预设>.png`（预设图标的导出副本，可重建） | 删除（下次套用时导出到 `window_icons/`） |
///
/// 库里要跟着改的值（[apply]，与账本同一个事务；`preferences` 与 `profile_settings` 两张表）：
/// 偏好 `local_audio_dbs` / `audio_source_configs` / `local_audio_db_path` 里的内部副本改成
/// `fushi-root://support/local_audio/<文件名>`。哪些条目是内部副本按 v182 的语义认（v182 的
/// `LocalAudioManager.resolveInternalPath`：文件名形如 `local_audio_<n>.db` 的条目，本机库
/// 目录里有这份副本就指它；没有而记的路径在本机就是真文件，那是引用模式，原样；两处都没有
/// 也指库目录——v182 那时也是这样报「缺失」的）。这是 v182 → v183 这一跳把「按文件名倒推」
/// 换成逻辑路径的唯一一次换算，运行期不再倒推。
///
/// 自定义窗口图标的路径不再持久化（固定落点由登记区域派生），v182 存它的 SharedPreferences
/// 键 `app_icon_custom_path` 在 [finish] 里删掉。
///
/// 崩溃纪律：库文件可能有几个 GB，同盘**改名**而不是复制（复制要双倍空间，启动期在空间紧的
/// 手机上会失败）；顺序与服务端 `d2/layout_server` 相同——[prepare] 只做冲突检查（新旧两处
/// 都有同名文件、大小又不同时拒绝，宿主中止启动），[apply] 在账本事务里改值，[finish] 按
/// 磁盘现状搬（每个文件一次改名，已搬的源不在了就跳过）。[apply] 提交后、[finish] 之前崩溃：
/// 库已指新位置、文件还在旧处，下次启动执行器对已完成的步骤再调一次 [finish] 接着搬；宿主
/// 步骤在任何媒体服务之前跑，这个窗口里没有读者。[finish] 每次启动都跑，所以它只看磁盘：
/// 之后再出现在 support 顶层的内部副本（旧格式备份平铺还原的）同样收进库目录。
library;

import 'dart:io';

import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/utils/misc/app_icon_preferences.dart'
    show customWindowIconFileName;

/// 新旧两处都有同名文件、内容又对不上：不知道哪份是真的，拒绝搬（宿主中止启动，下次启动
/// 重做；不覆盖、不删任何一份）。
final class AppLayoutConflictException implements Exception {
  /// 见字段。
  const AppLayoutConflictException(this.conflicts);

  /// `旧路径 → 新路径`。
  final List<String> conflicts;

  @override
  String toString() =>
      'AppLayoutConflictException: both the v182 and the v183 location hold '
      'different files: ${conflicts.join('; ')}';
}

/// v182 本地发音库内部副本（及 SQLite 旁文件）的文件名。
final RegExp _localAudioFile = RegExp(r'^local_audio_\d+\.db(-wal|-shm)?$');

/// v182 本地发音库内部副本（库文件本身）的文件名。
final RegExp _localAudioDb = RegExp(r'^local_audio_\d+\.db$');

/// v182 窗口图标（自选与预设导出）的文件名。
final RegExp _windowIconFile = RegExp(r'^window_icon_.+\.png$');

/// v182 自选窗口图标的文件名。
const String _legacyCustomWindowIcon = 'window_icon_custom.png';

/// 偏好里记本地发音库路径的键。
const Set<String> _localAudioPrefKeys = <String>{
  'local_audio_dbs',
  'audio_source_configs',
  'local_audio_db_path',
};

/// 一次改名。
typedef _Move = ({File source, File target});

/// `d2/layout_app`（见库文档）。
final class AppLayoutStep extends FileHostStep {
  /// [supportDirectory] 是 support 根（本地发音库），[platformSupportDirectory] 是平台
  /// support 根（窗口图标）；[removeRetiredIconPathPref] 删掉 v182 的
  /// `app_icon_custom_path`（SharedPreferences，幂等）。
  AppLayoutStep({
    required this.supportDirectory,
    required this.platformSupportDirectory,
    required this.removeRetiredIconPathPref,
  }) : super(V183HostStepId.d2LayoutApp);

  /// support 根。
  final Directory supportDirectory;

  /// 平台 support 根。
  final Directory platformSupportDirectory;

  /// 删 v182 存自选图标路径的 SharedPreferences 键（幂等）。
  final Future<void> Function() removeRetiredIconPathPref;

  Directory get _localAudioLibrary => Directory(
    EngineStorageArea.localAudioLibraries.pathUnder(supportDirectory.path),
  );

  /// 本机现有的内部副本文件名（support 顶层与库目录里的，[apply] 期间不变）。
  late final Set<String> _copiesOnThisDevice = <String>{
    for (final File file in <File>[
      ..._topLevelFiles(supportDirectory),
      ..._topLevelFiles(_localAudioLibrary),
    ])
      if (_localAudioDb.hasMatch(p.basename(file.path))) p.basename(file.path),
  };

  Directory get _windowIcons => Directory(
    AppStorageArea.windowIcons.pathUnder(platformSupportDirectory.path),
  );

  /// 现在磁盘上还要搬的文件。旧落点是两个根顶层按文件名认的一组文件（与服务端
  /// `d2/layout_server` 认本地发音库副本的办法相同：列根的顶层再挑名字，不拼旧路径）。
  List<_Move> _pendingMoves() => <_Move>[
    for (final File file in _topLevelFiles(supportDirectory))
      if (_localAudioFile.hasMatch(p.basename(file.path)))
        (
          source: file,
          target: File(p.join(_localAudioLibrary.path, p.basename(file.path))),
        ),
    for (final File icon in _topLevelFiles(platformSupportDirectory))
      if (p.basename(icon.path) == _legacyCustomWindowIcon)
        (
          source: icon,
          target: File(p.join(_windowIcons.path, customWindowIconFileName)),
        ),
  ];

  static List<File> _topLevelFiles(Directory dir) => dir.existsSync()
      ? dir.listSync(followLinks: false).whereType<File>().toList()
      : <File>[];

  @override
  Future<void> prepare() async {
    final List<String> conflicts = <String>[
      for (final _Move move in _pendingMoves())
        if (move.target.existsSync() &&
            move.target.lengthSync() != move.source.lengthSync())
          '${move.source.path} → ${move.target.path}',
    ];
    if (conflicts.isNotEmpty) throw AppLayoutConflictException(conflicts);
  }

  @override
  Future<Map<String, Object?>> apply(FushiDatabase db) async {
    final Map<String, PathValueShape> shapes = <String, PathValueShape>{
      for (final MapEntry<String, PathValueShape> e in pathPrefShapesOf(
        db.prefRegistry,
      ).entries)
        if (_localAudioPrefKeys.contains(e.key)) e.key: e.value,
    };
    final PathElementMapper elements = MappingStoredPathElements(
      _movedLocalAudioPath,
    );
    int rewritten = 0;
    for (final PathPrefTable table in PathPrefTable.values) {
      rewritten += (await rewritePathPrefRows(
        db,
        table,
        shapes,
        elementsFor: (PathValueShape _) => elements,
        live: true,
      )).rewritten;
    }
    return <String, Object?>{
      'localAudio': <String, Object?>{
        'from': supportDirectory.path,
        'to': _localAudioLibrary.path,
        'prefRowsRewritten': rewritten,
      },
      'windowIcons': <String, Object?>{
        'from': platformSupportDirectory.path,
        'to': _windowIcons.path,
      },
    };
  }

  /// v182 语义的内部副本 → 库目录下的逻辑路径（见库文档）；别的原样。
  StoredPath _movedLocalAudioPath(StoredPath stored) {
    final String name = switch (stored) {
      RootedPath(:final String rel) => rel.split('/').last,
      ExternalPath(:final String absolute) => _basenameAnySeparator(absolute),
      SourcePath() || UriPath() => '',
    };
    if (!_localAudioDb.hasMatch(name)) return stored;
    const EngineStorageArea area = EngineStorageArea.localAudioLibraries;
    final StoredPath moved = StoredPath.inRoot(
      area.root,
      '${area.relativePath}/$name',
    );
    if (stored == moved) return stored;
    if (_copiesOnThisDevice.contains(name)) return moved;
    // 本机没有这份副本：记的路径在本机是真文件就是引用模式（BUG-3269），原样。
    final String? local = rootRegistry.tryResolve(stored);
    if (local != null && File(local).existsSync()) return stored;
    return moved;
  }

  static String _basenameAnySeparator(String path) {
    final int cut = path.lastIndexOf('/') > path.lastIndexOf(r'\')
        ? path.lastIndexOf('/')
        : path.lastIndexOf(r'\');
    return cut < 0 ? path : path.substring(cut + 1);
  }

  @override
  Future<void> finish() async {
    for (final _Move move in _pendingMoves()) {
      if (move.target.existsSync()) {
        // 两处都有：一样大是上次改名后没来得及删源；不一样大是冲突（[prepare] 在首次执行
        // 时拒绝过；已完成的步骤每次启动只调本方法），两份都留着，不猜哪份是真的。
        if (move.target.lengthSync() == move.source.lengthSync()) {
          await move.source.delete();
        }
        continue;
      }
      await move.target.parent.create(recursive: true);
      await move.source.rename(move.target.path);
    }
    // 预设图标的导出副本可重建，旧落点的直接删（自选图标上面已搬走；冲突留下的不删）。
    for (final File file in _topLevelFiles(platformSupportDirectory)) {
      final String name = p.basename(file.path);
      if (name != _legacyCustomWindowIcon && _windowIconFile.hasMatch(name)) {
        await file.delete();
      }
    }
    await removeRetiredIconPathPref();
  }
}
