/// 复习牌组列表的「导入」/「导出」/「从制卡历史导入」三个入口。
///
/// - 导入：选 .apkg / .colpkg → 选项（对齐 Anki 导入页，见
///   srs_import_options_dialog.dart；记住上次的选择）→ 排进后台导入队列
///   （srs_import_task.dart；牌组列表顶上的任务条显示进度）→ 任务条「查看报告」看
///   导入报告（[srsImportReportLines] 把 `SrsImportReport` 的各项翻成人话）。媒体经
///   [SrsMediaStore] 按内容哈希落盘。
///   选的是 .csv / .tsv / .txt 时走文本导入（对齐 Anki「导入 → 文本文件」）：原生内核解析出预览 →
///   srs_text_import_dialog.dart 选分隔符 / 笔记类型 / 牌组 / 列映射 / 已存在笔记的处理 → 同一个后台队列
///   （[runSrsTextImportFile]）。
/// - 导出：选格式与选项（srs_export_options_dialog.dart；记住上次的选择）→ .apkg 走
///   `exportAnkiPackageFileInBackground`，.csv / .tsv / .xlsx 走 `exportSrsTableInBackground`（都在后台
///   isolate 流式写暂存文件）→ 桌面「另存为」/ 移动端系统分享。
/// - 从制卡历史导入：`mined_sentences` → 当前 profile 的默认牌组（见
///   srs_mined_history_import.dart），确认框写明导入到哪个 profile。
///
/// 可单测的部分（[runSrsAnkiImport] / [srsImportReportLines] / [buildSrsAnkiExport]）
/// 不碰 UI；`openSrs*` 只负责选文件、对话框与提示。
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_export.dart';
import 'package:fushi_engine/srs/apkg/srs_export_options.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_import.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/text/srs_table_export.dart';
import 'package:fushi_engine/srs/text/srs_text_import.dart';
import 'package:fushi_engine/srs/sync2/srs_location_crypto.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart'
    show kSrsSync2Folder, srsNamespaceOfDir;
import 'package:fushi_engine/srs/sync2/srs_sync2_round.dart'
    show kSrsLocationNewRootMissing, kSrsLocationProtocol1Root;
import 'package:fushi_srs/fushi_srs.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/media/import/real_path_directory_picker.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/profile/profile_view_model.dart';
import 'package:fushi/src/srs/srs_export_options_dialog.dart';
import 'package:fushi/src/srs/srs_import_options_dialog.dart';
import 'package:fushi/src/srs/srs_import_task.dart';
import 'package:fushi/src/srs/srs_text_import_dialog.dart';
import 'package:fushi_engine/srs/srs_media_store.dart';
import 'package:fushi/src/srs/srs_mined_history_import.dart';
import 'package:fushi/src/srs/srs_providers.dart';
import 'package:fushi/src/srs/srs_sync_progress.dart';
import 'package:fushi/src/srs/srs_sync_progress_ui.dart';
import 'package:fushi/src/srs/srs_sync_scheduler.dart';
import 'package:fushi/src/sync/sync_error_messages.dart';
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_share.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/components/fushi_m3e_overlays.dart';
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart';
import 'package:fushi/src/utils/misc/error_log_service.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi/src/srs/srs_action_error_text.dart';

// ---------------------------------------------------------------- 导入（逻辑）

/// 导入一个 Anki 包：媒体存进 [media]。抛 [SrsImportException]（如新格式缺内核）。
Future<SrsImportReport> runSrsAnkiImport({
  required SrsDbStore store,
  required SrsMediaStore media,
  required File file,
  SrsAnkiImportOptions options = const SrsAnkiImportOptions(),
  void Function(double progress)? onProgress,
  SrsZstdDecoder? zstdDecompress,
}) => importAnkiPackageFile(
  store: store,
  file: file,
  storeMedia: media.storeHashed,
  options: options,
  onProgress: onProgress,
  zstdDecompress: zstdDecompress,
);

