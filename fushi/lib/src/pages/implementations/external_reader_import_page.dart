import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart';
import 'package:fushi/src/settings/settings_cli_tasks.dart';
import 'package:fushi/src/settings/settings_context.dart';
import 'package:fushi/src/sync/external_reader_import/external_reader_import_service.dart';
import 'package:fushi/src/sync/external_reader_import/external_reader_backup.dart';
import 'package:fushi/src/sync/external_reader_import/external_reader_backup_scan.dart';
import 'package:fushi/src/utils/components/fushi_staggered_entrance.dart';
import 'package:fushi/src/utils/components/glass/fushi_icon.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_design_tokens.dart';
import 'package:fushi/src/utils/components/fushi_inline_notice.dart';
import 'package:fushi/src/utils/components/fushi_loading_view.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi/src/utils/components/fushi_section_title.dart';
import 'package:fushi/src/utils/components/fushi_typography.dart';
import 'package:fushi/src/utils/components/glass/fushi_expressive_controls.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_buttons.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_feedback.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_lists.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/screen_wakelock.dart';

/// 「第三方导入」页：选第三方阅读器的备份（Hoshi `.hoshi`、ッツ 导出 zip，或解压 /
/// 从云盘下载的备份文件夹）→ 扫描并预览 → 逐本导入书、阅读位置与统计 → 结果报告。落库逻辑全在 [ExternalReaderImportService]，
/// 本页只管选文件、展示与进度；导入结束自己失效书库相关 provider。
class ExternalReaderImportPage extends ConsumerStatefulWidget {
  const ExternalReaderImportPage({super.key, required this.appModel});

  final AppModel appModel;

  /// 测试钩子：替换系统文件选择器（原生选择器不在 Flutter 焦点树里，离屏集成测试
  /// 的合成按键驱动不了它）。null = 走真选择器。
  @visibleForTesting
  static Future<String?> Function()? debugPickBackupPath;

  @override
  ConsumerState<ExternalReaderImportPage> createState() =>
      _ExternalReaderImportPageState();
}

/// 导入后让书架重读（导入页与控制通道共用）。
void invalidateLibraryAfterExternalReaderImport(WidgetRef ref) {
  ref.invalidate(fushiBooksProvider);
  ref.invalidate(srtBooksProvider);
  ref.invalidate(bookLastReadAtProvider);
}

/// 控制通道第三方导入任务的种类名（[SettingsCliTaskRegistry]）。
const String kExternalReaderImportTaskKind = 'external-reader-import';

