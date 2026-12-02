import 'dart:async';
import 'dart:io';

import 'package:external_path/external_path.dart';
import 'package:material_ui/material_ui.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/migration/migration_exporter.dart';
import 'package:fushi/src/migration/migration_importer.dart';
import 'package:fushi/src/migration/migration_readonly.dart';
import 'package:fushi/src/migration/migration_target_channel.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/sync/backup_service.dart';
import 'package:fushi/src/sync/sync_settings_schema.dart'
    show backupImportRestart;
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_placeholder_message.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart'
    show
        kLegacySchemaBridgeAppVersion,
        kLegacySchemaBridgeReleaseUrl,
        kMinSupportedSchemaVersion,
        PrefCodec,
        UnsupportedLegacySchemaException;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart' show LaunchMode, launchUrl;

/// 「从 Hibiki 导入」页（改名迁移计划 P2-2/P2-3，Fushi 侧）。
///
/// 扫描老包写下的中转目录 → 逐批校验（清单 sha256+size）→ 走
/// [BackupRestoreService.mergeRestoreBackup] 逐批合并（关库一次、批间不重启）→
/// 行数聚合校验 → 删除已导入批文件 → 重启。**任一批校验不符：保留文件、
/// 提示回老包重传、绝不进入卸载流程**。
///
/// 卸载引导（P2-3）在导入完成重启后的 dashboard banner 上：ACTION_DELETE 弹
/// 系统确认框，之后重新 getPackageInfo 复查——用户可能点了「取消」。
class MigrationImportPage extends StatefulWidget {
  const MigrationImportPage({super.key, required this.appModel});

  final AppModel appModel;

  @override
  State<MigrationImportPage> createState() => _MigrationImportPageState();
}

/// Fushi 侧「迁移导入已完成」标志（触发卸载引导 banner；与老包的只读标志
/// [kMigrationReadonlyPrefKey] 相互独立）。
const String kMigrationImportDonePrefKey = 'migration_import_done_v1';

/// 老包中转目录（`<共享 Documents>/Hibiki/migration`；与导出侧同一约定）。
Future<Directory> migrationTransferDir() async {
  final String documents = await ExternalPath.getExternalStoragePublicDirectory(
    ExternalPath.DIRECTORY_DOCUMENTS,
  );
  return Directory(p.join(documents, 'Hibiki', 'migration'));
}