String _formatSteps(List<double> steps) => steps
    .map((double s) {
      // 步长单位是分钟；≥ 1 天的项按天写（被截掉的正是这类）。
      if (s >= 1440 && s % 1440 == 0) return '${(s / 1440).round()}d';
      if (s >= 60 && s % 60 == 0) return '${(s / 60).round()}h';
      return s == s.roundToDouble() ? '${s.round()}m' : '${s}m';
    })
    .join(' ');

/// 冲突笔记按（原因, 笔记类型名）计数，保持首次出现的顺序。
Map<(String, String), int> _conflictCounts(List<SrsImportNoteIssue> issues) {
  final Map<(String, String), int> out = <(String, String), int>{};
  for (final SrsImportNoteIssue i in issues) {
    final (String, String) key = (i.reason, i.noteType);
    out[key] = (out[key] ?? 0) + 1;
  }
  return out;
}

/// 导入报告 → 给人看的行（只列非零 / 非空的项）。
List<String> srsImportReportLines(SrsImportReport r) => <String>[
  t.srs_import_report_notes(
    added: r.notesAdded,
    updated: r.notesUpdated,
    skipped: r.notesSkipped,
  ),
  if (r.notesRestored > 0) t.srs_import_report_restored(n: r.notesRestored),
  if (r.lapisNotesMigrated > 0)
    t.srs_import_report_lapis_migrated(n: r.lapisNotesMigrated),
  if (r.lapisDecksRenamed > 0)
    t.srs_import_report_lapis_decks_renamed(n: r.lapisDecksRenamed),
  if (r.lapisMigrationFailed) t.srs_import_report_lapis_failed,
  if (r.cardsAdded > 0) t.srs_import_report_cards(n: r.cardsAdded),
  if (r.cardsResetToNew > 0)
    t.srs_import_report_reset_new(n: r.cardsResetToNew),
  if (r.cardsKeptInDeck > 0)
    t.srs_import_report_cards_kept_deck(n: r.cardsKeptInDeck),
  if (r.reviewLogsSkipped > 0)
    t.srs_import_report_reviews_skipped(n: r.reviewLogsSkipped),
  if (r.deckPresetsSkipped > 0)
    t.srs_import_report_presets_skipped(n: r.deckPresetsSkipped),
  if (r.noteTypesUpdated > 0)
    t.srs_import_report_notetypes_updated(n: r.noteTypesUpdated),
  for (final String name in r.noteTypesRestored)
    t.srs_import_report_notetypes_restored(name: name),
  for (final String name in r.noteTypesDuplicated)
    t.srs_import_report_notetypes_duplicated(name: name),
  if (r.reviewLogsImported > 0)
    t.srs_import_report_reviews(n: r.reviewLogsImported),
  if (r.fushiLogsRestored > 0)
    t.srs_import_report_fushi_restored(n: r.fushiLogsRestored),
  if (r.mediaStored > 0) t.srs_import_report_media(n: r.mediaStored),
  if (r.mediaMissing.isNotEmpty)
    t.srs_import_report_media_missing(n: r.mediaMissing.length),
  for (final SrsImportTruncatedSteps s in r.truncatedSteps)
    t.srs_import_report_steps_removed(
      preset: s.preset,
      removed: _formatSteps(s.removed),
    ),
  for (final MapEntry<String, SrsAlgorithm> e in r.fsrsPresets.entries)
    t.srs_import_report_fsrs(
      preset: e.key,
      alg: e.value == SrsAlgorithm.fsrs6 ? 'FSRS-6' : 'FSRS-7',
    ),
  for (final String preset in r.defaultAlgorithmPresets)
    t.srs_import_report_default_algorithm(preset: preset),
  for (final String preset in r.rwkvPresets)
    t.srs_import_report_rwkv(preset: preset),
  for (final String preset in r.rwkvPresetsOnFsrs)
    t.srs_import_report_rwkv_on_fsrs(preset: preset),
  for (final String preset in r.defaultFsrsPresets)
    t.srs_import_report_default_fsrs(preset: preset),
  for (final String preset in r.invalidParams.keys)
    t.srs_import_report_invalid_params(preset: preset),
  for (final String deck in r.invalidDeckSettings.keys)
    t.srs_import_report_invalid_deck_settings(deck: deck),
  // 按（原因, 笔记类型）分行：只给总数时用户看不出是哪个类型、为什么、该怎么办。
  for (final MapEntry<(String, String), int> e in _conflictCounts(
    r.conflictNotes,
  ).entries)
    switch (e.key.$1) {
      SrsImportIssueReason.noteTypeChanged =>
        t.srs_import_report_conflicts_type_changed(n: e.value, name: e.key.$2),
      SrsImportIssueReason.noteTypeKindMismatch =>
        t.srs_import_report_conflicts_kind_mismatch(n: e.value, name: e.key.$2),
      SrsImportIssueReason.otherProfileNoteType =>
        t.srs_import_report_conflicts_other_profile(n: e.value, name: e.key.$2),
      _ => t.srs_import_report_conflicts_missing_type(n: e.value),
    },
  if (r.removedInSource.isNotEmpty)
    t.srs_import_report_removed(n: r.removedInSource.length),
  if (r.futureCards.isNotEmpty)
    t.srs_import_report_future(n: r.futureCards.length),
];