/// 控制通道（`fushi_cli config run sync.hoshi_import --value <备份 zip 或文件夹>`）：扫描 →
/// 预览（在请求里做完）→ 非 dry_run 时起后台导入任务并立即返回任务快照，与导入页
/// 同一组服务调用（[ExternalReaderImportService.run]）。进度与取消同导入页：逐本
/// 报进度，取消在书与书之间生效（已导入的不回滚，当前这本会导完）；结果（含取消时
/// 已完成的部分）在任务的 result 里，`fushi_cli task get <id> --wait` 查看。
Future<Map<String, Object?>> runExternalReaderImportFromCli(
  SettingsContext settingsContext,
  String path, {
  required bool dryRun,
  SettingsCliTaskRegistry? registry,
}) async {
  final SettingsCliTaskRegistry tasks =
      registry ?? SettingsCliTaskRegistry.instance;
  if (FileSystemEntity.typeSync(path) == FileSystemEntityType.notFound) {
    throw ArgumentError('文件或文件夹不存在：$path');
  }
  if (!dryRun) {
    final SettingsCliTask? active = tasks.activeOf(
      kExternalReaderImportTaskKind,
    );
    if (active != null) {
      throw StateError('已有第三方备份导入在进行（任务 ${active.id}）');
    }
  }
  final ExternalReaderBackup backup;
  try {
    backup = await scanExternalReaderBackup(path);
  } on ExternalReaderBackupFormatException catch (e) {
    throw FormatException('${t.external_import_scan_invalid}：${e.message}');
  }
  final ExternalReaderImportService service = ExternalReaderImportService(
    db: settingsContext.appModel.database,
  );
  final ExternalReaderImportPreview preview = await service.preview(backup);
  final Map<String, Object?> previewJson = <String, Object?>{
    'source': backup.kind.name,
    'newBooks': preview.newBooks,
    'rebuiltBooks': preview.rebuiltBooks,
    'existingBooks': preview.existingBooks,
    'statsOnlyBooks': preview.statsOnlyBooks,
    'statRecords': preview.statRecords,
  };
  if (dryRun) return <String, Object?>{'preview': previewJson};
  final WidgetRef ref = settingsContext.ref;
  final SettingsCliTask task = tasks.start(
    kind: kExternalReaderImportTaskKind,
    run: (SettingsCliTask task) async {
      bool cancelRequested = false;
      task
        ..onCancel = (() => cancelRequested = true)
        ..detail['file'] = path
        ..detail['preview'] = previewJson
        ..report(phase: 'importing', progress: 0);
      await setScreenWakelock(enable: true, source: 'external reader import');
      final ExternalReaderImportReport report;
      try {
        report = await service.run(
          backup,
          onProgress: (int done, int total, String title) {
            task.report(progress: total == 0 ? null : done / total);
            if (title.isNotEmpty) task.detail['current'] = title;
          },
          isCancelled: () => cancelRequested,
        );
      } finally {
        await setScreenWakelock(
          enable: false,
          source: 'external reader import',
        );
        invalidateLibraryAfterExternalReaderImport(ref);
      }
      final Map<String, Object?> result = <String, Object?>{
        'preview': previewJson,
        'booksImported': report.booksImported,
        'booksRebuilt': report.booksRebuilt,
        'booksMatched': report.booksMatched,
        'booksMarkedCompleted': report.booksMarkedCompleted,
        'audioPositionsWritten': report.audioPositionsWritten,
        'positionsWritten': report.positionsWritten,
        'positionsKept': report.positionsKept,
        'sessionsImported': report.sessionsImported,
        'daysImported': report.daysImported,
        'segmentsWritten': report.segmentsWritten,
        'failures': <String>[
          for (final ExternalReaderImportFailure f in report.failures)
            '${f.title}: ${f.reason}',
        ],
      };
      if (report.cancelled) {
        // 取消前已导入的书保留：结果照样交给终端看。
        task.result = <String, Object?>{...result, 'cancelled': true};
        throw const SettingsCliTaskCancelled();
      }
      return result;
    },
  );
  return task.toJson();
}

