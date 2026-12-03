/// v183 宿主步骤 `d2/layout_app`：把 v182 散在 support 顶层的文件收进登记过的目录（第 3 批
/// D2-app，设计 §2.5 H1）。
///
/// | v182 落点 | 现在 |
/// |---|---|
/// | `<support>/local_audio_<n>.db`（及 `-wal` / `-shm`，复制模式导入的本地发音库副本） | `<support>/local_audio/`（`EngineStorageArea.localAudioLibraries`，与服务端同一个库目录） |
/// | `<平台 support>/window_icon_custom.png`（用户自选的窗口图标） | `<平台 support>/window_icons/custom.png`（`AppStorageArea.windowIcons`） |
/// | `<平台 support>/window_icon_<预设>.png`（预设图标的导出副本，可重建） | 删除（下次套用时导出到 `window_icons/`） |
///
/// 库里的值只在 [apply] 里改（与账本同一个事务；`preferences` 与 `profile_settings` 两张表）：
/// 偏好 `local_audio_dbs` / `audio_source_configs` / `local_audio_db_path`
/// （[kLocalAudioPathPrefKeys]）里 support 顶层副本的引用换成
/// `fushi-root://support/local_audio/<文件名>`，别处记的同名副本按 v182 的语义认
/// （[V182LocalAudioCopies]：本机有这份副本就指库目录里的它；没有而记的路径在本机就是真文件，
/// 那是引用模式，原样；两处都没有也指库目录）。v183 `d2/*` 库段**不**碰这些值（本机开库上下文
/// 不带 `v182Relocations`）：Android `:popup` 可能先于主进程升级库却不跑宿主步骤，段里先改值，
/// popup 就会按新值去库目录找还在 support 顶层的文件。旧版备份包、旧版 Profile 文档入站走
/// 同一份换算，所以步骤完成后再进来的 v182 形态值也不会指到旧落点。运行期不再按文件名倒推。
///
/// 自定义窗口图标的路径不再持久化（固定落点由登记区域派生），v182 存它的 SharedPreferences
/// 键 `app_icon_custom_path` 在 [finish] 里删掉。
///
/// 崩溃纪律：库文件可能有几个 GB，同盘**改名**而不是复制（复制要双倍空间，启动期在空间紧的
/// 手机上会失败）；顺序与服务端 `d2/layout_server` 相同——[prepare] 只做冲突检查（新旧两处
/// 都有同名文件、内容又不同时拒绝，宿主中止启动），[apply] 在账本事务里改值，[finish] 按
/// 磁盘现状搬（每个文件一次改名，已搬的源不在了就跳过）。[apply] 提交后、[finish] 之前崩溃：
/// 库已指新位置、文件还在旧处，下次启动执行器对已完成的步骤再调一次 [finish] 接着搬；宿主
/// 步骤在任何媒体服务之前跑，这个窗口里没有读者。[finish] 每次启动都跑，所以它只看磁盘：
/// 之后再出现在 support 顶层的内部副本同样收进库目录（备份恢复直接解进库目录，不再平铺）。
library;

import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/foundation/host_steps.dart';
import 'package:fushi_engine/sync/local_audio_library_store.dart'
    show kLocalAudioCopyFileName;
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/v182_local_audio_copies.dart';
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

/// v182 窗口图标（自选与预设导出）的文件名。
final RegExp _windowIconFile = RegExp(r'^window_icon_.+\.png$');

/// v182 自选窗口图标的文件名。
const String _legacyCustomWindowIcon = 'window_icon_custom.png';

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

  Directory get _windowIcons => Directory(
    AppStorageArea.windowIcons.pathUnder(platformSupportDirectory.path),
  );

  /// 现在磁盘上还要搬的文件。旧落点是两个根顶层按文件名认的一组文件（与服务端
  /// `d2/layout_server` 认本地发音库副本的办法相同：列根的顶层再挑名字，不拼旧路径）。
  List<_Move> _pendingMoves() => <_Move>[
    for (final File file in _topLevelFiles(supportDirectory))
      if (kLocalAudioCopyFileName.hasMatch(p.basename(file.path)))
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
            !await filesHaveSameContent(move.source, move.target))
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
        if (kLocalAudioPathPrefKeys.contains(e.key)) e.key: e.value,
    };
    // 本机现有的副本（support 顶层与库目录里的）在 [apply] 期间不变，扫一次。
    final PathElementMapper elements = MappingStoredPathElements(
      V182LocalAudioCopies.scan(supportDirectory).relocate,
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

  @override
  Future<void> finish() async {
    for (final _Move move in _pendingMoves()) {
      if (move.target.existsSync()) {
        // 两处都有：内容逐字节相同才是同一份，删旧处的；内容不同是冲突（[prepare] 在首次
        // 执行时拒绝过；已完成的步骤每次启动只调本方法），两份都留着、记日志，不猜哪份是
        // 真的。只比长度不行：SQLite 库与旁文件按页对齐，不同内容的同名文件常常一样大。
        if (await filesHaveSameContent(move.source, move.target)) {
          await move.source.delete();
        } else {
          debugPrint(
            '[d2/layout_app] both ${move.source.path} and ${move.target.path} '
            'exist with different content; keeping both',
          );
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