// ---------------------------------------------------------------- 导出（逻辑）

/// 一次导出的产物。
class SrsAnkiExport {
  const SrsAnkiExport({required this.file, required this.usesFsrs7});

  /// 写好的 .apkg（调用方给的路径）。
  final File file;

  /// 范围里有用 FSRS-7 的参数组（Anki 里会改用 FSRS-6，需要提示）。
  final bool usesFsrs7;
}

/// 范围（[deckId] 子树，null = 全部）里有没有 FSRS-7 牌组。
Future<bool> srsExportScopeUsesFsrs7(SrsDbStore store, {String? deckId}) async {
  final SrsDeckTree tree = await store.deckTree();
  final Iterable<String> ids = deckId == null
      ? tree.decks.map((SrsDeckView d) => d.id)
      : tree.subtree(deckId);
  for (final String id in ids) {
    // RWKV 牌组的参数组也是 FSRS-7 的（影子记忆状态），Anki 里同样改用 FSRS-6。
    if (tree.paramsOwner(id).localAlgorithm.memoryAlgorithm ==
        SrsAlgorithm.fsrs7) {
      return true;
    }
  }
  return false;
}

/// 导出 [deckId] 子树（null = 全部）为 .apkg，流式写到 [file]（整包不进内存）；媒体从
/// [media] 读。导出整个在后台 isolate 里跑（[exportAnkiPackageFileInBackground]）。
Future<SrsAnkiExport> buildSrsAnkiExport({
  required SrsDbStore store,
  required SrsMediaStore? media,
  required File file,
  String? deckId,
  SrsAnkiExportOptions options = const SrsAnkiExportOptions(),
}) async {
  await exportAnkiPackageFileInBackground(
    store: store,
    file: file,
    deckId: deckId,
    mediaDirectory: media?.root.path,
    options: options,
  );
  return SrsAnkiExport(
    file: file,
    usesFsrs7: await srsExportScopeUsesFsrs7(store, deckId: deckId),
  );
}

// ---------------------------------------------------------------- UI 入口

Future<SrsMediaStore?> _readMedia(ProviderContainer container) async {
  try {
    return await container.read(srsMediaStoreProvider.future);
  } on Exception catch (e, stack) {
    ErrorLogService.instance.log('srsImportEntry.media', e, stack);
    return null;
  }
}

