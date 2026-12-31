import 'package:flutter/widgets.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/source_library/source_kind_ui.dart';
import 'package:fushi/src/media/source_library/source_library_location.dart';
import 'package:fushi/src/media/source_library/source_library_scanner.dart';
import 'package:fushi/src/media/source_library/source_scan_notices.dart';
import 'package:fushi/src/media/source_library/source_scan_temp.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/pages/implementations/media_sources_dialog.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/show_app_dialog.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/source_library/source_entry_store.dart';
import 'package:fushi_engine/media/source_library/source_library_row.dart';

/// 这本书 / 这一卷是从哪个来源扫进来的，以及它在来源里的位置。
@immutable
class BookLibrarySource {
  const BookLibrarySource({required this.source, required this.relPath});

  final SourceLibraryRow source;

  /// 相对来源根；来源成员表里还没有这一条时是来源根本身。
  final String relPath;

  /// 「资料」里的一行：完整位置。网络来源不写用户名。
  (String, String) get fact => (
    t.book_detail_field_location,
    sourceLibraryLocation(source, relPath: relPath, showAccount: false),
  );
}

/// [row] 所属的来源；手动导入的（没有来源）、来源已移除的、「仅此一次」导入的临时来源
/// 都是 null。
Future<BookLibrarySource?> loadBookLibrarySource(
  FushiDatabase db,
  EpubBookRow row,
) async {
  final int? sourceId = row.sourceId;
  if (sourceId == null) return null;
  final SourceLibraryRow? source = await db.getMediaSourceById(sourceId);
  if (source == null || isOneShotSourceRow(source)) return null;
  final SourceEntryRow? entry = row.uid.isEmpty
      ? null
      : await SourceEntryStore(db).primaryOf(sourceId, row.uid);
  return BookLibrarySource(
    source: source,
    relPath: entry?.relPath ?? kSourceEntryRootRel,
  );
}

/// 详情页「重新扫描来源」：与来源页那一颗同一个扫描器、同一把每来源锁，扫完用提示说明
/// 结果。扫描不属于页面：页面中途关掉照样扫完。
Future<void> rescanBookLibrarySource(
  BuildContext context, {
  required AppModel appModel,
  required SourceLibraryRow source,
  required VoidCallback onLibraryChanged,
}) async {
  final FushiDatabase db = appModel.database;
  final SourceScanSummary summary;
  try {
    summary = await db.runBackgroundWork<SourceScanSummary>(
      'source.rescan',
      (DatabaseWorkToken _) => SourceLibraryScanner(
        db,
        transcribeAudiobook:
            sourceKindUiOfDbValue(source.mediaKind)?.bookAudiobooks == true
            ? appModel.folderImportTranscribePort
            : null,
      ).scan(source),
    );
  } on DatabaseWorkCancelledException {
    return;
  }
  onLibraryChanged();
  final String? error = summary.error;
  if (error == null) {
    FushiToast.show(
      msg: summary.importedMediaCount > 0
          ? t.book_detail_library_source_scan_added(
              n: summary.importedMediaCount,
            )
          : t.book_detail_library_source_scan_unchanged,
      severity: ToastSeverity.success,
    );
    showAudiobookScanSummary(summary);
    return;
  }
  FushiToast.show(
    msg: summary.blocked != null
        ? error
        : '${t.media_source_scan_error}: $error',
    severity: summary.blocked != null
        ? ToastSeverity.warning
        : ToastSeverity.error,
  );
  if (context.mounted &&
      await offerTrustChangedSourceHost(context, db: db, source: source) &&
      context.mounted) {
    await rescanBookLibrarySource(
      context,
      appModel: appModel,
      source: source,
      onLibraryChanged: onLibraryChanged,
    );
  }
}

/// 详情页「查看来源」：打开这一类来源的管理对话框（重命名、打开文件夹、自动扫描都在
/// 那里）。
Future<void> showBookLibrarySource(
  BuildContext context,
  SourceLibraryRow source,
) => showAppDialog<void>(
  context: context,
  builder: (_) => MediaSourcesDialog(
    kind: SourceLibraryKind.values.firstWhere(
      (SourceLibraryKind k) => k.dbValue == source.mediaKind,
    ),
  ),
);
