/// 复习卡导出成表格文本（反馈 xssMgRuBtZ）：.csv / .tsv / .xlsx，给人看、给表格软件筛选、交给 AI 整理。
///
/// - 一条笔记一行；列 = 笔记类型的字段，后面跟牌组、标签（.csv / .tsv 再加 GUID）。图片、音频、复习记录不导出。
/// - 每个笔记类型字段不同，各成一张表：.xlsx 是一个文件多张工作表；.csv / .tsv 只有一个笔记类型时就是一个文件，
///   多个时每个类型一个文件、装进一个 .zip。
/// - .csv / .tsv 带 Anki 文本文件头（`#separator:` / `#html:` / `#notetype:` / `#columns:` / `… column:` /
///   `#if matches:`），改完能走现有的文本导入（srs_text_import.dart）：列按名字对上，已有笔记按 GUID 认出。
///   - [SrsTableExportOptions.keepHtml] 关：字段是纯文本，图片、音频引用和排版都没了，所以文件头写「保留已有笔记」，
///     照默认导回去不会把原卡的图片和音频冲掉。
///   - 开：字段原样（HTML 与媒体引用都在），文件头写「更新已有笔记」。
/// - .xlsx 只用来看，字段恒为纯文本。
library;

import 'dart:convert' show utf8;
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:fushi_anki/fushi_anki_core.dart' show ankiStripHtml;
import 'package:fushi_core/fushi_core.dart'
    show SrsCardCacheRow, createScratchTemp;
import 'package:fushi_srs/fushi_srs.dart';

import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_store_background.dart';
import 'package:fushi_engine/srs/text/srs_xlsx_writer.dart';
import 'package:fushi_engine/utils/archive/native_zip.dart';
import 'package:fushi_engine/utils/misc/safe_file_name.dart';

/// 表格文本的格式。
enum SrsTableFormat {
  csv('csv'),
  tsv('tsv'),
  xlsx('xlsx');

  const SrsTableFormat(this.extension);

  /// 文件扩展名（不带点）。
  final String extension;
}

/// 导出成什么样。
class SrsTableExportOptions {
  const SrsTableExportOptions({
    required this.format,
    this.keepHtml = false,
    this.deckLabel = 'Deck',
    this.tagsLabel = 'Tags',
  });

  final SrsTableFormat format;

  /// 字段保留 HTML 与媒体引用（.csv / .tsv；.xlsx 不看它）。
  final bool keepHtml;

  /// 牌组列、标签列的列名（界面语言）。
  final String deckLabel;
  final String tagsLabel;
}

/// 一次表格导出的结果。
class SrsTableExport {
  const SrsTableExport({
    required this.path,
    required this.notes,
    required this.truncatedCells,
  });

  /// 写出的文件；范围里没有笔记时为 null，什么都不写。
  final String? path;

  /// 导出的笔记数。
  final int notes;

  /// 超过 Excel 一格上限而截短的格数（.csv / .tsv 恒为 0）。
  final int truncatedCells;
}