/// 打开导入流程（牌组列表顶栏「导入」）。
Future<void> openSrsImport(BuildContext context, WidgetRef ref) async {
  final ProviderContainer container = ProviderScope.containerOf(
    ref.context,
    listen: false,
  );
  final SrsDbStore? store = await container.read(srsStoreProvider.future);
  final SrsMediaStore? media = await _readMedia(container);
  if (store == null || media == null) {
    FushiToast.show(msg: t.srs_action_failed, severity: ToastSeverity.error);
    return;
  }
  if (!context.mounted) return;
  final String? path = await pickSystemFilePath(
    context: context,
    allowedExtensions: const <String>{
      'apkg',
      'colpkg',
      ...kSrsTextImportExtensions,
    },
  );
  if (path == null || !context.mounted) return;
  if (srsIsTextImportPath(path)) {
    await _openSrsTextImport(context, container, store, path);
    return;
  }
  final PrefStore prefs = container.read(preferencesRepositoryProvider);
  final SrsAnkiImportOptions? options = await showSrsImportOptionsDialog(
    context: context,
    fileName: File(path).uri.pathSegments.last,
    initial: readSrsImportOptions(prefs),
    wholeCollection: path.toLowerCase().endsWith('.colpkg'),
  );
  if (options == null || !context.mounted) return;
  await writeSrsImportOptions(prefs, options);
  if (!context.mounted) return;

  // 后台导入（BUG-3549）：排进 app 级队列立即返回，不再用模态进度框挡住页面；进度在牌组
  // 列表顶上的任务条里，完成 / 失败由控制器弹全局提示，牌组列表随之重读。
  final SrsImportTask? task = await startSrsBackgroundImportFromContainer(
    container,
    file: File(path),
    options: options,
  );
  if (task == null) {
    FushiToast.show(msg: t.srs_action_failed, severity: ToastSeverity.error);
    return;
  }
  FushiToast.show(msg: t.srs_import_background_started);
}

/// 文本导入（CSV / TSV / TXT）：原生内核解析出预览 → 选项对话框（列映射等）→ 排进后台导入队列。
Future<void> _openSrsTextImport(
  BuildContext context,
  ProviderContainer container,
  SrsDbStore store,
  String path,
) async {
  final SrsTextFile preview;
  final List<SrsNoteTypeView> noteTypes;
  final SrsDeckTree decks;
  try {
    preview = await parseSrsTextFile(path, limit: kSrsTextImportPreviewRows);
    noteTypes = await store.noteTypes();
    decks = await store.deckTree();
  } on Exception catch (e, stack) {
    ErrorLogService.instance.log('srsTextImport.parse', e, stack);
    FushiToast.show(
      msg: srsImportFailureMessage(e),
      severity: ToastSeverity.error,
    );
    return;
  }
  if (!context.mounted) return;
  final SrsTextImportChoice? choice = await showSrsTextImportDialog(
    context: context,
    fileName: File(path).uri.pathSegments.last,
    preview: preview,
    noteTypes: noteTypes,
    decks: decks,
    defaultDeckId: store.defaultDeckId,
    reparse: (String delimiter, bool html) => parseSrsTextFile(
      path,
      delimiter: delimiter,
      html: html,
      limit: kSrsTextImportPreviewRows,
    ),
  );
  if (choice == null || !context.mounted) return;
  container
      .read(srsImportControllerProvider)
      .enqueueJob(
        displayName: File(path).uri.pathSegments.last,
        job: (void Function(double) onProgress, bool Function() shouldStop) =>
            runSrsTextImportFile(
              store: store,
              path: path,
              choice: choice,
              onProgress: onProgress,
              shouldStop: shouldStop,
            ),
      );
  FushiToast.show(msg: t.srs_import_background_started);
}

/// 后台任务体：按选定的分隔符 / HTML 读全文（原生内核，后台 isolate），再按选项写库。
Future<SrsImportReport> runSrsTextImportFile({
  required SrsDbStore store,
  required String path,
  required SrsTextImportChoice choice,
  void Function(double progress)? onProgress,
  bool Function()? shouldStop,
}) async {
  final SrsTextFile file = await parseSrsTextFile(
    path,
    delimiter: choice.delimiter,
    html: choice.html,
  );
  return runSrsTextImport(
    store: store,
    file: file,
    options: choice.options,
    onProgress: onProgress,
    shouldStop: shouldStop,
  );
}

