import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        FushiDatabase,
        NotEnoughSpaceException,
        ReceivedDeviceBackup,
        ReceivedDeviceBackupGroup,
        RestorePoint,
        RestorePointDatabase,
        RestorePointKind;
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/media/manga/manga_importer.dart';
import 'package:fushi_engine/utils/misc/fushi_time_format.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart' show XFile;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi_engine/pdf/pdf_importer.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/storage/orphan_book_recovery.dart';
import 'package:fushi/src/storage/storage_usage_service.dart'
    show formatStorageBytes;
import 'package:fushi/src/sync/auto_backup/auto_backup_controller.dart'
    show
        AutoBackupMirrorKind,
        kRestorePointReasonReplace,
        kRestorePointReasonSrsMigration,
        kRestorePointReasonSyncDownload;
import 'package:fushi/src/sync/auto_backup/auto_backup_messages.dart'
    show autoBackupErrorText;
import 'package:fushi/src/sync/auto_backup/auto_backup_settings.dart'
    show autoBackupSupportsCustomFolder;
import 'package:fushi/src/sync/auto_backup/restore_point_actions.dart';
import 'package:fushi/src/sync/auto_backup/restore_point_catalog.dart';
import 'package:fushi/src/sync/auto_backup/backup_folder_mirror.dart'
    show MirrorFolderListing, MirroredRestorePoint;
import 'package:fushi/src/sync/auto_backup/received_device_backups.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/sync_error_messages.dart'
    show friendlySyncErrorDetail;
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show backupCategoryLabel, restorePointUiFlowsFor;
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_animated_size.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_icon_button.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_motion_tokens.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_press_scale.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';

/// 孤儿书目录按类型重新登记的生产装配：各导入器的 `register*`。放在页面层
/// 而非 storage 层——`PdfImporter` 的依赖闭包连到 AppModel，storage 层不得碰。
Map<OrphanBookKind, OrphanBookRegistrar> libraryRecoveryRegistrars() =>
    <OrphanBookKind, OrphanBookRegistrar>{
      OrphanBookKind.epub:
          ({
            required FushiDatabase db,
            required String bookKey,
            required String title,
            required String bookDir,
          }) => EpubImporter.registerExtractedBook(
            db: db,
            bookKey: bookKey,
            title: title,
            extractDir: bookDir,
          ),
      OrphanBookKind.manga: MangaImporter.registerExistingBookDir,
      OrphanBookKind.pdf: PdfImporter.registerExistingBookDir,
    };

/// 设置 › 存储 →「恢复书库」入口（BUG-4701）：同一个还原点页（孤儿书目录在页底）。
Future<void> openLibraryRecoveryPage(final SettingsContext c) =>
    openRestorePointsPage(c.context, c.appModel);

/// 设置 › 同步与备份 › 自动备份 →「还原点」入口。
Future<void> openRestorePointsPage(BuildContext context, AppModel appModel) =>
    Navigator.of(context).push<void>(
      adaptivePageRoute<void>(
        context: context,
        builder: (BuildContext context) =>
            RestorePointsPage(appModel: appModel),
      ),
    );

/// 还原点页对宿主的全部依赖；生产实现是 [AppRestorePointsHost]，测试注入假宿主。
abstract interface class RestorePointsHost {
  /// 全部副本，新的在前（[listRestorePointEntries]）。同步：只列目录、读元数据。
  List<RestorePointEntry> listEntries();

  /// 删掉一行（[deleteRestorePointEntry]）。
  void deleteEntry(RestorePointEntry entry);

  /// 「补回缺少的内容」会补回什么（[previewRestorePointFillIn]）。
  Future<OverwriteSnapshotPreview?> previewFillIn(RestorePointEntry entry);

  /// 「补回缺少的内容」（全屏遮罩、关库、重启都在里面）。
  Future<void> fillIn(RestorePointEntry entry);

  /// 「替换」：拍不成操作前还原点 / 有备份在跑时抛出，什么都没动。
  Future<void> replace(RestorePointEntry entry);

  /// 导出到用户选的位置（桌面另存 / 移动端分享面板）；用户取消返回 false。
  Future<bool> export(RestorePointEntry entry);

  /// 孤儿书目录恢复；null = 不显示这一节。
  Future<OrphanBookRecovery?> orphanRecovery();

  /// 副本目标 [kind] 的显示名：用户文件夹（第三期，移动端）是文件夹名，云端是同步服务名；没设 / 没开 /
  /// 平台不支持为 null（不显示那一节）。云端只读本机配置，不联网。
  Future<String?> mirrorLabel(AutoBackupMirrorKind kind);

  /// [kind] 那个目标里的副本；没设（云端：没登录）返回 null，打不开时抛出。
  Future<MirrorFolderListing?> listMirrorCopies(AutoBackupMirrorKind kind);

  /// 把 [kind] 那个目标里的副本取回本机还原点存储（之后补回 / 替换 / 导出照常）。
  Future<void> copyMirrorCopyToDevice(
    MirroredRestorePoint copy,
    AutoBackupMirrorKind kind,
  );

  /// 删掉 [kind] 那个目标里的副本（本机的点不动）。
  Future<void> deleteMirrorCopy(
    MirroredRestorePoint copy,
    AutoBackupMirrorKind kind,
  );

  /// 本机当互联 host 时别的设备复制过来的备份（[ReceivedDeviceBackups]），按设备分组，本机自己的
  /// 设备键不在里面；没有为空。与 host 此刻开没开无关（关了留下的也要能清理）。
  Future<List<ReceivedDeviceBackupGroup>> listReceivedBackups();

  /// 把收到的一份备份的 zip 导出到用户选的位置（同 [export]）；用户取消返回 false。
  Future<bool> exportReceivedBackup(ReceivedDeviceBackup copy);

  /// 删收到的备份：给了 [id] 删那一份，否则删 [deviceKey] 那台设备的全部。
  Future<void> deleteReceivedBackup(String deviceKey, {String? id});
}

/// [RestorePointsHost] 的生产实现。
class AppRestorePointsHost implements RestorePointsHost {
  AppRestorePointsHost(this.app);

  final AppModel app;
  OrphanBookRecovery? _recovery;
  ReceivedDeviceBackups? _received;

  /// 本机的收件箱；本机设备键与写进还原点元数据的同源（`AutoBackupHost.deviceIdentity`）。
  Future<ReceivedDeviceBackups> _receivedBackups() async =>
      _received ??= ReceivedDeviceBackups.forApp(
        databaseDirectory: app.databaseDirectory.path,
        ownDeviceKey: (await app.autoBackup.host.deviceIdentity()).id,
      );

  @override
  List<RestorePointEntry> listEntries() {
    final String? folder = app.autoBackup.settings.effectiveFolder(
      supportsCustomFolder: autoBackupSupportsCustomFolder,
    );
    return listRestorePointEntries(
      dbDirectory: app.databaseDirectory.path,
      extraRoots: <String>[?folder],
    );
  }

  @override
  void deleteEntry(RestorePointEntry entry) {
    deleteRestorePointEntry(entry);
    // 删的可能正是上次成功的那份：状态行的「保留 N 份」随之刷新。
    app.autoBackup.reloadStatus();
  }

  @override
  Future<OverwriteSnapshotPreview?> previewFillIn(RestorePointEntry entry) =>
      previewRestorePointFillIn(app, entry);

  @override
  Future<void> fillIn(RestorePointEntry entry) =>
      fillInFromRestorePoint(app, entry, restorePointUiFlowsFor(app));

  @override
  Future<void> replace(RestorePointEntry entry) =>
      replaceFromRestorePoint(app, entry, restorePointUiFlowsFor(app));