class _MigrationImportPageState extends State<MigrationImportPage>
    with WidgetsBindingObserver {
  static const MigrationImporter _importer = MigrationImporter();
  static const MigrationTargetChannel _channel = MigrationTargetChannel();

  MigrationScanResult? _scan;
  bool _running = false;
  String? _status;
  String? _error;

  /// 本轮导入已被最低 schema 门槛拒绝（清单缺版本号、由 mergeRestoreBackup 按库
  /// 文件头判出来的情形）。与 [_hasLegacyBatch] 一起决定是否展示 v2.9.1 迁移指引。
  bool _legacyRejected = false;

  /// 扫描进度（校验哪一批 / 已完成几批）。11GB 库的全量 SHA-256 要好几分钟，
  /// 这段时间必须让用户看得见在动，否则和卡死没有区别。
  String? _scanningLabel;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_rescan());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 从系统授权页回来时自动重扫：这个权限只能跳设置页手动开，没有回调，
    // 不在 resume 复查的话用户开完权限回来还是那句「没权限」。
    if (state == AppLifecycleState.resumed &&
        !_running &&
        _scan?.storagePermissionGranted == false) {
      unawaited(_rescan());
    }
  }

  Future<void> _rescan() async {
    final Directory dir = await migrationTransferDir();
    final bool granted = await _channel.hasAllFilesAccess();
    if (!mounted) return;
    setState(() {
      _scan = null;
      _scanningLabel = granted ? '' : null;
    });
    final MigrationScanResult r = await _importer.scan(
      dir,
      permissionGranted: granted,
      onProgress: (MigrationBatch batch, int done, int total) {
        if (!mounted) return;
        setState(
          () => _scanningLabel = t.migration_import_verifying(
            batch: _batchLabel(batch),
            done: done + 1,
            total: total,
          ),
        );
      },
    );
    if (!mounted) return;
    setState(() {
      _scan = r;
      _scanningLabel = null;
    });
    // 校验不过是终止性结果，必须打断——只在列表里堆几行，用户等了几分钟
    // 校验之后看到的是一屏静默的红字，很容易以为还在跑。
    if (r.problems.isNotEmpty) await _showProblemsDialog(r);
  }

  /// 逐批问题的弹窗。列表仍留在页面上供反复查看。
  Future<void> _showProblemsDialog(MigrationScanResult scan) async {
    await showAppDialog<void>(
      context: context,
      builder: (BuildContext ctx) => FushiAlertDialog(
        icon: const FushiDialogHeroIcon(
          icon: FushiIcons.error,
          tone: FushiHeroTone.destructive,
        ),
        title: Text(t.migration_import_entry),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            for (final MapEntry<String, List<String>> e
                in scan.problems.entries) ...<Widget>[
              Text(
                t.migration_import_verify_failed(
                  batch: e.key,
                  detail: e.value.join('; '),
                ),
              ),
              const SizedBox(height: 8),
            ],
          ],
        ),
        actions: <Widget>[
          FushiTextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: Text(t.dialog_close),
          ),
        ],
      ),
    );
  }

  /// 跳系统授权页。回来后由 [didChangeAppLifecycleState] 复查并重扫。
  Future<void> _requestPermission() async {
    await _channel.requestAllFilesAccess();
  }

  String _batchLabel(MigrationBatch batch) => switch (batch) {
    MigrationBatch.core => t.migration_batch_core_label,
    MigrationBatch.dictionaries => t.backup_category_dictionary,
    MigrationBatch.books => t.backup_category_books,
    MigrationBatch.audiobooks => t.backup_category_audiobooks,
    MigrationBatch.fonts => t.backup_category_fonts,
    MigrationBatch.localAudio => t.backup_category_local_audio,
  };

  Future<void> _runImport() async {
    if (_running) return;
    final MigrationScanResult? scan = _scan;
    if (scan == null || scan.ready.isEmpty) return;
    // 最低 schema 门槛：清单里记着归档内库的 user_version。低于下限的老包本版本
    // 已无法升级，在关库 / 上遮罩之前就拒绝（活库零改动）。清单缺版本号时交给
    // mergeRestoreBackup 自己的文件头判定兜底。
    if (_hasLegacyBatch(scan)) {
      setState(() => _legacyRejected = true);
      return;
    }
    setState(() {
      _running = true;
      _error = null;
    });
    final AppModel appModel = widget.appModel;
    final Directory transferDir = await migrationTransferDir();
    try {
      // 与备份导入同一遮罩协议：上遮罩 → 等首帧 → 关库 → 逐批合并 → 重启。
      appModel.beginBackupImport();
      await WidgetsBinding.instance.endOfFrame;
      await appModel.closeDatabase();
      final String booksRoot = EngineStorageArea.epubBooks.pathUnder(
        appModel.appDirectory.path,
      );
      final String audiobooksRoot = EngineStorageArea.audiobooks.pathUnder(
        appModel.appDirectory.path,
      );
      final String fontsRoot = AppStorageArea.customFonts.pathUnder(
        appModel.appDirectory.path,
      );
      final String videosRoot = AppStorageArea.restoredVideos.pathUnder(
        appModel.appDirectory.path,
      );
      final String gameCoversRoot = AppStorageArea.gameCovers.pathUnder(
        appModel.appDirectory.path,
      );
      // 每批合并源（迁到当前 schema 的包内库副本）的行数：合并后校验的下限从这里来，
      // 不从清单来（清单是导出方按旧 schema 数的，见 aggregateExpectedCounts）。
      final List<Map<String, int>> mergeSourceCounts = <Map<String, int>>[];
      for (final MigrationImportBatch batch in scan.ready) {
        // **不能裸调 setState**：beginBackupImport() 上的是全屏遮罩，本页已被
        // 移出 widget 树（State 进入 defunct）。循环第一句就会抛
        // 「called after dispose」→ 落进下面的 catch → 2 秒后
        // System.exit 重启，于是 mergeRestoreBackup 一次都没被调用过——用户看到
        // 的是「校验全过、导入却瞬间失败、中转文件原封不动、库还是空的」。
        // 进度归遮罩管（reportBackupImportProgress 已在下面传给它）；本页的
        // _status 只在页面还活着时有意义。
        if (mounted) {
          setState(
            () => _status = t.migration_import_running(
              batch: _batchLabel(batch.batch),
            ),
          );
        }
        await BackupRestoreService.mergeRestoreBackup(
          dbDirectory: appModel.databaseDirectory.path,
          zipPath: batch.archivePath,
          dictionaryResourceDirectory:
              appModel.dictionaryResourceDirectory.path,
          booksRootDirectory: booksRoot,
          audiobooksRootDirectory: audiobooksRoot,
          fontsRootDirectory: fontsRoot,
          videosRootDirectory: videosRoot,
          gameCoversRootDirectory: gameCoversRoot,
          onProgress: appModel.reportBackupImportProgress,
          // 同机换包名：用户期望「一切原样搬过来」，而 merge 默认只搬内容、
          // 不搬设置（那是给「另一台设备的备份」用的语义）。不开这个开关，
          // 迁移完成后阅读器/视频/Anki/快捷键/界面/互联/同步后端全是默认值。
          adoptSourcePreferences: true,
          // 复习数据同理：同机换包名就是要把旧包的复习库整份搬过来（另一个复习库的认领 / 旧档案标识都是本人的），
          // 不确认的话内核对还没绑定的 profile 回「要确认」、复习数据一份都不落，用户却看到迁移成功。
          srsConfirmed: true,
          onSourceMigrated: (String migratedSourceDbPath) => mergeSourceCounts
              .add(MigrationImporter.countMergeSource(migratedSourceDbPath)),
        );
      }
      // 合并后聚合校验：逐表行数不得低于各批合并源的最大值。
      final Map<String, int> expected =
          MigrationImporter.aggregateExpectedCounts(mergeSourceCounts);
      // 合并导入落到的是活库 fushi.db。改名前的 legacy hibiki.db 已不再被改名：
      // 门槛以下的库（含目录里只有 hibiki.db 的情形）在 mergeRestoreBackup 开库前
      // 就以 UnsupportedLegacySchemaException 拒绝，走不到这里。
      final String dbPath = AppStorageArea.mainDatabase.pathUnder(
        appModel.databaseDirectory.path,
      );
      final List<String> countProblems = MigrationImporter.verifyImportedCounts(
        dbPath: dbPath,
        expected: expected,
      );
      if (countProblems.isNotEmpty) {
        // 同上：重启会带走屏幕上的说明，先落日志。
        debugPrint(
          '[Fushi][migration] count verification failed: ${countProblems.join("; ")}',
        );
        ErrorLogService.instance.log(
          'MigrationImportPage.verifyCounts',
          StateError(countProblems.join('; ')),
          StackTrace.current,
        );
        // BUG-1505：等落盘写完再交还控制权。ErrorLogService.log 是 fire-and-forget
        // 异步 append，这条日志此前总是随强制重启一起消失（用户机器实测：导入失败后
        // 「错误日志 (0)」，一条都没有）。
        await ErrorLogService.instance.flush();
        // 行数不足：不删中转文件、不置完成标志（绝不进卸载流程），重启后可重试。
        appModel.failBackupImport(
          t.migration_import_counts_failed(detail: countProblems.join('; ')),
        );
        // BUG-1505：**失败不再自动重启**。遮罩的失败态本来就设计成「由用户读完原因
        // 手点『立即重启』」（见 main.dart 的 BackupImportOverlayView 注释），这里
        // 却又补了 2 秒后强制 System.exit，把设计覆盖掉——用户看到的是「报个错，页面
        // 一下就没了」，连原因都来不及读。成功路径保留自动重启（没有要读的东西）。
        return;
      }
      // BUG-1510：完成标志必须**直写落地库**，且必须写在删文件**之前**。
      //
      // 两个错各修一个：① `appModel.prefsRepo.setPref` 走的是本方法开头就
      // `closeDatabase()` 掉的 drift 连接，必抛「connection was closed」——用户机器上
      // 合并明明成功、行数也过了，就炸在这两句上；② 旧顺序先删中转文件再写标志，于是
      // 那次异常掉进 catch 后弹的是「校验未通过，已保留待重传」，可文件早没了，用户
      // 既拿不到「成功」也拿不到能重传的东西。现在标志落盘成功之后才删。
      MigrationImporter.writeCompletionPrefs(
        dbPath: dbPath,
        encodedValues: <String, String>{
          kMigrationImportDonePrefKey: PrefCodec.encode(true),
          // 清掉随迁移带来的老包只读标志（包名门已挡，这里是 belt+suspenders）。
          kMigrationReadonlyPrefKey: PrefCodec.encode(false),
        },
      );
      // 标志已落盘：现在删已导入批文件；问题批保留（重传通道）。
      for (final MigrationImportBatch batch in scan.ready) {
        _importer.deleteBatchFiles(transferDir, batch.batch);
      }
      _importer.cleanupTransferDirIfEmpty(transferDir);
      appModel.completeBackupImport(t.migration_import_success);
      await Future<void>.delayed(const Duration(seconds: 1));
      await backupImportRestart(appModel);
    } catch (e, st) {
      // **必须落日志**：这条 detail 此前只塞进 UI 文案，而失败路径 2 秒后就
      // System.exit 重启，于是唯一有诊断价值的信息随进程一起消失——release 抓
      // 不到，debug 也抓不到（压根没有日志语句）。实测三次复现都拿不到原因。
      ErrorLogService.instance.log('MigrationImportPage.runImport', e, st);
      debugPrint('[Fushi][migration] import failed: $e\n$st');
      // BUG-1505：await 落盘。上面那条「必须落日志」的修复其实没生效——log() 只是
      // 把 append 挂进 fire-and-forget 串行链，2 秒后的 System.exit 会连同在途写入
      // 一起带走，所以用户机器上导入失败后「错误日志 (0)」。
      await ErrorLogService.instance.flush();
      if (e is UnsupportedLegacySchemaException && mounted) {
        setState(() => _legacyRejected = true);
      }
      appModel.failBackupImport(
        e is UnsupportedLegacySchemaException
            ? t.backup_legacy_schema(
                version: kLegacySchemaBridgeAppVersion,
                url: kLegacySchemaBridgeReleaseUrl,
              )
            : t.migration_import_verify_failed(batch: '', detail: '$e'),
      );
      // BUG-1505：失败停在遮罩上，重启交给用户点（理由同 verifyCounts 分支）。
    } finally {
      if (mounted) {
        setState(() {
          _running = false;
          _status = null;
        });
      }
    }
  }

  /// 清单里记着归档内库的 user_version；任一可导入批低于最低 schema 门槛即为
  /// 旧 Hibiki 桥包导出——本版本已无迁移阶梯，必须改走桥接版本。
  static bool _hasLegacyBatch(MigrationScanResult scan) =>
      scan.ready.any((MigrationImportBatch b) {
        final int? v = b.manifest.sourceSchemaVersion;
        return v != null && v > 0 && v < kMinSupportedSchemaVersion;
      });

  /// 桥接版本迁移指引：卸载当前 Fushi（Android 禁止覆盖装低版本，新装的本来
  /// 就是空库）→ 装 v2.9.1 → 在其中导入 → 再更新。导入前探测到旧批次与导入时
  /// 被拒绝共用这一块，按钮直接打开桥接版本的 Release 页。
  Widget _legacyGuidance() {
    return FushiInlineNotice(
      severity: FushiNoticeSeverity.warning,
      icon: FushiIcons.download,
      title: t.migration_import_legacy_title(
        version: kLegacySchemaBridgeAppVersion,
      ),
      message: t.migration_import_legacy_message(
        version: kLegacySchemaBridgeAppVersion,
      ),
      actions: <Widget>[
        FushiFilledButton.icon(
          onPressed: () => launchUrl(
            Uri.parse(kLegacySchemaBridgeReleaseUrl),
            mode: LaunchMode.externalApplication,
          ),
          icon: const FushiIcon(FushiIcons.openInNew),
          label: Text(
            t.db_legacy_schema_release_open(
              version: kLegacySchemaBridgeAppVersion,
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final MigrationScanResult? scan = _scan;
    final bool legacyBlocked =
        scan != null && (_legacyRejected || _hasLegacyBatch(scan));
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final ColorScheme colors = Theme.of(context).colorScheme;
    final FushiTypography type = context.fushiType;
    final List<Widget> sections = <Widget>[
      Text(
        t.migration_import_entry_subtitle,
        style: type.bodyLarge.copyWith(color: colors.onSurfaceVariant),
      ),
      if (scan == null)
        Column(
          children: <Widget>[
            // 只给转圈＝用户无法把「正在校验」和「卡死」区分开。
            FushiLoadingView(
              message: _scanningLabel ?? t.migration_import_verifying_hint,
            ),
            if (_scanningLabel != null) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                t.migration_import_verifying_hint,
                textAlign: TextAlign.center,
                style: type.bodySmall.copyWith(color: colors.onSurfaceVariant),
              ),
            ],
          ],
        )
      else if (!scan.storagePermissionGranted)
        // 根因面：没权限时该请求权限，不是报「清单损坏」再让用户自己去翻设置。
        FushiInlineNotice(
          severity: FushiNoticeSeverity.warning,
          icon: FushiIcons.folder,
          title: t.migration_import_permission_title,
          message: t.migration_import_permission_body,
          actions: <Widget>[
            FushiFilledButton(
              onPressed: _requestPermission,
              child: Text(t.migration_import_permission_grant),
            ),
          ],
        )
      else if (!scan.hasAnything)
        // 空状态：中转目录里什么都没有。
        FushiPlaceholderMessage(
          icon: FushiIcons.folderOpen,
          message: t.migration_import_nothing,
          action: FushiTextButton(
            onPressed: _running ? null : _rescan,
            child: Text(t.retry),
          ),
        )
      else ...<Widget>[
        // 旧 Hibiki 桥包导出必然低于门槛：导入前就把可执行的迁移路径摆出来，
        // 而不是让用户点了「开始导入」再吃一句报错。
        if (legacyBlocked) _legacyGuidance(),
        // 待导入批次（可导入 = primary 勾、校验未过 = error 色块）一组分段卡片。
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (int i = 0; i < scan.ready.length; i++)
              FushiGroupedListItem(
                index: i,
                count: scan.ready.length + scan.problems.length,
                child: FushiListItem(
                  leading: const FushiListLeadingIcon(
                    FushiIcons.downloadDone,
                    tone: FushiCardTone.primary,
                  ),
                  title: Text(_batchLabel(scan.ready[i].batch)),
                ),
              ),
            for (final (int i, MapEntry<String, List<String>> e)
                in scan.problems.entries.indexed)
              FushiGroupedListItem(
                index: scan.ready.length + i,
                count: scan.ready.length + scan.problems.length,
                child: FushiListItem(
                  leading: const FushiListLeadingIcon(
                    FushiIcons.error,
                    tone: FushiCardTone.error,
                  ),
                  title: Text(
                    t.migration_import_verify_failed(
                      batch: e.key,
                      detail: e.value.join('; '),
                    ),
                  ),
                  titleMaxLines: 3,
                ),
              ),
          ],
        ),
        // 错误走共享提示块（中性底 + 错误色图标），不再是裸红字。
        if (_error != null)
          FushiInlineNotice(
            severity: FushiNoticeSeverity.error,
            message: _error!,
          ),
        if (_status != null)
          FushiInlineNotice(
            severity: FushiNoticeSeverity.info,
            message: _status!,
          ),
        Wrap(
          alignment: WrapAlignment.end,
          spacing: tokens.spacing.gap,
          runSpacing: tokens.spacing.gap,
          children: <Widget>[
            FushiTextButton(
              onPressed: _running ? null : _rescan,
              child: Text(t.retry),
            ),
            FushiFilledButton.icon(
              size: FushiButtonSize.m,
              onPressed: _running || scan.ready.isEmpty || legacyBlocked
                  ? null
                  : _runImport,
              icon: const FushiIcon(FushiIcons.importFile),
              label: Text(t.migration_import_start),
            ),
          ],
        ),
      ],
    ];
    return FushiPageScaffold(
      title: t.migration_import_entry,
      body: FushiEntranceScope(
        // 扫描结果落地时重开进场窗口，让结果那一屏也错峰进场。
        replayKey: scan,
        // Builder：在页头脚手架之内取 MediaQuery 顶部让位，正文滚到浮动页头底下。
        child: Builder(
          builder: (BuildContext context) => ListView(
            padding: withBottomSafeInset(
              context,
              EdgeInsets.fromLTRB(
                tokens.spacing.page,
                tokens.spacing.gap + MediaQuery.paddingOf(context).top,
                tokens.spacing.page,
                tokens.spacing.section,
              ),
            ),
            children: <Widget>[
              for (int i = 0; i < sections.length; i++)
                Padding(
                  padding: EdgeInsets.only(
                    bottom: i == sections.length - 1 ? 0 : tokens.spacing.card,
                  ),
                  child: FushiStaggeredEntrance(index: i, child: sections[i]),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