/// 用户不要 RWKV：把导入时由 FSRS 预设改用 RWKV 的牌组（[SrsImportReport.fsrsDecks]）切回各自
/// 原来的 FSRS 算法，返回切了几个。导入时参数已经按原算法存下，切回即用。
///
/// 只改仍然自己管参数、仍是 RWKV 的牌组：导入后被删、改成继承、或用户已经自己换过算法的跳过。
Future<int> srsKeepImportedDecksOnFsrs(
  SrsDbStore store,
  Map<String, SrsAlgorithm> decks,
) async {
  final SrsDeckTree tree = await store.deckTree();
  int switched = 0;
  for (final MapEntry<String, SrsAlgorithm> e in decks.entries) {
    final SrsDeckView? deck = tree[e.key];
    if (deck == null || tree.paramsOwner(e.key).id != e.key) continue;
    if (!deck.localAlgorithm.usesRwkv) continue;
    await store.editFields(SrsEntityKind.deck, e.key, <String, Object?>{
      SrsFieldKeys.deckAlgorithm: <String, Object?>{
        'alg': e.value.wire,
        'auto': false,
      },
    });
    switched++;
  }
  return switched;
}

/// 导入报告对话框（任务条「查看报告」）。
///
/// 有由 FSRS 预设改用 RWKV 的牌组且给了 [onKeepFsrs] 时多一个「继续用 FSRS」按钮。
Future<void> showSrsImportReportDialog(
  BuildContext context,
  SrsImportReport report, {
  VoidCallback? onKeepFsrs,
}) => showAppDialog<void>(
  context: context,
  builder: (BuildContext dialogContext) => FushiAlertDialog(
    icon: const FushiDialogHeroIcon(icon: FushiIcons.importFile),
    title: Text(t.srs_import_report_title),
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final String line in srsImportReportLines(report))
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(line),
          ),
      ],
    ),
    actions: <Widget>[
      if (onKeepFsrs != null && report.fsrsDecks.isNotEmpty)
        FushiDialogAction(
          label: t.srs_import_report_keep_fsrs,
          kind: FushiDialogActionKind.secondary,
          onPressed: () {
            Navigator.of(dialogContext).pop();
            onKeepFsrs();
          },
        ),
      FushiDialogAction(
        label: t.dialog_ok,
        kind: FushiDialogActionKind.primary,
        autofocus: true,
        onPressed: () => Navigator.of(dialogContext).pop(),
      ),
    ],
  ),
);

/// 导入报告「继续用 FSRS」：切完提示切了几个，并让牌组列表重读。
Future<void> srsKeepImportedDecksOnFsrsFromReport(
  WidgetRef ref,
  SrsImportReport report,
) async {
  final SrsDbStore? store = await readSrsStore(ref);
  if (store == null) {
    FushiToast.show(msg: t.srs_action_failed, severity: ToastSeverity.error);
    return;
  }
  final int n;
  try {
    n = await srsKeepImportedDecksOnFsrs(store, report.fsrsDecks);
  } catch (e, stack) {
    // 切算法是写复习库：失败照写入失败提示（以前没接，异常直接冒出报告对话框的按钮回调）。
    ErrorLogService.instance.log('srsKeepImportedDecksOnFsrs', e, stack);
    FushiToast.show(msg: srsActionFailedText(e), severity: ToastSeverity.error);
    return;
  }
  FushiToast.show(msg: t.srs_import_kept_fsrs(n: n));
}

/// 导入失败对话框（任务条上点失败的任务）。
Future<void> showSrsImportFailureDialog(BuildContext context, Object failure) =>
    showFushiConfirmDialog(
      context: context,
      title: t.srs_import_pick_title,
      message: srsImportFailureMessage(failure),
      icon: FushiIcons.error,
      confirmLabel: t.dialog_ok,
      cancelLabel: t.cancel,
    );

/// 导出文件的默认名字（不带扩展名）：整库 `fushi-review`；单个牌组用牌组全名清理出来的名字
/// （[srsTableFileStem]），清理后为空时退回整库的名字。
String srsExportFileStem(String? deckFullName) =>
    (deckFullName == null ? null : srsTableFileStem(deckFullName)) ??
    'fushi-review';