/// 把 [deckId] 子树（null = 全部）里的笔记导出到 [directory]，文件名 = [baseName] + 扩展名。
///
/// 一条笔记只要有一张卡在范围内就导出，与 .apkg 导出同一个范围判据；行按创建先后。
Future<SrsTableExport> exportSrsTable({
  required SrsDbStore store,
  required Directory directory,
  required String baseName,
  required SrsTableExportOptions options,
  String? deckId,
}) async {
  final SrsDeckTree tree = await store.deckTree();
  final Set<String>? scope = deckId == null
      ? null
      : tree.subtree(deckId).toSet();
  // 范围内每条笔记的牌组：范围里第一张卡所在的（牌组已不在的归默认牌组）。
  final Map<String, String> deckOf = <String, String>{};
  for (final SrsCardCacheRow c in await store.cardRowsWhere(
    const <String, Object?>{},
  )) {
    if (c.hidden || (scope != null && !scope.contains(c.deckId))) continue;
    deckOf[c.noteId] ??= tree[c.deckId] == null
        ? store.defaultDeckId
        : c.deckId;
  }
  final Map<String, SrsNoteState> states = await store.noteStates(deckOf.keys);
  final Map<String, List<String>> notesOfType = <String, List<String>>{};
  for (final String id in deckOf.keys) {
    final SrsNoteState? n = states[id];
    if (n == null || n.deletedAt != null) continue;
    (notesOfType[n.noteTypeId] ??= <String>[]).add(id);
  }
  final List<(SrsNoteTypeView, List<String>)> tables =
      <(SrsNoteTypeView, List<String>)>[
        for (final SrsNoteTypeView t in await store.noteTypes())
          if (notesOfType.remove(t.id) case final List<String> ids) (t, ids),
      ];
  // 已删除但还有笔记在用的类型。
  for (final MapEntry<String, List<String>> e in notesOfType.entries) {
    if (await store.noteType(e.key) case final SrsNoteTypeView t) {
      tables.add((t, e.value));
    }
  }
  if (tables.isEmpty) {
    return const SrsTableExport(path: null, notes: 0, truncatedCells: 0);
  }
  for (final (_, List<String> ids) in tables) {
    ids.sort((String a, String b) {
      final int c = states[a]!.createdAt.compareTo(states[b]!.createdAt);
      return c != 0 ? c : a.compareTo(b);
    });
  }

  final bool text = options.format != SrsTableFormat.xlsx;
  final bool keepHtml = text && options.keepHtml;
  Future<void> rowsOf(
    SrsNoteTypeView type,
    List<String> ids,
    void Function(List<String> cells) add,
  ) => store.forEachNoteViews(ids, (Map<String, SrsNoteView?> chunk) {
    for (final SrsNoteView? v in chunk.values) {
      if (v == null) continue;
      add(<String>[
        for (final SrsFieldDef f in type.fields)
          keepHtml ? v.field(f.id) : srsFieldPlainText(v.field(f.id)),
        tree.fullName(deckOf[v.id]!),
        v.tags.join(' '),
        if (text) v.guid,
      ]);
    }
  });
  List<String> headerOf(SrsNoteTypeView type) => <String>[
    for (final SrsFieldDef f in type.fields) f.name,
    options.deckLabel,
    options.tagsLabel,
    if (text) 'GUID',
  ];

  final int notes = tables.fold<int>(
    0,
    (int n, (SrsNoteTypeView, List<String>) t) => n + t.$2.length,
  );
  File fileNamed(String name) =>
      File('${directory.path}${Platform.pathSeparator}$name');

  if (!text) {
    final File out = fileNamed('$baseName.xlsx');
    final SrsXlsxWriter xlsx = await SrsXlsxWriter.create();
    try {
      for (final (SrsNoteTypeView type, List<String> ids) in tables) {
        xlsx.beginSheet(type.name, headerOf(type));
        await rowsOf(type, ids, xlsx.addRow);
      }
      await xlsx.close(out);
    } on Object {
      await xlsx.abort();
      rethrow;
    }
    return SrsTableExport(
      path: out.path,
      notes: notes,
      truncatedCells: xlsx.truncatedCells,
    );
  }

  final String extension = options.format.extension;
  Future<void> writeText(
    File file,
    SrsNoteTypeView type,
    List<String> ids,
  ) async {
    final _DelimitedWriter w = _DelimitedWriter(
      file,
      options.format == SrsTableFormat.csv ? ',' : '\t',
    );
    try {
      w.header(type, headerOf(type), keepHtml: keepHtml);
      await rowsOf(type, ids, w.row);
    } finally {
      w.close();
    }
  }

  if (tables.length == 1) {
    final File out = fileNamed('$baseName.$extension');
    await writeText(out, tables.single.$1, tables.single.$2);
    return SrsTableExport(path: out.path, notes: notes, truncatedCells: 0);
  }
  final File out = fileNamed('$baseName-$extension.zip');
  final Directory tmp = await createScratchTemp('fushi_table_');
  final ZipFileEncoder zip = ZipFileEncoder()..create(out.path);
  try {
    final Set<String> used = <String>{};
    for (final (SrsNoteTypeView type, List<String> ids) in tables) {
      final String base = srsTableFileStem(type.name) ?? 'notes';
      String stem = base;
      for (int i = 2; !used.add(stem.toLowerCase()); i++) {
        stem = '$base ($i)';
      }
      final File part = File(
        '${tmp.path}${Platform.pathSeparator}${used.length}.txt',
      );
      await writeText(part, type, ids);
      addFileNativeDeflate(zip, part, '$stem.$extension');
    }
  } finally {
    zip.closeSync();
    try {
      await tmp.delete(recursive: true);
    } on FileSystemException {
      // 句柄晚释放：留给系统清理临时目录。
    }
  }
  return SrsTableExport(path: out.path, notes: notes, truncatedCells: 0);
}

/// 同 [exportSrsTable]，整个导出在一次性后台 isolate 里跑（[srsRunWithStoreInBackground]）。产品代码走这里。
Future<SrsTableExport> exportSrsTableInBackground({
  required SrsDbStore store,
  required Directory directory,
  required String baseName,
  required SrsTableExportOptions options,
  String? deckId,
}) => srsRunWithStoreInBackground<SrsTableExport>(
  store,
  _exportInBackground(directory.path, baseName, options, deckId),
  debugName: 'srs-table-export',
);

/// [exportSrsTableInBackground] 的后台一半（顶层函数：闭包只捕获可发送的值）。
Future<SrsTableExport> Function(SrsDbStore) _exportInBackground(
  String directory,
  String baseName,
  SrsTableExportOptions options,
  String? deckId,
) =>
    (SrsDbStore store) => exportSrsTable(
      store: store,
      directory: Directory(directory),
      baseName: baseName,
      options: options,
      deckId: deckId,
    );