  @override
  Future<bool> export(RestorePointEntry entry) async {
    // 离开设备的一律是剥过凭据 / 设备本地数据的文件（原始库先剥副本，zip 本来就剥过）。
    final RestorePointExportFile file = await prepareRestorePointExport(entry);
    try {
      return await _saveOrShare(file.path, restorePointExportFileName(entry));
    } finally {
      await file.dispose();
    }
  }

  /// 桌面另存为 / 移动端分享面板把 [source] 交给用户（文件名 [name]）；用户取消返回 false。
  static Future<bool> _saveOrShare(String source, String name) async {
    final bool zip = name.endsWith('.zip');
    if (Platform.isAndroid || Platform.isIOS) {
      final bool shown = await FushiShare.shareFiles(<XFile>[
        XFile(
          source,
          name: name,
          mimeType: zip ? 'application/zip' : 'application/octet-stream',
        ),
      ], subject: name);
      if (!shown) throw StateError('the share sheet did not open');
      return true;
    }
    // 保存框只按文件名（带扩展名）落盘，不传 FileType.custom（BUG-2099 守卫：custom 只减不增）。
    final String? savePath = await FilePicker.platform.saveFile(
      dialogTitle: t.restore_points_action_export,
      fileName: name,
    );
    if (savePath == null) return false;
    await File(source).copy(savePath);
    return true;
  }

  @override
  Future<OrphanBookRecovery?> orphanRecovery() async =>
      _recovery ??= await OrphanBookRecovery.forApp(
        app.database,
        registrars: libraryRecoveryRegistrars(),
      );

  @override
  Future<String?> mirrorLabel(AutoBackupMirrorKind kind) async =>
      switch (kind) {
        AutoBackupMirrorKind.folder => app.autoBackup.mirrorFolder()?.label,
        AutoBackupMirrorKind.cloud =>
          app.autoBackup.settings.cloudCopies
              ? await app.autoBackup.host.cloudBackendLabel()
              : null,
        AutoBackupMirrorKind.server =>
          app.autoBackup.settings.serverCopies
              ? await app.autoBackup.host.serverLabel()
              : null,
      };

  @override
  Future<MirrorFolderListing?> listMirrorCopies(AutoBackupMirrorKind kind) =>
      switch (kind) {
        AutoBackupMirrorKind.folder => app.autoBackup.listMirrorCopies(),
        AutoBackupMirrorKind.cloud => app.autoBackup.listCloudCopies(),
        AutoBackupMirrorKind.server => app.autoBackup.listServerCopies(),
      };

  @override
  Future<void> copyMirrorCopyToDevice(
    MirroredRestorePoint copy,
    AutoBackupMirrorKind kind,
  ) async {
    await app.autoBackup.copyMirrorCopyToDevice(copy, kind: kind);
  }

  @override
  Future<void> deleteMirrorCopy(
    MirroredRestorePoint copy,
    AutoBackupMirrorKind kind,
  ) => app.autoBackup.deleteMirrorCopy(copy, kind: kind);

  @override
  Future<List<ReceivedDeviceBackupGroup>> listReceivedBackups() async =>
      (await _receivedBackups()).list();

  @override
  Future<bool> exportReceivedBackup(ReceivedDeviceBackup copy) async {
    final File? archive = (await _receivedBackups()).archiveOf(
      copy.deviceKey,
      copy.id,
    );
    if (archive == null) {
      throw StateError('backup ${copy.deviceKey}/${copy.id} is gone');
    }
    return _saveOrShare(archive.path, receivedDeviceBackupExportFileName(copy));
  }

  @override
  Future<void> deleteReceivedBackup(String deviceKey, {String? id}) async {
    final ReceivedDeviceBackups received = await _receivedBackups();
    if (id == null) {
      await received.deleteDevice(deviceKey);
    } else {
      await received.deleteCopy(deviceKey, id);
    }
  }
}

/// 副本当作一行还原点（只借用种类 / 内容 / 详情文案；动作另有一套）。
RestorePointEntry _mirrorCopyEntry(MirroredRestorePoint copy) =>
    RestorePointEntry(
      id: copy.id,
      source: RestorePointEntrySource.store,
      path: copy.point.directory,
      createdAt: copy.point.createdAt.toLocal(),
      sizeBytes: copy.point.totalBytes,
      point: copy.point,
      schema: copy.point.fromSchema,
    );

/// 文件夹 / 云端那一节要列的副本：本机还原点里没有的（本机有的只在本机那行标「文件夹里也有」/
/// 「云端也有」）。
@visibleForTesting
List<MirroredRestorePoint> restorePointFolderOnlyCopies(
  MirrorFolderListing listing,
  Iterable<String> localIds,
) {
  final Set<String> local = localIds.toSet();
  return <MirroredRestorePoint>[
    for (final MirroredRestorePoint c in listing.points)
      if (!local.contains(c.id)) c,
  ];
}

/// 一行还原点的种类文案（纯函数，测试用）。
String restorePointKindLabel(RestorePointEntry entry) {
  switch (entry.source) {
    case RestorePointEntrySource.preOverwrite:
      return t.restore_points_kind_pre_overwrite;
    case RestorePointEntrySource.databaseCheck:
      return t.restore_points_kind_db_check;
    case RestorePointEntrySource.store:
      break;
  }
  return switch (entry.point!.kind) {
    RestorePointKind.preUpdate => t.restore_points_kind_pre_update,
    RestorePointKind.preRollback => t.restore_points_kind_pre_rollback,
    RestorePointKind.scheduled => t.restore_points_kind_scheduled,
    RestorePointKind.preOperation => switch (entry.point!.reason) {
      kRestorePointReasonReplace => t.restore_points_kind_before_replace,
      kRestorePointReasonSyncDownload =>
        t.restore_points_kind_before_sync_download,
      kRestorePointReasonSrsMigration =>
        t.restore_points_kind_before_srs_migration,
      _ => t.restore_points_kind_before_operation,
    },
  };
}

IconData _kindIcon(RestorePointEntry entry) => switch (entry.source) {
  RestorePointEntrySource.preOverwrite => FushiIcons.history,
  RestorePointEntrySource.databaseCheck => FushiIcons.storage,
  RestorePointEntrySource.store => switch (entry.point!.kind) {
    RestorePointKind.preUpdate => FushiIcons.download,
    RestorePointKind.preRollback => FushiIcons.undo,
    RestorePointKind.scheduled => FushiIcons.schedule,
    RestorePointKind.preOperation => FushiIcons.restoreBackup,
  },
};

BackupCategory? _categoryNamed(String name) {
  for (final BackupCategory c in BackupCategory.values) {
    if (c.name == name) return c;
  }
  return null;
}

/// 一行还原点的内容说明（纯函数，测试用）：整库定时备份写「整库 · 文件：…· 复习媒体」；老的按类别
/// 定时备份列类别与复习媒体；整库副本说明带了哪些库。
String restorePointContentsLabel(RestorePointEntry entry) {
  final List<String>? categories = entry.point?.categories;
  if (entry.point?.kind == RestorePointKind.scheduled &&
      entry.point!.fullDatabase == true) {
    final List<String> files = <String>[
      for (final BackupCategory c in BackupCategory.values)
        if (kBackupFileCategories.contains(c) &&
            (categories?.contains(c.name) ?? false))
          backupCategoryLabel(c),
    ];
    return <String>[
      t.restore_points_contents_full_db,
      if (files.isNotEmpty)
        t.restore_points_contents_files(categories: files.join('、')),
      entry.point!.includesSrsMedia == true
          ? t.restore_points_contents_with_media
          : t.restore_points_contents_without_media,
    ].join(' · ');
  }
  if (entry.point?.kind == RestorePointKind.scheduled && categories != null) {
    final List<String> labels = <String>[
      for (final String name in categories)
        if (_categoryNamed(name) case final BackupCategory c)
          backupCategoryLabel(c),
    ];
    final bool hasSrs = categories.contains(BackupCategory.srs.name);
    return <String>[
      labels.join('、'),
      if (hasSrs)
        entry.point!.includesSrsMedia == true
            ? t.restore_points_contents_with_media
            : t.restore_points_contents_without_media,
    ].join(' · ');
  }
  final bool hasMain = entry.rawMainDatabasePath != null;
  final bool hasSrs =
      entry.point?.rawDatabasePath(RestorePointDatabase.srs) != null;
  return <String>[
    if (hasMain) t.restore_points_contents_full_db,
    if (hasSrs) t.restore_points_contents_review_db,
  ].join(' · ');
}