/// 导出：.apkg（Anki 与 Fushi 自己的「导入」都能吃）或表格文本，格式在对话框里选。[deckId] 为 null 时导出全部
/// 牌组（牌组列表 ⋯「导出」）；给了就只导出该牌组的子树（牌组菜单「导出此牌组」）——.apkg 里祖先牌组随包写出
/// 以保留全名，继承来的参数组即使归子树外的父牌组也照样写进包（见 `exportAnkiPackageFile`）。
Future<void> openSrsExport(
  BuildContext context,
  WidgetRef ref, {
  String? deckId,
}) async {
  final ProviderContainer container = ProviderScope.containerOf(
    ref.context,
    listen: false,
  );
  final SrsDbStore? store = await container.read(srsStoreProvider.future);
  if (store == null) {
    FushiToast.show(msg: t.srs_action_failed, severity: ToastSeverity.error);
    return;
  }
  String? deckName;
  if (deckId != null) {
    final SrsDeckTree tree = await store.deckTree();
    if (tree[deckId] == null) {
      FushiToast.show(msg: t.srs_action_failed, severity: ToastSeverity.error);
      return;
    }
    deckName = tree.fullName(deckId);
  }
  final bool usesFsrs7 = await srsExportScopeUsesFsrs7(store, deckId: deckId);
  if (!context.mounted) return;
  final PrefStore prefs = container.read(preferencesRepositoryProvider);
  final SrsExportSettings? settings = await showSrsExportOptionsDialog(
    context: context,
    initial: readSrsExportSettings(prefs),
    usesFsrs7: usesFsrs7,
    deckName: deckName,
  );
  if (settings == null || !context.mounted) return;
  await writeSrsExportSettings(prefs, settings);
  final SrsMediaStore? media = await _readMedia(container);
  try {
    final String stem = srsExportFileStem(deckName);
    final Directory staging = await (await AppPaths.sessionTempDirectory())
        .createTemp('fushi_srs_export_');
    final File file;
    int truncatedCells = 0;
    if (settings.format.table case final SrsTableFormat format) {
      final SrsTableExport export = await exportSrsTableInBackground(
        store: store,
        directory: staging,
        baseName: stem,
        deckId: deckId,
        options: SrsTableExportOptions(
          format: format,
          keepHtml: settings.keepHtml,
          deckLabel: t.srs_text_import_deck,
          tagsLabel: t.srs_browse_edit_tags,
        ),
      );
      final String? path = export.path;
      if (path == null) {
        await staging.delete(recursive: true);
        FushiToast.show(msg: t.srs_export_empty);
        return;
      }
      file = File(path);
      truncatedCells = export.truncatedCells;
    } else {
      final SrsAnkiExport export = await buildSrsAnkiExport(
        store: store,
        media: media,
        file: File('${staging.path}${Platform.pathSeparator}$stem.apkg'),
        deckId: deckId,
        options: settings.anki,
      );
      file = export.file;
    }
    if (!context.mounted) return;
    final bool saved = await _saveOrShareFile(
      file: file,
      fileName: p.basename(file.path),
    );
    if (!saved) return;
    if (truncatedCells > 0) {
      FushiToast.show(
        msg: t.srs_export_cells_truncated(n: truncatedCells),
        severity: ToastSeverity.warning,
      );
    } else {
      FushiToast.show(msg: t.srs_export_done, severity: ToastSeverity.success);
    }
  } on Exception catch (e, stack) {
    ErrorLogService.instance.log('openSrsExport', e, stack);
    FushiToast.show(msg: t.srs_export_failed, severity: ToastSeverity.error);
  }
}

bool get _isDesktop =>
    Platform.isWindows || Platform.isMacOS || Platform.isLinux;

/// 桌面「另存为」/ 移动端系统分享（与收藏导出、日志导出同一套平台分流：Linux 没有
/// share_plus 注册，桌面绝不触分享）。[file] 在一个专用暂存目录里（桌面存完即删整个目录）。
/// 返回是否真的存 / 分享了。
Future<bool> _saveOrShareFile({
  required File file,
  required String fileName,
}) async {
  final Directory staging = file.parent;
  final File tmp = file;
  try {
    if (_isDesktop) {
      final String? savePath = await FilePicker.platform.saveFile(
        dialogTitle: t.srs_export_action,
        fileName: fileName,
      );
      if (savePath == null) return false;
      await tmp.copy(savePath);
      return true;
    }
    return await FushiShare.shareFiles(<XFile>[
      XFile(tmp.path, mimeType: 'application/octet-stream'),
    ], subject: fileName);
  } finally {
    // 移动端分享面板异步读文件，不在此删（临时目录由系统回收）。
    if (_isDesktop) {
      try {
        await staging.delete(recursive: true);
      } catch (_) {}
    }
  }
}