/// 名字（牌组全名 / 笔记类型名）清理成不带扩展名的文件名：`父::子` 写成 `父-子`，文件名里不能出现的字符换成
/// `_`（字符集取唯一真相源 [safeWindowsFileName]），撞上 Windows 保留设备名（`CON`、`NUL`、`COM1`…）时前缀
/// `_`。清理后为空返回 null。
String? srsTableFileStem(String name) {
  final String base = safeWindowsFileName(
    name.replaceAll('::', '-'),
  ).trim().replaceAll(RegExp(r'^[.\s]+|[.\s]+$'), '');
  if (base.isEmpty) return null;
  return isWindowsReservedFileName(base) ? '_$base' : base;
}

/// 会换行的块级标签（开、闭都算一次换行）。
final RegExp _blockTag = RegExp(
  r'</?(?:address|article|aside|blockquote|dd|details|div|dl|dt|figcaption|'
  r'figure|footer|h[1-6]|header|hr|li|ol|p|pre|section|summary|table|tbody|'
  r'thead|tr|ul)\b[^>]*>|<br\b[^>]*>',
  caseSensitive: false,
);

/// 不显示的整段：样式、脚本、注释，以及注音（`<rt>` / `<rp>`，留着会把读音插进正文中间）。
final RegExp _hiddenSpan = RegExp(
  r'<!--.*?-->|<style\b[^>]*>.*?</style>|<script\b[^>]*>.*?</script>|'
  r'<rt\b[^>]*>.*?</rt>|<rp\b[^>]*>.*?</rp>',
  caseSensitive: false,
  dotAll: true,
);

final RegExp _tableCell = RegExp(r'</t[dh]\s*>', caseSensitive: false);
final RegExp _soundTag = RegExp(r'\[sound:[^\]]*\]');

/// 笔记字段的 HTML → 纯文本：块级标签与 `<br>` 变换行，其余标签、样式、注音、图片、`[sound:…]` 去掉，解实体，
/// 空白收成一个空格，空行去掉。
String srsFieldPlainText(String html) {
  if (html.isEmpty) return '';
  // HTML 源码里的换行只是空白，先收掉再放真正的换行。
  final String marked = html
      .replaceAll(_hiddenSpan, '')
      .replaceAll(_soundTag, '')
      .replaceAll(RegExp(r'[\r\n\t]+'), ' ')
      .replaceAll(_blockTag, '\n')
      .replaceAll(_tableCell, ' ');
  return ankiStripHtml(marked)
      .split('\n')
      .map((String line) => line.replaceAll(RegExp(r'[ \u00A0]+'), ' ').trim())
      .where((String line) => line.isNotEmpty)
      .join('\n');
}

/// 边生成边落盘的分隔符文本。带 UTF-8 BOM：Excel 没有它会按本机编码读，中日文全是乱码；文本导入会去掉它。
class _DelimitedWriter {
  _DelimitedWriter(File file, this.delimiter)
    : _raf = file.openSync(mode: FileMode.write) {
    _buf.write('\u{FEFF}');
  }

  final String delimiter;
  final RandomAccessFile _raf;
  final StringBuffer _buf = StringBuffer();

  static const int _flushChars = 1 << 20;

  /// Anki 文本文件头。[columns] 末三列是牌组、标签、GUID。
  void header(
    SrsNoteTypeView type,
    List<String> columns, {
    required bool keepHtml,
  }) {
    final int n = columns.length;
    _buf
      ..write('#separator:${delimiter == ',' ? 'Comma' : 'Tab'}\n')
      ..write('#html:$keepHtml\n')
      ..write('#notetype:${_line(type.name)}\n')
      ..write('#deck column:${n - 2}\n')
      ..write('#tags column:${n - 1}\n')
      ..write('#guid column:$n\n')
      ..write('#if matches:${keepHtml ? 'update' : 'keep'} current\n')
      ..write('#columns:${columns.map(_line).map(_quote).join(delimiter)}\n');
  }

  void row(List<String> cells) {
    _buf
      ..write(cells.map(_quote).join(delimiter))
      ..write('\n');
    if (_buf.length >= _flushChars) _flush();
  }

  /// 文件头一行一项：名字里的换行收成空格。
  static String _line(String s) => s.replaceAll(RegExp(r'[\r\n]+'), ' ');

  /// 引号、分隔符、换行要加引号；`#` 开头也要（否则导入时整行当注释）。
  String _quote(String s) =>
      s.startsWith('#') ||
          s.contains(delimiter) ||
          s.contains('"') ||
          s.contains('\n') ||
          s.contains('\r')
      ? '"${s.replaceAll('"', '""')}"'
      : s;

  void _flush() {
    _raf.writeFromSync(utf8.encode(_buf.toString()));
    _buf.clear();
  }

  void close() {
    _flush();
    _raf.closeSync();
  }
}