/// 老的按类别定时备份里没带、「替换」后会从当前数据里移除的类别。整库定时备份（不移除任何
/// 数据，见 [restorePointFilesLeftAlone]）与其它种类为空。
List<BackupCategory> restorePointMissingCategories(RestorePointEntry entry) {
  final List<String>? categories = entry.point?.categories;
  if (entry.point?.kind != RestorePointKind.scheduled ||
      entry.point!.fullDatabase == true ||
      categories == null) {
    return const <BackupCategory>[];
  }
  final List<String>? excluded = entry.point!.excludedCategories;
  return <BackupCategory>[
    for (final BackupCategory c in BackupCategory.values)
      if (excluded != null
          ? excluded.contains(c.name)
          : !categories.contains(c.name))
        c,
  ];
}

/// 整库定时备份没带文件的文件类别：「替换」时这些文件在本机原样不动、对应的书库行照样留着。
/// 其它种类为空。
List<BackupCategory> restorePointFilesLeftAlone(RestorePointEntry entry) {
  final RestorePoint? point = entry.point;
  if (point == null ||
      point.kind != RestorePointKind.scheduled ||
      point.fullDatabase != true) {
    return const <BackupCategory>[];
  }
  final List<String> carried = point.categories ?? const <String>[];
  return <BackupCategory>[
    for (final BackupCategory c in BackupCategory.values)
      if (kBackupFileCategories.contains(c) && !carried.contains(c.name)) c,
  ];
}

/// 行内展开的确认面板种类。
enum _PanelKind { fill, replace, delete }

/// 一个副本目标（用户文件夹 / 云端）在页面上的状态。只在 State 的 setState 里改。
class _CopiesState {
  /// 显示名；null = 没设 / 没开（不显示那一节）。
  String? label;
  MirrorFolderListing? listing;
  Object? error;
  bool loading = false;

  void clear() {
    label = null;
    listing = null;
    error = null;
    loading = false;
  }
}

/// 「还原点」页（由「恢复书库」长成，docs/specs/2026-11-25-auto-backup-restore-points.md 第三层）。
///
/// 1. **还原点**：更新前、回滚前、定时、操作前还原点，加上存量的覆盖导入前快照与检查数据库备份
///    （[listRestorePointEntries]），每行可「补回缺少的内容」/「替换」/ 导出 / 删除。确认就地
///    展开在那一行下面（不弹框）：先说清楚会发生什么，再确认。
/// 2. **孤儿书目录**：书库根下有书文件、书库里却没有行的目录（[OrphanBookRecovery]），
///    按目录名重新登记，卡片来源重新连上；识别不了的列出原因并可删除（BUG-4701）。
class RestorePointsPage extends StatefulWidget {
  RestorePointsPage({required AppModel appModel, super.key})
    : host = AppRestorePointsHost(appModel);

  /// 注入宿主（测试）。
  const RestorePointsPage.withHost({required this.host, super.key});

  final RestorePointsHost host;

  @override
  State<RestorePointsPage> createState() => _RestorePointsPageState();
}

class _RestorePointsPageState extends State<RestorePointsPage> {
  bool _loading = true;
  bool _busy = false;
  Object? _loadError;
  List<RestorePointEntry> _entries = const <RestorePointEntry>[];
  OrphanBookScan? _scan;
  OrphanBookRecovery? _recovery;

  /// 副本目标（第三期：用户文件夹 / 云端）各自的显示名、列表、打不开的原因、加载中。
  final Map<AutoBackupMirrorKind, _CopiesState> _copies =
      <AutoBackupMirrorKind, _CopiesState>{
        for (final AutoBackupMirrorKind kind in AutoBackupMirrorKind.values)
          kind: _CopiesState(),
      };

  /// 展开着删除确认的副本（哪个目标、哪个 id）。
  ({AutoBackupMirrorKind kind, String id})? _copyDelete;

  /// 本机当互联 host 时别的设备复制过来的备份（第五期），按设备分组；空 = 不显示那一节。
  List<ReceivedDeviceBackupGroup> _received =
      const <ReceivedDeviceBackupGroup>[];

  /// 展开着删除确认的收到的备份：[id] 为 null = 删那台设备的全部。
  ({String device, String? id})? _receivedDelete;

  /// 展开着确认面板的那一行与面板种类（一次只开一个）。
  String? _openId;
  _PanelKind? _openKind;

  /// 「补回」面板的预览：加载中 / 失败 / 结果。
  bool _previewLoading = false;
  Object? _previewError;
  OverwriteSnapshotPreview? _preview;

  /// 面板的主按钮（确认，或只能关闭时的关闭）：面板一出现就把焦点给它（键盘 / 手柄可直接确认）。
  final FocusNode _panelFocus = FocusNode(debugLabel: 'restore-point-panel');