/// 牌组列表 ⋯「从制卡历史导入」。
Future<void> openSrsMinedHistoryImport(
  BuildContext context,
  WidgetRef ref,
) async {
  final ProviderContainer container = ProviderScope.containerOf(
    ref.context,
    listen: false,
  );
  final SrsDbStore? store = await container.read(srsStoreProvider.future);
  if (store == null) {
    FushiToast.show(msg: t.srs_action_failed, severity: ToastSeverity.error);
    return;
  }
  if (!context.mounted) return;
  final String profile =
      container.read(profileViewModelProvider).activeProfile?.name ?? '';
  final bool go = await showFushiConfirmDialog(
    context: context,
    title: t.srs_history_import,
    message: t.srs_history_import_confirm(profile: profile),
    icon: FushiIcons.history,
    confirmLabel: t.srs_import,
    cancelLabel: t.cancel,
  );
  if (!go) return;
  try {
    final SrsMinedHistoryImportResult result =
        await importMinedSentencesIntoSrs(
          db: container.read(appProvider).database,
          store: store,
        );
    FushiToast.show(
      msg: t.srs_history_import_done(
        n: result.imported,
        skipped: result.skipped,
      ),
      severity: ToastSeverity.success,
    );
  } on NativeLibraryUnavailableError {
    rethrow;
  } catch (e, stack) {
    ErrorLogService.instance.log('openSrsMinedHistoryImport', e, stack);
    FushiToast.show(msg: srsActionFailedText(e), severity: ToastSeverity.error);
  }
}

/// 牌组列表 ⋯「立即同步」的结果提示：没配置、失败（带原因）、成功三种分开说。
/// 配置了但这轮失败不能说成「没配置」——用户会去找一个其实已经配好的设置。
({String msg, ToastSeverity severity}) srsSyncNowToast(
  SrsSyncNowResult result,
) {
  if (result.errors.isNotEmpty) {
    return (
      msg: t.srs_sync_failed(reason: srsSyncErrorReason(result.errors.first)),
      severity: ToastSeverity.error,
    );
  }
  if (result.unconfigured) {
    return (msg: t.srs_sync_no_backend, severity: ToastSeverity.info);
  }
  // BUG-4320：本机的改动发出去了，但已配对设备还没开启复习同步——它没并入、也没发它的数据，不能报「已同步」。
  if (result.peersNotJoined > 0) {
    return (msg: t.srs_sync_peer_not_joined, severity: ToastSeverity.warning);
  }
  return (msg: t.srs_sync_done, severity: ToastSeverity.success);
}

/// 一个目录没同步成的原因（给用户看的一句话）。
String srsSyncErrorReason(Object error) => switch (error) {
  SrsSyncReportError(message: kSrsSyncServerTimeUnavailable) =>
    t.srs_sync_backend_unsupported,
  SrsSyncReportError(message: kSrsSyncDirectoryIdentityUnavailable) =>
    t.srs_sync_directory_unidentified,
  SrsSyncReportError(message: kSrsSyncStoreUnavailable) =>
    t.srs_sync_store_unavailable,
  SrsSyncReportError(message: kSrsSyncAwaitingConfirm) =>
    t.srs_sync_awaiting_confirm,
  SrsSyncReportError(message: kSrsSync2NeedsKey) =>
    t.srs_timeline_location_needs_key,
  SrsSyncReportError(message: kSrsSync2WrongKey) =>
    t.srs_timeline_location_wrong_key,
  SrsSyncReportError(message: kSrsSync2EncryptionMissing) =>
    t.srs_timeline_location_encryption_missing,
  SrsSyncReportError(message: kSrsSync2BadKdf) =>
    t.srs_timeline_location_bad_kdf,
  SrsSyncReportError(message: kSrsSync2MetaUnavailable) =>
    t.srs_sync_location_meta_unavailable,
  SrsSyncReportError(message: kSrsLocationProtocol1Root) =>
    t.srs_sync_location_protocol1_root,
  SrsSyncReportError(
    message: kSrsLocationNewRootMissing,
    :final String? locationDir,
  ) =>
    srsNewRootMissingText(locationDir),
  _ => friendlySyncErrorDetail(error),
};