class _ExternalReaderImportPageState
    extends ConsumerState<ExternalReaderImportPage> {
  late final ExternalReaderImportService _service = ExternalReaderImportService(
    db: widget.appModel.database,
  );

  ExternalReaderBackup? _backup;

  /// iOS 选文件夹时整卷拷进暂存区的那份；扫描换了来源 / 导入完 / 离开页面时删。
  PickedImportDirectory? _stagedFolder;
  ExternalReaderImportPreview? _preview;
  ExternalReaderImportReport? _report;
  bool _scanning = false;
  bool _running = false;
  bool _cancelRequested = false;
  String? _error;
  String? _progressLabel;
  double? _progressValue;

  void _discardStagedFolder() {
    final PickedImportDirectory? staged = _stagedFolder;
    _stagedFolder = null;
    if (staged != null) unawaited(staged.discardStaging());
  }

  @override
  void dispose() {
    if (!_running) _discardStagedFolder();
    // 扫描过却没导入就离开：移动端缓存里那份备份拷贝同样要清。
    if (!_running &&
        _backup != null &&
        (Platform.isAndroid || Platform.isIOS)) {
      unawaited(FilePicker.platform.clearTemporaryFiles());
    }
    super.dispose();
  }

  Future<void> _pickBackup() async {
    if (_scanning || _running) return;
    final Future<String?> Function()? debugPick =
        ExternalReaderImportPage.debugPickBackupPath;
    final String? path = debugPick != null
        ? await debugPick()
        : await pickSystemFilePath(
            context: context,
            allowedExtensions: const <String>{'hoshi', 'zip'},
          );
    if (path == null || !mounted) return;
    _discardStagedFolder();
    await _scan(path);
  }

  /// 解压过的备份 / 从云盘整个下载下来的 `ttu-reader-data` 文件夹。
  Future<void> _pickFolder() async {
    if (_scanning || _running) return;
    final PickedImportDirectory? picked;
    try {
      picked = await pickImportDirectory(
        context: context,
        appModel: widget.appModel,
        stagingName: 'external_reader_import',
      );
    } catch (e, st) {
      ErrorLogService.instance.log(
        'ExternalReaderImportPage.pickFolder',
        e,
        st,
      );
      if (mounted) setState(() => _error = '$e');
      return;
    }
    if (picked == null) return;
    if (!mounted) {
      unawaited(picked.discardStaging());
      return;
    }
    _discardStagedFolder();
    _stagedFolder = picked;
    await _scan(picked.path);
  }

  Future<void> _scan(String path) async {
    setState(() {
      _scanning = true;
      _error = null;
      _backup = null;
      _preview = null;
      _report = null;
    });
    try {
      final ExternalReaderBackup backup = await scanExternalReaderBackup(path);
      final ExternalReaderImportPreview preview = await _service.preview(
        backup,
      );
      if (!mounted) return;
      setState(() {
        _backup = backup;
        _preview = preview;
      });
    } on ExternalReaderBackupFormatException catch (e) {
      if (!mounted) return;
      setState(
        () => _error = '${t.external_import_scan_invalid}\n${e.message}',
      );
    } catch (e, st) {
      ErrorLogService.instance.log('ExternalReaderImportPage.scan', e, st);
      if (!mounted) return;
      setState(() => _error = '${t.external_import_scan_invalid}\n$e');
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _runImport() async {
    final ExternalReaderBackup? backup = _backup;
    if (backup == null || _running) return;
    setState(() {
      _running = true;
      _cancelRequested = false;
      _error = null;
      _progressValue = 0;
      _progressLabel = null;
    });
    await setScreenWakelock(enable: true, source: 'external reader import');
    try {
      final ExternalReaderImportReport report = await _service.run(
        backup,
        onProgress: (int done, int total, String title) {
          if (!mounted) return;
          setState(() {
            _progressValue = total == 0 ? null : done / total;
            _progressLabel = title.isEmpty
                ? null
                : t.external_import_book_running(
                    current: done + 1,
                    total: total,
                    title: title,
                  );
          });
        },
        isCancelled: () => _cancelRequested,
      );
      if (!mounted) return;
      setState(() {
        _report = report;
        _backup = null;
        _preview = null;
      });
    } catch (e, st) {
      ErrorLogService.instance.log('ExternalReaderImportPage.run', e, st);
      if (!mounted) return;
      setState(() => _error = '$e');
    } finally {
      await setScreenWakelock(enable: false, source: 'external reader import');
      // 移动端系统选择器把整份备份拷进了缓存：用完即清，免得几个 GB 常驻。
      if (Platform.isAndroid || Platform.isIOS) {
        await FilePicker.platform.clearTemporaryFiles();
      }
      _discardStagedFolder();
      _refreshLibrary();
      if (mounted) {
        setState(() {
          _running = false;
          _progressLabel = null;
          _progressValue = null;
        });
      }
    }
  }

  /// 书集合的新增由 [fushiBooksProvider] 自己订阅；阅读位置 / 最近阅读不在那条
  /// 订阅里，导入后显式失效一次。
  void _refreshLibrary() {
    if (!mounted) return;
    invalidateLibraryAfterExternalReaderImport(ref);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final List<Widget> sections = <Widget>[
      // 起点卡：怎么拿到 .hoshi 备份 + 选文件（tonal，扫描 / 导入中禁用）。
      FushiCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const FushiListLeadingIcon(
                  FushiIcons.importFile,
                  shape: FushiLeadingShape.cookie,
                  tone: FushiCardTone.primary,
                ),
                SizedBox(width: tokens.spacing.card),
                Expanded(
                  child: Text(
                    t.external_import_how_to,
                    style: context.fushiType.bodyLarge,
                  ),
                ),
              ],
            ),
            SizedBox(height: tokens.spacing.card),
            // 备份可以是一个文件（zip / .hoshi），也可以是解压 / 从云盘下载的文件夹。
            Wrap(
              alignment: WrapAlignment.end,
              spacing: tokens.spacing.gap,
              runSpacing: tokens.spacing.gap,
              children: <Widget>[
                FushiFilledButton.tonalIcon(
                  onPressed: _scanning || _running ? null : _pickFolder,
                  icon: const FushiIcon(FushiIcons.folderOpen),
                  label: Text(t.external_import_folder_pick),
                ),
                FushiFilledButton.tonalIcon(
                  onPressed: _scanning || _running ? null : _pickBackup,
                  icon: const FushiIcon(FushiIcons.importFile),
                  label: Text(t.external_import_file_pick),
                ),
              ],
            ),
          ],
        ),
      ),
      if (_scanning) FushiLoadingView(message: t.external_import_scan_running),
      // 错误走共享提示块（中性底 + 错误色图标），不再是裸红字。
      if (_error != null)
        FushiInlineNotice(
          severity: FushiNoticeSeverity.error,
          message: _error!,
        ),
      if (_preview != null) _buildPreview(theme, _preview!),
      if (_report != null) _buildReport(theme, _report!),
    ];
    return PopScope(
      canPop: !_running,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (!didPop && _running) setState(() => _cancelRequested = true);
      },
      child: FushiPageScaffold(
        title: t.external_import_entry,
        body: FushiEntranceScope(
          // 扫描结果 / 导入报告落地时重开进场窗口。
          replayKey: Object.hash(_preview, _report),
          // 页头浮在正文上（脚手架默认 extendBodyBehindHeader）：顶部让位从
          // body 子树的 context 读（State 的 context 在脚手架之上）。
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
                      bottom: i == sections.length - 1
                          ? 0
                          : tokens.spacing.card,
                    ),
                    child: FushiStaggeredEntrance(index: i, child: sections[i]),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPreview(ThemeData theme, ExternalReaderImportPreview preview) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiTypography type = context.fushiType;
    final double? progress = _progressValue;
    return FushiCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            t.external_import_summary_books(
              newBooks: preview.newBooks,
              existingBooks: preview.existingBooks,
              statsOnlyBooks: preview.statsOnlyBooks,
            ),
            style: type.bodyLarge,
          ),
          SizedBox(height: tokens.spacing.gap / 2),
          Text(
            t.external_import_summary_records(
              records: preview.statRecords,
              positions: preview.positions,
            ),
            style: type.bodyMedium.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (preview.rebuiltBooks > 0) ...<Widget>[
            SizedBox(height: tokens.spacing.card),
            // ッツ 不存原 EPUB：导入前就讲清，用户还来得及先导入原版。
            FushiInlineNotice(
              severity: FushiNoticeSeverity.info,
              message: t.external_import_summary_rebuilt(
                count: preview.rebuiltBooks,
              ),
            ),
          ],
          if (preview.profileName.isNotEmpty) ...<Widget>[
            SizedBox(height: tokens.spacing.gap / 2),
            Text(
              t.external_import_summary_profile(name: preview.profileName),
              style: type.bodySmall.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          SizedBox(height: tokens.spacing.card),
          if (_running) ...<Widget>[
            // 进度：Display 大数字百分比 + M3E 波浪进度条。
            if (progress != null)
              Text(
                '${(progress * 100).floor()}%',
                style: type.displaySmallEmphasized.tabular.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
            SizedBox(height: tokens.spacing.gap),
            FushiLinearProgressIndicator(value: progress, minHeight: 8),
            if (_progressLabel != null) ...<Widget>[
              SizedBox(height: tokens.spacing.gap),
              Text(
                _progressLabel!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: type.bodyMedium,
              ),
            ],
            SizedBox(height: tokens.spacing.gap),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FushiTextButton(
                onPressed: _cancelRequested
                    ? null
                    : () => setState(() => _cancelRequested = true),
                child: Text(t.cancel),
              ),
            ),
          ] else
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FushiFilledButton.icon(
                size: FushiButtonSize.m,
                onPressed: _runImport,
                icon: const FushiIcon(FushiIcons.download),
                label: Text(t.external_import_run_start),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildReport(ThemeData theme, ExternalReaderImportReport report) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final FushiTypography type = context.fushiType;
    final FushiCardTone tone = report.cancelled
        ? FushiCardTone.tertiary
        : FushiCardTone.primary;
    final Color? onTone = fushiCardToneColors(context, tone)?.onContainer;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        // 结果：完成 = primary 色块，被取消 = tertiary 色块。
        FushiCard(
          tone: tone,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  FushiIcon(
                    report.cancelled ? FushiIcons.info : FushiIcons.success,
                  ),
                  SizedBox(width: tokens.spacing.gap),
                  Expanded(
                    child: Text(
                      report.cancelled
                          ? t.external_import_result_cancelled
                          : t.external_import_result_done,
                      style: type.titleLargeEmphasized.copyWith(color: onTone),
                    ),
                  ),
                ],
              ),
              SizedBox(height: tokens.spacing.gap),
              Text(
                t.external_import_result_books(
                  imported: report.booksImported,
                  matched: report.booksMatched,
                ),
                style: type.bodyLarge.copyWith(color: onTone),
              ),
              SizedBox(height: tokens.spacing.gap / 2),
              Text(
                t.external_import_result_stats(
                  sessions: report.sessionsImported,
                  days: report.daysImported,
                  positions: report.positionsWritten,
                ),
                style: type.bodyMedium.copyWith(color: onTone),
              ),
              if (report.booksMarkedCompleted > 0) ...<Widget>[
                SizedBox(height: tokens.spacing.gap / 2),
                Text(
                  t.external_import_result_finished(
                    count: report.booksMarkedCompleted,
                  ),
                  style: type.bodyMedium.copyWith(color: onTone),
                ),
              ],
              if (report.booksRebuilt > 0) ...<Widget>[
                SizedBox(height: tokens.spacing.gap / 2),
                Text(
                  t.external_import_result_rebuilt(count: report.booksRebuilt),
                  style: type.bodyMedium.copyWith(color: onTone),
                ),
              ],
              if (report.audioPositionsWritten > 0) ...<Widget>[
                SizedBox(height: tokens.spacing.gap / 2),
                Text(
                  t.external_import_result_audio(
                    count: report.audioPositionsWritten,
                  ),
                  style: type.bodyMedium.copyWith(color: onTone),
                ),
              ],
              if (report.legacyRecordsSkipped > 0) ...<Widget>[
                SizedBox(height: tokens.spacing.gap / 2),
                Text(
                  t.external_import_result_legacy_skipped(
                    count: report.legacyRecordsSkipped,
                  ),
                  style: type.bodySmall.copyWith(color: onTone),
                ),
              ],
              if (report.segmentsSuppressedByDeletion > 0) ...<Widget>[
                SizedBox(height: tokens.spacing.gap / 2),
                Text(
                  t.external_import_result_deleted_skipped(
                    count: report.segmentsSuppressedByDeletion,
                  ),
                  style: type.bodySmall.copyWith(color: onTone),
                ),
              ],
            ],
          ),
        ),
        if (report.failures.isNotEmpty) ...<Widget>[
          SizedBox(height: tokens.spacing.card),
          FushiSectionTitle.group(
            t.external_import_result_failed(count: report.failures.length),
            padding: EdgeInsets.zero,
          ),
          SizedBox(height: tokens.spacing.gap),
          for (int i = 0; i < report.failures.length; i++)
            FushiGroupedListItem(
              index: i,
              count: report.failures.length,
              child: FushiListItem(
                leading: const FushiListLeadingIcon(
                  FushiIcons.error,
                  tone: FushiCardTone.error,
                ),
                title: Text(report.failures[i].title),
                subtitle: Text(report.failures[i].reason),
                titleMaxLines: 2,
              ),
            ),
        ],
      ],
    );
  }
}