  RestorePointsHost get _host => widget.host;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _panelFocus.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final List<RestorePointEntry> entries = _host.listEntries();
      final OrphanBookRecovery? recovery = _recovery ??= await _host
          .orphanRecovery();
      final OrphanBookScan? scan = await recovery?.scan();
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _scan = scan;
        _loading = false;
        if (_openId != null &&
            !entries.any((RestorePointEntry e) => e.id == _openId)) {
          _closePanelState();
        }
      });
      unawaited(_loadAllCopies());
      unawaited(_loadReceived());
    } on Exception catch (e, st) {
      ErrorLogService.instance.log('RestorePointsPage.load', e, st);
      if (!mounted) return;
      setState(() {
        _loadError = e;
        _loading = false;
      });
    }
  }

  // ── 副本目标：用户文件夹 / 云端 ──────────────────────────────────

  Future<void> _loadAllCopies() async {
    await Future.wait(<Future<void>>[
      for (final AutoBackupMirrorKind kind in AutoBackupMirrorKind.values)
        _loadCopies(kind),
    ]);
  }

  Future<void> _loadCopies(AutoBackupMirrorKind kind) async {
    final _CopiesState state = _copies[kind]!;
    String? label;
    try {
      label = await _host.mirrorLabel(kind);
    } catch (e, st) {
      ErrorLogService.instance.log('RestorePointsPage.copiesLabel', e, st);
    }
    if (!mounted) return;
    if (label == null) {
      if (state.label != null || state.listing != null || state.error != null) {
        setState(() {
          state.clear();
          if (_copyDelete?.kind == kind) _copyDelete = null;
        });
      }
      return;
    }
    setState(() {
      state.label = label;
      state.loading = true;
    });
    MirrorFolderListing? listing;
    Object? error;
    try {
      listing = await _host.listMirrorCopies(kind);
    } catch (e, st) {
      ErrorLogService.instance.log('RestorePointsPage.listCopies', e, st);
      error = e;
    }
    if (!mounted) return;
    setState(() {
      state.listing = listing;
      state.error = error;
      state.loading = false;
      final ({AutoBackupMirrorKind kind, String id})? deleting = _copyDelete;
      if (deleting != null &&
          deleting.kind == kind &&
          !(listing?.points.any(
                (MirroredRestorePoint c) => c.id == deleting.id,
              ) ??
              false)) {
        _copyDelete = null;
      }
    });
  }

  Future<void> _copyToDevice(
    MirroredRestorePoint copy,
    AutoBackupMirrorKind kind,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _host.copyMirrorCopyToDevice(copy, kind);
      FushiToast.show(
        msg: t.restore_points_folder_copy_done,
        severity: ToastSeverity.success,
      );
    } catch (e, st) {
      ErrorLogService.instance.log('RestorePointsPage.copyToDevice', e, st);
      final String reason = autoBackupErrorText(e);
      FushiToast.show(
        msg: switch (kind) {
          AutoBackupMirrorKind.folder => t.restore_points_folder_copy_failed(
            reason: reason,
          ),
          AutoBackupMirrorKind.cloud => t.restore_points_cloud_copy_failed(
            reason: reason,
          ),
          AutoBackupMirrorKind.server => t.restore_points_server_copy_failed(
            reason: reason,
          ),
        },
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _load();
  }

  void _openCopyDelete(MirroredRestorePoint copy, AutoBackupMirrorKind kind) {
    setState(() {
      _closePanelState();
      _receivedDelete = null;
      _copyDelete = (kind: kind, id: copy.id);
    });
    _focusPanelSoon();
  }

  Future<void> _deleteCopy(
    MirroredRestorePoint copy,
    AutoBackupMirrorKind kind,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _host.deleteMirrorCopy(copy, kind);
    } catch (e, st) {
      ErrorLogService.instance.log('RestorePointsPage.deleteCopy', e, st);
      FushiToast.show(
        msg: t.storage_entry_delete_failed(reason: autoBackupErrorText(e)),
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _copyDelete = null;
        });
      }
    }
    await _loadCopies(kind);
  }

  // ── 收到的别的设备的备份（本机当互联 host）─────────────────────────

  Future<void> _loadReceived() async {
    List<ReceivedDeviceBackupGroup> groups;
    try {
      groups = await _host.listReceivedBackups();
    } catch (e, st) {
      // 收件箱读不了不挡本机还原点；这一节只是不出现。
      ErrorLogService.instance.log('RestorePointsPage.listReceived', e, st);
      groups = const <ReceivedDeviceBackupGroup>[];
    }
    if (!mounted) return;
    setState(() {
      _received = groups;
      final ({String device, String? id})? pending = _receivedDelete;
      if (pending != null &&
          !groups.any(
            (ReceivedDeviceBackupGroup g) =>
                g.deviceKey == pending.device &&
                (pending.id == null ||
                    g.copies.any(
                      (ReceivedDeviceBackup c) => c.id == pending.id,
                    )),
          )) {
        _receivedDelete = null;
      }
    });
  }

  void _openReceivedDelete(String device, {String? id}) {
    setState(() {
      _closePanelState();
      _copyDelete = null;
      _receivedDelete = (device: device, id: id);
    });
    _focusPanelSoon();
  }

  Future<void> _deleteReceived(String device, {String? id}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _host.deleteReceivedBackup(device, id: id);
    } catch (e, st) {
      ErrorLogService.instance.log('RestorePointsPage.deleteReceived', e, st);
      FushiToast.show(
        msg: t.storage_entry_delete_failed(reason: autoBackupErrorText(e)),
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _receivedDelete = null;
        });
      }
    }
    await _loadReceived();
  }

  Future<void> _exportReceived(ReceivedDeviceBackup copy) async {
    // 连点 / 别的动作在跑：不叠第二个保存框。
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final bool done = await _host.exportReceivedBackup(copy);
      if (done) {
        FushiToast.show(
          msg: t.restore_points_export_done,
          severity: ToastSeverity.success,
        );
      }
    } catch (e, st) {
      ErrorLogService.instance.log('RestorePointsPage.exportReceived', e, st);
      FushiToast.show(
        msg: t.restore_points_export_failed(reason: friendlySyncErrorDetail(e)),
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── 还原点：行内确认面板 ─────────────────────────────────────────

  void _closePanelState() {
    _openId = null;
    _openKind = null;
    _previewLoading = false;
    _previewError = null;
    _preview = null;
  }

  void _closePanel() => setState(_closePanelState);

  void _focusPanelSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _panelFocus.context != null) _panelFocus.requestFocus();
    });
  }

  void _openPanel(RestorePointEntry entry, _PanelKind kind) {
    setState(() {
      _closePanelState();
      _copyDelete = null;
      _receivedDelete = null;
      _openId = entry.id;
      _openKind = kind;
      _previewLoading = kind == _PanelKind.fill;
    });
    if (kind == _PanelKind.fill) {
      unawaited(_loadPreview(entry));
    } else {
      _focusPanelSoon();
    }
  }

  Future<void> _loadPreview(RestorePointEntry entry) async {
    OverwriteSnapshotPreview? preview;
    Object? error;
    try {
      preview = await _host.previewFillIn(entry);
    } catch (e, st) {
      ErrorLogService.instance.log('RestorePointsPage.preview', e, st);
      error = e;
    }
    if (!mounted || _openId != entry.id || _openKind != _PanelKind.fill) {
      return;
    }
    setState(() {
      _previewLoading = false;
      _preview = preview;
      _previewError = error;
    });
    _focusPanelSoon();
  }

  Future<void> _confirm(RestorePointEntry entry) async {
    final _PanelKind? kind = _openKind;
    if (kind == null || _busy) return;
    switch (kind) {
      case _PanelKind.delete:
        try {
          _host.deleteEntry(entry);
        } on FileSystemException catch (e) {
          FushiToast.show(
            msg: t.storage_entry_delete_failed(
              reason: e.osError?.message ?? e.message,
            ),
            severity: ToastSeverity.error,
          );
        }
        _closePanel();
        await _load();
      case _PanelKind.fill:
        setState(() => _busy = true);
        try {
          // 遮罩、关库、关库后的成败提示与重启都在里面；关库之前的失败（有备份在导出、从
          // zip 解主库失败）抛到这里，app 照常可用。
          await _host.fillIn(entry);
        } catch (e, st) {
          ErrorLogService.instance.log('RestorePointsPage.fillIn', e, st);
          FushiToast.show(
            msg: t.restore_points_fill_failed(
              reason: friendlySyncErrorDetail(e),
            ),
            severity: ToastSeverity.error,
          );
        } finally {
          if (mounted) setState(() => _busy = false);
        }
      case _PanelKind.replace:
        setState(() => _busy = true);
        try {
          await _host.replace(entry);
        } catch (e, st) {
          // 操作前还原点没拍成 / 有备份在跑：什么都没替换。
          ErrorLogService.instance.log('RestorePointsPage.replace', e, st);
          FushiToast.show(
            msg: t.restore_points_replace_not_started(
              reason: e is NotEnoughSpaceException
                  ? autoBackupErrorText(e)
                  : friendlySyncErrorDetail(e),
            ),
            severity: ToastSeverity.error,
          );
        } finally {
          if (mounted) setState(() => _busy = false);
        }
    }
  }

  Future<void> _export(RestorePointEntry entry) async {
    setState(() => _busy = true);
    try {
      final bool done = await _host.export(entry);
      if (done) {
        FushiToast.show(
          msg: t.restore_points_export_done,
          severity: ToastSeverity.success,
        );
      }
    } catch (e, st) {
      ErrorLogService.instance.log('RestorePointsPage.export', e, st);
      FushiToast.show(
        msg: t.restore_points_export_failed(reason: friendlySyncErrorDetail(e)),
        severity: ToastSeverity.error,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ── 孤儿目录 ─────────────────────────────────────────────────────

  Future<void> _restoreOrphans(List<RecoverableOrphanBook> books) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.storage_recovery_orphans_section,
      message: t.storage_recovery_orphans_confirm_body(n: books.length),
      confirmLabel: t.storage_recovery_orphans_restore_one,
      icon: FushiIcons.restoreBackup,
    );
    if (!confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      final OrphanBookRestoreResult result = await _recovery!.restore(books);
      for (final MapEntry<String, String> f in result.failures.entries) {
        ErrorLogService.instance.logDiagnostic(
          'RestorePointsPage.restoreOrphan',
          '${f.key}: ${f.value}',
        );
      }
      FushiToast.show(
        msg: t.storage_recovery_orphans_result(
          ok: result.restored.length,
          failed: result.failures.length,
        ),
        severity: result.failures.isEmpty
            ? ToastSeverity.success
            : ToastSeverity.warning,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    await _load();
  }

  Future<void> _deleteOrphan(UnrecoverableOrphanDirectory dir) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.storage_recovery_delete_folder,
      message: t.storage_recovery_delete_folder_confirm(
        name: dir.name,
        size: formatStorageBytes(dir.sizeBytes),
      ),
      confirmLabel: t.storage_recovery_delete_folder,
      icon: FushiIcons.delete,
      destructive: true,
    );
    if (!confirmed) return;
    try {
      await _recovery!.deleteDirectory(dir.directory);
    } catch (e) {
      FushiToast.show(
        msg: t.storage_entry_delete_failed(reason: '$e'),
        severity: ToastSeverity.error,
      );
    }
    await _load();
  }

  // ── 文案 ────────────────────────────────────────────────────────

  static String _orphanKindLabel(OrphanBookKind kind) => switch (kind) {
    OrphanBookKind.epub => t.storage_recovery_kind_epub,
    OrphanBookKind.manga => t.storage_recovery_kind_manga,
    OrphanBookKind.pdf => t.storage_recovery_kind_pdf,
  };

  static IconData _orphanKindIcon(OrphanBookKind kind) => switch (kind) {
    OrphanBookKind.manga => FushiIcons.manga,
    OrphanBookKind.epub || OrphanBookKind.pdf => FushiIcons.books,
  };

  /// 不可恢复原因的界面文案（纯函数，测试用）。
  @visibleForTesting
  static String issueLabel(UnrecoverableOrphanDirectory dir) =>
      switch (dir.issue) {
        OrphanBookIssue.emptyDirectory => t.storage_recovery_issue_empty,
        OrphanBookIssue.unrecognizedContent =>
          t.storage_recovery_issue_unrecognized,
        OrphanBookIssue.invalidBookKey => t.storage_recovery_issue_invalid_key,
        OrphanBookIssue.legacyNumericDirectory =>
          t.storage_recovery_issue_legacy_numeric,
        OrphanBookIssue.duplicateSuffixDirectory =>
          t.storage_recovery_issue_duplicate_suffix,
        OrphanBookIssue.onlineManga => t.storage_recovery_issue_online_manga,
        OrphanBookIssue.unreadable => t.storage_recovery_issue_unreadable(
          detail: dir.detail ?? '',
        ),
      };

  static String _entryDetails(
    RestorePointEntry entry, {
    bool alsoInFolder = false,
    bool alsoInCloud = false,
    bool alsoOnServer = false,
  }) {
    final String? version = entry.point?.appVersion;
    final int? schema = entry.schema;
    final String contents = restorePointContentsLabel(entry);
    final String? device = entry.point?.deviceName;
    return <String>[
      '${FushiTimeFormat.dateHourMinute(entry.createdAt)} · '
          '${formatStorageBytes(entry.sizeBytes)}',
      <String>[
        if (version != null && version.isNotEmpty)
          t.restore_points_app_version(version: version),
        if (schema != null && schema > 0) t.restore_points_schema(n: schema),
      ].join(' · '),
      contents,
      if (device != null) t.restore_points_folder_from_device(device: device),
      if (alsoInFolder) t.restore_points_folder_also,
      if (alsoInCloud) t.restore_points_cloud_also,
      if (alsoOnServer) t.restore_points_server_also,
      if (!entry.schemaSupported) t.restore_points_too_new,
    ].where((String line) => line.isNotEmpty).join('\n');
  }

  // ── 视图 ────────────────────────────────────────────────────────

  Widget _sectionTitle(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(left: 4, top: 4),
    child: Text(text, style: context.fushiType.titleSmallEmphasized),
  );

  Widget _hint(String text) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: Text(text),
  );

  Widget _pressable({required Widget child}) => FushiPressScale(child: child);

  Widget _panelButtons(
    RestorePointEntry entry, {
    required bool canConfirm,
    bool destructive = false,
  }) {
    final String id = entry.id;
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        if (canConfirm)
          _pressable(
            child: FushiFilledButton.icon(
              key: ValueKey<String>('restore-point-confirm-$id'),
              focusNode: _panelFocus,
              onPressed: _busy ? null : () => unawaited(_confirm(entry)),
              icon: FushiIcon(
                destructive ? FushiIcons.delete : FushiIcons.restoreBackup,
              ),
              label: Text(t.restore_points_confirm),
            ),
          ),
        _pressable(
          child: FushiTextButton(
            key: ValueKey<String>('restore-point-cancel-$id'),
            focusNode: canConfirm ? null : _panelFocus,
            onPressed: _busy ? null : _closePanel,
            child: Text(t.cancel),
          ),
        ),
      ],
    );
  }

  Widget _panel(RestorePointEntry entry) {
    switch (_openKind!) {
      case _PanelKind.delete:
        return FushiInlineNotice(
          key: ValueKey<String>('restore-point-panel-${entry.id}'),
          severity: FushiNoticeSeverity.warning,
          title: t.restore_points_action_delete,
          message: t.restore_points_delete_body,
          actionsInline: false,
          actions: <Widget>[
            _panelButtons(entry, canConfirm: true, destructive: true),
          ],
        );
      case _PanelKind.replace:
        final List<BackupCategory> missing = restorePointMissingCategories(
          entry,
        );
        final bool fullDatabase = entry.point?.fullDatabase == true;
        final List<BackupCategory> leftAlone = restorePointFilesLeftAlone(
          entry,
        );
        return FushiInlineNotice(
          key: ValueKey<String>('restore-point-panel-${entry.id}'),
          severity: FushiNoticeSeverity.warning,
          title: t.restore_points_action_replace,
          message: <String>[
            t.restore_points_replace_body(
              date: FushiTimeFormat.dateHourMinute(entry.createdAt),
            ),
            if (fullDatabase) t.restore_points_replace_full_db,
            if (leftAlone.isNotEmpty)
              t.restore_points_replace_files_kept(
                categories: leftAlone.map(backupCategoryLabel).join('、'),
              ),
            if (missing.isNotEmpty)
              t.restore_points_replace_removed(
                categories: missing.map(backupCategoryLabel).join('、'),
              ),
          ].join('\n\n'),
          actionsInline: false,
          actions: <Widget>[_panelButtons(entry, canConfirm: true)],
        );
      case _PanelKind.fill:
        if (_previewLoading) {
          return FushiInlineNotice(
            key: ValueKey<String>('restore-point-panel-${entry.id}'),
            title: t.restore_points_action_fill,
            message: t.restore_points_fill_loading,
            trailing: const SizedBox.square(
              dimension: 20,
              child: FushiCircularProgressIndicator(strokeWidth: 2),
            ),
            actionsInline: false,
            actions: <Widget>[_panelButtons(entry, canConfirm: false)],
          );
        }
        final Object? error = _previewError;
        if (error != null) {
          return FushiInlineNotice(
            key: ValueKey<String>('restore-point-panel-${entry.id}'),
            severity: FushiNoticeSeverity.error,
            title: t.restore_points_action_fill,
            message: t.restore_points_fill_preview_failed(
              reason: friendlySyncErrorDetail(error),
            ),
            actionsInline: false,
            actions: <Widget>[_panelButtons(entry, canConfirm: false)],
          );
        }
        final OverwriteSnapshotPreview? preview = _preview;
        if (preview == null || !preview.hasRestorableContent) {
          return FushiInlineNotice(
            key: ValueKey<String>('restore-point-panel-${entry.id}'),
            title: t.restore_points_action_fill,
            message: t.restore_points_fill_nothing,
            actionsInline: false,
            actions: <Widget>[_panelButtons(entry, canConfirm: false)],
          );
        }
        final List<OverwriteSnapshotBook> noFiles = preview.booksWithoutFiles;
        return FushiInlineNotice(
          key: ValueKey<String>('restore-point-panel-${entry.id}'),
          title: t.restore_points_action_fill,
          message: <String>[
            t.restore_points_fill_missing(
              books: preview.restorableBooks.length,
              videos: preview.missingVideoCount,
            ),
            if (noFiles.isNotEmpty)
              t.restore_points_fill_files_missing(
                titles: noFiles
                    .map((OverwriteSnapshotBook b) => b.title)
                    .join('、'),
              ),
            t.restore_points_fill_confirm_body,
          ].join('\n\n'),
          actionsInline: false,
          actions: <Widget>[_panelButtons(entry, canConfirm: true)],
        );
    }
  }

  Widget _entryActions(RestorePointEntry entry) {
    final String id = entry.id;
    final bool exportable = restorePointExportSource(entry) != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: <Widget>[
          if (entry.canFillIn)
            _pressable(
              child: FushiFilledButton.tonalIcon(
                key: ValueKey<String>('restore-point-fill-$id'),
                onPressed: _busy
                    ? null
                    : () => _openPanel(entry, _PanelKind.fill),
                icon: const FushiIcon(FushiIcons.merge),
                label: Text(t.restore_points_action_fill),
              ),
            ),
          if (entry.canReplace)
            _pressable(
              child: FushiOutlinedButton.icon(
                key: ValueKey<String>('restore-point-replace-$id'),
                onPressed: _busy
                    ? null
                    : () => _openPanel(entry, _PanelKind.replace),
                icon: const FushiIcon(FushiIcons.restoreBackup),
                label: Text(t.restore_points_action_replace),
              ),
            ),
          if (exportable)
            _pressable(
              child: FushiOutlinedButton.icon(
                key: ValueKey<String>('restore-point-export-$id'),
                onPressed: _busy ? null : () => unawaited(_export(entry)),
                icon: const FushiIcon(FushiIcons.share),
                label: Text(t.restore_points_action_export),
              ),
            ),
          _pressable(
            child: FushiTextButton.icon(
              key: ValueKey<String>('restore-point-delete-$id'),
              onPressed: _busy
                  ? null
                  : () => _openPanel(entry, _PanelKind.delete),
              icon: const FushiIcon(FushiIcons.delete),
              label: Text(t.restore_points_action_delete),
            ),
          ),
        ],
      ),
    );
  }

  Widget _entryCard(RestorePointEntry entry) {
    final bool open = _openId == entry.id && _openKind != null;
    return FushiGroupedList(
      key: ValueKey<String>('restore-point-${entry.id}'),
      children: <Widget>[
        FushiListItem(
          leading: FushiIcon(_kindIcon(entry)),
          title: Text(restorePointKindLabel(entry)),
          subtitle: Text(
            _entryDetails(
              entry,
              alsoInFolder: _alsoIn(AutoBackupMirrorKind.folder, entry.id),
              alsoInCloud: _alsoIn(AutoBackupMirrorKind.cloud, entry.id),
              alsoOnServer: _alsoIn(AutoBackupMirrorKind.server, entry.id),
            ),
          ),
          subtitleMaxLines: 7,
        ),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: AlignmentDirectional.topStart,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _entryActions(entry),
              if (open)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: _panel(entry),
                ),
            ],
          ),
        ),
      ],
    );
  }

  List<Widget> _restorePointSection(BuildContext context) {
    return <Widget>[
      _sectionTitle(context, t.restore_points_title),
      _hint(_entries.isEmpty ? t.restore_points_empty : t.restore_points_hint),
      for (final RestorePointEntry entry in _entries) _entryCard(entry),
    ];
  }

  /// 副本行与按钮的键名段：文件夹 `folder`、云端 `cloud`、服务器 `server`（`restore-point-<段>-<id>` 等）。
  static String _copiesKey(AutoBackupMirrorKind kind) => switch (kind) {
    AutoBackupMirrorKind.folder => 'folder',
    AutoBackupMirrorKind.cloud => 'cloud',
    AutoBackupMirrorKind.server => 'server',
  };

  /// 本机这一行在副本目标 [kind] 里也有一份。
  bool _alsoIn(AutoBackupMirrorKind kind, String id) =>
      _copies[kind]!.listing?.points.any(
        (MirroredRestorePoint c) => c.id == id,
      ) ??
      false;

  Widget _copyCard(MirroredRestorePoint copy, AutoBackupMirrorKind kind) {
    final RestorePointEntry entry = _mirrorCopyEntry(copy);
    final String id = copy.id;
    final String k = _copiesKey(kind);
    final ({AutoBackupMirrorKind kind, String id})? pending = _copyDelete;
    final bool deleting =
        pending != null && pending.kind == kind && pending.id == id;
    return FushiGroupedList(
      key: ValueKey<String>('restore-point-$k-$id'),
      children: <Widget>[
        FushiListItem(
          leading: FushiIcon(switch (kind) {
            AutoBackupMirrorKind.folder => FushiIcons.folder,
            AutoBackupMirrorKind.cloud => FushiIcons.cloud,
            AutoBackupMirrorKind.server => FushiIcons.devices,
          }),
          title: Text(restorePointKindLabel(entry)),
          subtitle: Text(_entryDetails(entry)),
          subtitleMaxLines: 7,
        ),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: AlignmentDirectional.topStart,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    _pressable(
                      child: FushiFilledButton.tonalIcon(
                        key: ValueKey<String>('restore-point-$k-copy-$id'),
                        onPressed: _busy || !entry.schemaSupported
                            ? null
                            : () => unawaited(_copyToDevice(copy, kind)),
                        icon: const FushiIcon(FushiIcons.download),
                        label: Text(t.restore_points_folder_action_copy),
                      ),
                    ),
                    // 服务器上别的设备的副本只有服务器管理员能删（host 拒绝已配对设备写别人的设备目录）：
                    // 这里只给取回，不给删。
                    if (kind != AutoBackupMirrorKind.server || copy.inOwnSlot)
                      _pressable(
                        child: FushiTextButton.icon(
                          key: ValueKey<String>('restore-point-$k-delete-$id'),
                          onPressed: _busy
                              ? null
                              : () => _openCopyDelete(copy, kind),
                          icon: const FushiIcon(FushiIcons.delete),
                          label: Text(t.restore_points_action_delete),
                        ),
                      ),
                  ],
                ),
              ),
              if (deleting)
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  child: FushiInlineNotice(
                    key: ValueKey<String>('restore-point-$k-panel-$id'),
                    severity: FushiNoticeSeverity.warning,
                    title: t.restore_points_action_delete,
                    message: switch (kind) {
                      AutoBackupMirrorKind.folder =>
                        t.restore_points_folder_delete_body,
                      AutoBackupMirrorKind.cloud =>
                        t.restore_points_cloud_delete_body,
                      AutoBackupMirrorKind.server =>
                        t.restore_points_server_delete_body,
                    },
                    actionsInline: false,
                    actions: <Widget>[
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: <Widget>[
                          _pressable(
                            child: FushiFilledButton.icon(
                              key: ValueKey<String>(
                                'restore-point-$k-confirm-$id',
                              ),
                              focusNode: _panelFocus,
                              onPressed: _busy
                                  ? null
                                  : () => unawaited(_deleteCopy(copy, kind)),
                              icon: const FushiIcon(FushiIcons.delete),
                              label: Text(t.restore_points_confirm),
                            ),
                          ),
                          _pressable(
                            child: FushiTextButton(
                              key: ValueKey<String>(
                                'restore-point-$k-cancel-$id',
                              ),
                              onPressed: _busy
                                  ? null
                                  : () => setState(() => _copyDelete = null),
                              child: Text(t.cancel),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 副本目标那一节（第三期）：用户文件夹（移动端）/ 云端（已配置的同步服务）。本机没有的副本可
  /// 「复制到本机」/ 删除；打不开时只在这一节说明原因。
  List<Widget> _copiesSection(BuildContext context, AutoBackupMirrorKind kind) {
    final _CopiesState state = _copies[kind]!;
    final String? label = state.label;
    if (label == null) return const <Widget>[];
    final MirrorFolderListing? listing = state.listing;
    final Object? error = state.error;
    final String k = _copiesKey(kind);
    final bool remote = kind.remote;
    final List<MirroredRestorePoint> copies = listing == null
        ? const <MirroredRestorePoint>[]
        : restorePointFolderOnlyCopies(
            listing,
            _entries.map((RestorePointEntry e) => e.id),
          );
    return <Widget>[
      _sectionTitle(context, switch (kind) {
        AutoBackupMirrorKind.folder => t.restore_points_folder_section,
        AutoBackupMirrorKind.cloud => t.restore_points_cloud_section,
        AutoBackupMirrorKind.server => t.restore_points_server_section,
      }),
      if (error != null)
        FushiInlineNotice(
          key: ValueKey<String>('restore-point-$k-error'),
          severity: FushiNoticeSeverity.error,
          message: switch (kind) {
            AutoBackupMirrorKind.folder => t.restore_points_folder_failed(
              reason: autoBackupErrorText(error),
            ),
            AutoBackupMirrorKind.cloud => t.restore_points_cloud_failed(
              reason: autoBackupErrorText(error),
            ),
            AutoBackupMirrorKind.server => t.restore_points_server_failed(
              reason: autoBackupErrorText(error),
            ),
          },
        )
      else if (listing == null && state.loading)
        const Center(child: FushiCircularProgressIndicator())
      else if (listing == null && remote)
        // 云端 / 服务器副本开着、但同步服务没登录 / 没有互联服务器（宿主给不出目标）。
        FushiInlineNotice(
          key: ValueKey<String>('restore-point-$k-unavailable'),
          message: kind == AutoBackupMirrorKind.server
              ? t.restore_points_server_unavailable
              : t.restore_points_cloud_unavailable,
        )
      else if (listing != null) ...<Widget>[
        _hint(switch ((kind, copies.isEmpty)) {
          (AutoBackupMirrorKind.folder, true) => t.restore_points_folder_empty,
          (AutoBackupMirrorKind.folder, false) => t.restore_points_folder_hint(
            folder: label,
          ),
          (AutoBackupMirrorKind.cloud, true) => t.restore_points_cloud_empty,
          (AutoBackupMirrorKind.cloud, false) => t.restore_points_cloud_hint(
            service: label,
          ),
          (AutoBackupMirrorKind.server, true) => t.restore_points_server_empty,
          (AutoBackupMirrorKind.server, false) => t.restore_points_server_hint(
            server: label,
          ),
        }),
        if (!remote && listing.notDownloaded > 0)
          FushiInlineNotice(
            key: const ValueKey<String>('restore-point-folder-not-downloaded'),
            message: t.restore_points_folder_not_downloaded(
              n: listing.notDownloaded,
            ),
          ),
        for (final MirroredRestorePoint copy in copies) _copyCard(copy, kind),
      ],
    ];
  }

  /// 收到的备份的行内删除确认（删一份 / 删整台设备共用）。
  Widget _receivedDeletePanel({
    required String keySuffix,
    required String title,
    required String message,
    required VoidCallback onConfirm,
  }) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
    child: FushiInlineNotice(
      key: ValueKey<String>('restore-point-received-panel-$keySuffix'),
      severity: FushiNoticeSeverity.warning,
      title: title,
      message: message,
      actionsInline: false,
      actions: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            _pressable(
              child: FushiFilledButton.icon(
                key: ValueKey<String>(
                  'restore-point-received-confirm-$keySuffix',
                ),
                focusNode: _panelFocus,
                onPressed: _busy ? null : onConfirm,
                icon: const FushiIcon(FushiIcons.delete),
                label: Text(t.restore_points_confirm),
              ),
            ),
            _pressable(
              child: FushiTextButton(
                key: ValueKey<String>(
                  'restore-point-received-cancel-$keySuffix',
                ),
                onPressed: _busy
                    ? null
                    : () => setState(() => _receivedDelete = null),
                child: Text(t.cancel),
              ),
            ),
          ],
        ),
      ],
    ),
  );

  /// 收到的一份备份的说明：时间 · 大小、版本 · schema、内容。
  static String _receivedCopyDetails(ReceivedDeviceBackup copy) {
    final RestorePoint point = copy.point;
    final RestorePointEntry entry = RestorePointEntry(
      id: copy.id,
      source: RestorePointEntrySource.store,
      path: point.directory,
      createdAt: point.createdAt.toLocal(),
      sizeBytes: copy.bytes,
      point: point,
      schema: point.fromSchema,
    );
    final String? version = point.appVersion;
    final int schema = point.fromSchema;
    return <String>[
      '${FushiTimeFormat.dateHourMinute(entry.createdAt)} · '
          '${formatStorageBytes(copy.bytes)}',
      <String>[
        if (version != null && version.isNotEmpty)
          t.restore_points_app_version(version: version),
        if (schema > 0) t.restore_points_schema(n: schema),
      ].join(' · '),
      restorePointContentsLabel(entry),
    ].where((String line) => line.isNotEmpty).join('\n');
  }

  /// 设备的显示名：元数据里的设备名，没有时「未命名设备（键的前 8 位）」。
  static String _receivedDeviceName(ReceivedDeviceBackupGroup group) {
    final String? name = group.deviceName;
    if (name != null && name.isNotEmpty) return name;
    final String key = group.deviceKey;
    return t.restore_points_received_unnamed_device(
      key: key.length > 8 ? key.substring(0, 8) : key,
    );
  }

  Widget _receivedCopyRow(String device, ReceivedDeviceBackup copy) {
    final String id = copy.id;
    final String k = '$device-$id';
    final ({String device, String? id})? pending = _receivedDelete;
    final bool deleting =
        pending != null && pending.device == device && pending.id == id;
    return Column(
      key: ValueKey<String>('restore-point-received-$k'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        FushiListItem(
          leading: const FushiIcon(FushiIcons.schedule),
          title: Text(t.restore_points_kind_scheduled),
          subtitle: Text(_receivedCopyDetails(copy)),
          subtitleMaxLines: 5,
        ),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: AlignmentDirectional.topStart,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    _pressable(
                      child: FushiOutlinedButton.icon(
                        key: ValueKey<String>(
                          'restore-point-received-export-$k',
                        ),
                        onPressed: _busy
                            ? null
                            : () => unawaited(_exportReceived(copy)),
                        icon: const FushiIcon(FushiIcons.share),
                        label: Text(t.restore_points_action_export),
                      ),
                    ),
                    _pressable(
                      child: FushiTextButton.icon(
                        key: ValueKey<String>(
                          'restore-point-received-delete-$k',
                        ),
                        onPressed: _busy
                            ? null
                            : () => _openReceivedDelete(device, id: id),
                        icon: const FushiIcon(FushiIcons.delete),
                        label: Text(t.restore_points_action_delete),
                      ),
                    ),
                  ],
                ),
              ),
              if (deleting)
                _receivedDeletePanel(
                  keySuffix: k,
                  title: t.restore_points_action_delete,
                  message: t.restore_points_received_delete_body,
                  onConfirm: () => unawaited(_deleteReceived(device, id: id)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _receivedDeviceCard(ReceivedDeviceBackupGroup group) {
    final String device = group.deviceKey;
    final String name = _receivedDeviceName(group);
    final int? newest = group.newestAtMs;
    final ({String device, String? id})? pending = _receivedDelete;
    final bool deletingAll =
        pending != null && pending.device == device && pending.id == null;
    return FushiGroupedList(
      key: ValueKey<String>('restore-point-received-device-$device'),
      children: <Widget>[
        FushiListItem(
          leading: const FushiIcon(FushiIcons.devices),
          title: Text(name),
          subtitle: Text(
            <String>[
              t.restore_points_received_device_summary(
                n: group.copies.length,
                size: formatStorageBytes(group.totalBytes),
                date: newest == null
                    ? '-'
                    : FushiTimeFormat.dateHourMinute(
                        DateTime.fromMillisecondsSinceEpoch(newest),
                      ),
              ),
              if (group.incomplete > 0)
                t.restore_points_received_incomplete(n: group.incomplete),
            ].join('\n'),
          ),
          subtitleMaxLines: 3,
        ),
        for (final ReceivedDeviceBackup copy in group.copies)
          _receivedCopyRow(device, copy),
        FushiAnimatedSize(
          duration: fushiMotionDuration(context, FushiMotion.medium),
          curve: FushiMotion.standard,
          alignment: AlignmentDirectional.topStart,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _pressable(
                    child: FushiTextButton.icon(
                      key: ValueKey<String>(
                        'restore-point-received-delete-device-$device',
                      ),
                      onPressed: _busy
                          ? null
                          : () => _openReceivedDelete(device),
                      icon: const FushiIcon(FushiIcons.delete),
                      label: Text(t.restore_points_received_delete_device),
                    ),
                  ),
                ),
              ),
              if (deletingAll)
                _receivedDeletePanel(
                  keySuffix: device,
                  title: t.restore_points_received_delete_device,
                  message: t.restore_points_received_delete_device_body(
                    device: name,
                  ),
                  onConfirm: () => unawaited(_deleteReceived(device)),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 「从其他设备收到的备份」（第五期）：本机当过互联 host、别的设备把还原点复制过来时才出现（host
  /// 此刻关着也照样列出，留下的可清理）。只能导出 / 删除，不在这里恢复：那是原设备的数据，只能在原
  /// 设备上恢复。
  List<Widget> _receivedSection(BuildContext context) {
    if (_received.isEmpty) return const <Widget>[];
    return <Widget>[
      _sectionTitle(context, t.restore_points_received_section),
      _hint(t.restore_points_received_hint),
      for (final ReceivedDeviceBackupGroup group in _received)
        _receivedDeviceCard(group),
    ];
  }

  List<Widget> _orphanSection(BuildContext context) {
    final OrphanBookScan? scan = _scan;
    if (scan == null) return const <Widget>[];
    final List<RecoverableOrphanBook> books = scan.recoverable;
    return <Widget>[
      _sectionTitle(context, t.storage_recovery_orphans_section),
      _hint(
        books.isEmpty
            ? t.storage_recovery_orphans_empty
            : t.storage_recovery_orphans_hint,
      ),
      if (books.isNotEmpty) ...<Widget>[
        FushiGroupedList(
          children: <Widget>[
            for (int i = 0; i < books.length; i++)
              FushiStaggeredEntrance(
                key: ValueKey<String>('orphan-${books[i].bookKey}'),
                index: i,
                child: FushiListItem(
                  leading: FushiIcon(_orphanKindIcon(books[i].kind)),
                  title: Text(books[i].title),
                  subtitle: Text(
                    <String>[
                      _orphanKindLabel(books[i].kind),
                      if (books[i].previouslyDeleted)
                        t.storage_recovery_orphans_previously_deleted,
                    ].join(' · '),
                  ),
                  trailing: _pressable(
                    child: FushiTextButton(
                      onPressed: _busy
                          ? null
                          : () => unawaited(
                              _restoreOrphans(<RecoverableOrphanBook>[
                                books[i],
                              ]),
                            ),
                      child: Text(t.storage_recovery_orphans_restore_one),
                    ),
                  ),
                ),
              ),
          ],
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: _pressable(
            child: FushiFilledButton.icon(
              key: const ValueKey<String>('library-recovery-orphans-all'),
              onPressed: _busy ? null : () => unawaited(_restoreOrphans(books)),
              icon: _busy
                  ? const SizedBox.square(
                      dimension: 18,
                      child: FushiCircularProgressIndicator(strokeWidth: 2),
                    )
                  : const FushiIcon(FushiIcons.restoreBackup),
              label: Text(
                t.storage_recovery_orphans_restore_all(n: books.length),
              ),
            ),
          ),
        ),
      ],
      if (scan.unrecoverable.isNotEmpty) ...<Widget>[
        _sectionTitle(context, t.storage_recovery_unrecoverable_section),
        FushiGroupedList(
          children: <Widget>[
            for (int i = 0; i < scan.unrecoverable.length; i++)
              FushiStaggeredEntrance(
                key: ValueKey<String>(
                  'unrecoverable-${scan.unrecoverable[i].name}',
                ),
                index: books.length + i,
                child: FushiListItem(
                  leading: const FushiIcon(FushiIcons.warning),
                  title: Text(scan.unrecoverable[i].name),
                  subtitle: Text(
                    '${issueLabel(scan.unrecoverable[i])} · '
                    '${formatStorageBytes(scan.unrecoverable[i].sizeBytes)}',
                  ),
                  subtitleMaxLines: 3,
                  trailing: FushiIconButtonControl(
                    tooltip: t.storage_recovery_delete_folder,
                    icon: const FushiIcon(FushiIcons.delete),
                    onPressed: _busy
                        ? null
                        : () => unawaited(_deleteOrphan(scan.unrecoverable[i])),
                  ),
                ),
              ),
          ],
        ),
      ],
    ];
  }

  Widget _buildBody(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final double gutter = tokens.spacing.page;
    if (_loading && _entries.isEmpty && _scan == null) {
      return const Center(child: FushiCircularProgressIndicator());
    }
    final Object? error = _loadError;
    if (error != null) {
      return SafeArea(
        bottom: false,
        child: Center(
          child: FushiPlaceholderMessage(
            icon: FushiIcons.error,
            tone: FushiPlaceholderTone.error,
            message: t.error_load_failed,
            detail: '$error',
            action: FushiFilledButton.tonalIcon(
              onPressed: () => unawaited(_load()),
              icon: const FushiIcon(FushiIcons.refresh),
              label: Text(t.retry),
            ),
          ),
        ),
      );
    }
    final List<Widget> orphans = _orphanSection(context);
    final List<Widget> received = _receivedSection(context);
    final List<Widget> sections = <Widget>[
      ..._restorePointSection(context),
      for (final AutoBackupMirrorKind kind in AutoBackupMirrorKind.values)
        if (_copiesSection(context, kind) case final List<Widget> copies
            when copies.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          ...copies,
        ],
      if (received.isNotEmpty) ...<Widget>[
        const SizedBox(height: 8),
        ...received,
      ],
      if (orphans.isNotEmpty) ...<Widget>[
        const SizedBox(height: 8),
        ...orphans,
      ],
    ];
    return FushiEntranceScope(
      child: ListView.separated(
        padding: withBottomSafeInset(
          context,
          EdgeInsets.fromLTRB(
            gutter,
            8 + MediaQuery.paddingOf(context).top,
            gutter,
            tokens.spacing.section,
          ),
        ),
        itemCount: sections.length,
        separatorBuilder: (BuildContext context, int index) =>
            const SizedBox(height: 12),
        itemBuilder: fushiStaggeredItemBuilder(
          (BuildContext context, int index) => sections[index],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return FushiPageScaffold(
      title: t.restore_points_title,
      actions: <Widget>[
        FushiIconButton(
          icon: FushiIcons.refresh,
          tooltip: t.retry,
          enabled: !_busy && !_loading,
          onTap: () => unawaited(_load()),
        ),
      ],
      body: Builder(builder: _buildBody),
    );
  }
}