/// 「新根不见了」（[kSrsLocationNewRootMissing]）的恢复提示，写出这个位置上要删的那个围栏文件的真实路径：
/// [folderPath] 给了（文件夹位置）= 磁盘上的完整路径，用文件夹位置自己的文案（路径已经是绝对的，不再说「这个位置
/// 上的」）；否则（云盘 / 互联）= 位置里的相对路径 `fushi-srs/<集合目录名>/v3/meta.json`。[locationDir] 是出错那一轮的集合目录名（[SrsSyncReportError.locationDir]，
/// 一轮一开头就从内核取到，这个错误总带着它）；万一没有，目录那一段写成 `…`，不编一个名字出来。
String srsNewRootMissingText(String? locationDir, {String? folderPath}) {
  final String dir = locationDir ?? '…';
  if (folderPath == null) {
    return t.srs_sync_location_new_root_missing(
      path: '${srsNamespaceOfDir(dir)}/$dir/$kSrsSync2Folder/meta.json',
    );
  }
  return t.srs_sync_folder_new_root_missing(
    path: p.join(
      folderPath,
      srsNamespaceOfDir(dir),
      dir,
      kSrsSync2Folder,
      'meta.json',
    ),
  );
}

/// 牌组列表 ⋯「立即同步」。
///
/// [onNoChannel]：没配置任何同步通道时调用（页面借它直达同步设置）；不给就只弹提示。
/// 配置了但失败时照常报失败原因，不跳设置。
///
/// 点下就有反馈（同步一轮可能跑十几分钟，以前要等到跑完才弹结果，看上去像没反应）：
/// - 已有一轮在跑（[srsSyncProgress] 非 null）：立刻提示「正在同步：<进度>」，这次请求排在
///   那一轮后面（补跑一次增量，保证点下之后的改动也传上去），跑完照常报结果；
/// - 本入口发起的请求还没回来时再点：只提示进度，不再叠一轮；
/// - 否则立刻提示「开始同步」。
Future<void> openSrsSyncNow(
  Future<SrsSyncNowResult> Function()? syncNow, {
  Future<void> Function()? onNoChannel,
}) async {
  if (syncNow == null) return;
  final SrsSyncProgress? running = srsSyncProgress.value;
  if (_srsSyncNowInFlight) {
    FushiToast.show(
      msg: srsSyncNowStartToast(running ?? const SrsSyncProgress()),
    );
    return;
  }
  _srsSyncNowInFlight = true;
  FushiToast.show(msg: srsSyncNowStartToast(running));
  try {
    final SrsSyncNowResult result = await syncNow();
    if (result.unconfigured && onNoChannel != null) {
      await onNoChannel();
      return;
    }
    final ({String msg, ToastSeverity severity}) toast = srsSyncNowToast(
      result,
    );
    FushiToast.show(msg: toast.msg, severity: toast.severity);
  } catch (e, stack) {
    ErrorLogService.instance.log('openSrsSyncNow', e, stack);
    FushiToast.show(msg: srsActionFailedText(e), severity: ToastSeverity.error);
  } finally {
    _srsSyncNowInFlight = false;
  }
}

/// 本入口发起的「立即同步」还没回来。
bool _srsSyncNowInFlight = false;

/// 「立即同步」点下那一刻的提示：已有一轮在跑 → 「正在同步：<进度>」，否则 → 「开始同步」。
String srsSyncNowStartToast(SrsSyncProgress? running) => running == null
    ? t.srs_sync_now_started
    : t.srs_sync_now_busy(progress: srsSyncProgressLine(running));
