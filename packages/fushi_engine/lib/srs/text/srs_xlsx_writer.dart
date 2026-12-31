/// 最小的 .xlsx 写出：若干张表，每格都是文本，首行加粗冻结并带筛选。
///
/// 只写不读，用 Office Open XML 里「内联字符串」这一种单元格（`t="inlineStr"`）：不需要共享字符串表，行可以边
/// 生成边落盘，也不会被当成公式执行（以 `=` 开头的例句就是文本）。压缩走仓库的原生 deflate（native_zip.dart），
/// 不引入新依赖。
///
/// Excel 的硬上限在这里守住，超了整个文件会被判损坏：一格 32,767 个 UTF-16 码元、一张表 1,048,576 行、表名 31 个
/// 字符且不能有 `[]:*?/\`、不分大小写不能重名。
library;

import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:math' show min;

import 'package:archive/archive_io.dart';
import 'package:fushi_core/fushi_core.dart' show createScratchTemp;

import 'package:fushi_engine/utils/archive/native_zip.dart';

/// 一格最多这么多 UTF-16 码元。
const int kXlsxMaxCellLength = 32767;

/// 一张表最多这么多行（含首行）。
const int kXlsxMaxRows = 1048576;

/// 表名最多这么多字符。
const int kXlsxMaxSheetName = 31;

/// 用法：[create] → 每张表 [beginSheet] 后逐行 [addRow] → [close]（或 [abort]）。
class SrsXlsxWriter {
  SrsXlsxWriter._(this._scratch, {this.maxRows = kXlsxMaxRows});

  /// [maxRows] 只给测试缩小上限用。
  static Future<SrsXlsxWriter> create({int maxRows = kXlsxMaxRows}) async =>
      SrsXlsxWriter._(await createScratchTemp('fushi_xlsx_'), maxRows: maxRows);

  final Directory _scratch;
  final int maxRows;

  final List<String> _names = <String>[];
  RandomAccessFile? _raf;
  final StringBuffer _buf = StringBuffer();
  String _title = '';
  List<String> _header = const <String>[];
  int _row = 0;

  /// 超过一格上限而被截短的格数。
  int truncatedCells = 0;

  static const int _flushChars = 1 << 20;

  File _sheetFile(int number) =>
      File('${_scratch.path}${Platform.pathSeparator}sheet$number.xml');

  /// 开一张表。[title] 清理成合法且不重复的表名；行数超过上限时自动续到下一张同名带序号的表。
  void beginSheet(String title, List<String> header) {
    _endSheet();
    _title = title;
    _header = header;
    _openSheet();
  }

  void _openSheet() {
    _names.add(xlsxSheetName(_title, _names));
    _raf = _sheetFile(_names.length).openSync(mode: FileMode.write);
    _row = 0;
    final String cols = _header.isEmpty
        ? ''
        : '<cols><col min="1" max="${_header.length}" width="24" '
              'customWidth="1"/></cols>';
    _buf.write(
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n'
      '<worksheet xmlns="$_mainNs"><sheetViews><sheetView '
      'workbookViewId="0"><pane ySplit="1" topLeftCell="A2" '
      'activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>'
      '$cols<sheetData>',
    );
    _writeRow(_header, style: 1);
  }

  void addRow(List<String> cells) {
    if (_row >= maxRows) {
      _endSheet();
      _openSheet();
    }
    _writeRow(cells, style: 2);
  }

  void _writeRow(List<String> cells, {required int style}) {
    _row++;
    _buf.write('<row r="$_row">');
    for (int i = 0; i < cells.length; i++) {
      String text = xlsxText(cells[i]);
      if (text.isEmpty) continue;
      if (text.length > kXlsxMaxCellLength) {
        truncatedCells++;
        text = _cut(text);
      }
      _buf
        ..write('<c r="${xlsxColumnName(i)}$_row" s="$style" t="inlineStr">')
        ..write('<is><t xml:space="preserve">')
        ..write(_escape(text))
        ..write('</t></is></c>');
    }
    _buf.write('</row>');
    if (_buf.length >= _flushChars) _flush();
  }

  void _flush() {
    _raf!.writeFromSync(utf8.encode(_buf.toString()));
    _buf.clear();
  }

  void _endSheet() {
    final RandomAccessFile? raf = _raf;
    if (raf == null) return;
    _buf.write('</sheetData>');
    if (_header.isNotEmpty) {
      _buf.write(
        '<autoFilter ref="A1:${xlsxColumnName(_header.length - 1)}$_row"/>',
      );
    }
    _buf.write('</worksheet>');
    _flush();
    raf.closeSync();
    _raf = null;
  }

  /// 收尾，写成 [out]。至少要有一张表（空工作簿 Excel 打不开）。
  Future<void> close(File out) async {
    _endSheet();
    if (_names.isEmpty) {
      throw StateError('an .xlsx file needs at least one sheet');
    }
    final ZipFileEncoder zip = ZipFileEncoder()..create(out.path);
    void part(String name, String xml) =>
        zip.addArchiveFile(nativeDeflatedArchiveFile(name, utf8.encode(xml)));
    try {
      final List<int> numbers = <int>[
        for (int i = 1; i <= _names.length; i++) i,
      ];
      part(
        '[Content_Types].xml',
        '$_decl<Types xmlns="http://schemas.openxmlformats.org/package/2006/'
            'content-types"><Default Extension="rels" ContentType="application/'
            'vnd.openxmlformats-package.relationships+xml"/><Default '
            'Extension="xml" ContentType="application/xml"/><Override '
            'PartName="/xl/workbook.xml" ContentType="$_sheetMl.sheet.main+xml"/>'
            '<Override PartName="/xl/styles.xml" '
            'ContentType="$_sheetMl.styles+xml"/>'
            '${numbers.map((int i) => '<Override PartName="/xl/worksheets/'
                'sheet$i.xml" ContentType="$_sheetMl.worksheet+xml"/>').join()}'
            '</Types>',
      );
      part(
        '_rels/.rels',
        '$_decl<Relationships xmlns="$_relsNs"><Relationship Id="rId1" '
            'Type="$_docNs/officeDocument" Target="xl/workbook.xml"/>'
            '</Relationships>',
      );
      part(
        'xl/workbook.xml',
        '$_decl<workbook xmlns="$_mainNs" xmlns:r="$_docNs"><sheets>'
            '${numbers.map((int i) => '<sheet name="${_escape(_names[i - 1])}" '
                'sheetId="$i" r:id="rId$i"/>').join()}'
            '</sheets></workbook>',
      );
      part(
        'xl/_rels/workbook.xml.rels',
        '$_decl<Relationships xmlns="$_relsNs">'
            '${numbers.map((int i) => '<Relationship Id="rId$i" '
                'Type="$_docNs/worksheet" '
                'Target="worksheets/sheet$i.xml"/>').join()}'
            '<Relationship Id="rId${_names.length + 1}" Type="$_docNs/styles" '
            'Target="styles.xml"/></Relationships>',
      );
      part('xl/styles.xml', _styles);
      for (final int i in numbers) {
        addFileNativeDeflate(zip, _sheetFile(i), 'xl/worksheets/sheet$i.xml');
      }
    } finally {
      zip.closeSync();
      await _deleteTmp();
    }
  }

  /// 放弃：关句柄、删临时文件。
  Future<void> abort() async {
    _raf?.closeSync();
    _raf = null;
    await _deleteTmp();
  }

  Future<void> _deleteTmp() async {
    try {
      await _scratch.delete(recursive: true);
    } on FileSystemException {
      // 句柄晚释放：留给系统清理临时目录。
    }
  }

  /// 截到上限，不从代理对中间切开。
  static String _cut(String s) {
    int end = kXlsxMaxCellLength - 1;
    final int last = s.codeUnitAt(end - 1);
    if (last >= 0xD800 && last <= 0xDBFF) end--;
    return '${s.substring(0, end)}…';
  }

  static const String _decl =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n';
  static const String _mainNs =
      'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  static const String _docNs =
      'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  static const String _relsNs =
      'http://schemas.openxmlformats.org/package/2006/relationships';
  static const String _sheetMl =
      'application/vnd.openxmlformats-officedocument.spreadsheetml';

  /// 单元格样式：0 = 缺省、1 = 首行（加粗）、2 = 正文（自动换行、靠上、文本格式 `@`，改了也不会变成日期或公式）。
  static const String _styles =
      '$_decl<styleSheet xmlns="$_mainNs">'
      '<fonts count="2"><font><sz val="11"/><name val="Calibri"/></font>'
      '<font><b/><sz val="11"/><name val="Calibri"/></font></fonts>'
      '<fills count="2"><fill><patternFill patternType="none"/></fill>'
      '<fill><patternFill patternType="gray125"/></fill></fills>'
      '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/>'
      '</border></borders>'
      '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" '
      'borderId="0"/></cellStyleXfs>'
      '<cellXfs count="3">'
      '<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
      '<xf numFmtId="49" fontId="1" fillId="0" borderId="0" xfId="0" '
      'applyNumberFormat="1" applyFont="1"/>'
      '<xf numFmtId="49" fontId="0" fillId="0" borderId="0" xfId="0" '
      'applyNumberFormat="1" applyAlignment="1"><alignment vertical="top" '
      'wrapText="1"/></xf></cellXfs></styleSheet>';
}

/// 0 起的列号 → `A`…`Z`、`AA`…
String xlsxColumnName(int index) {
  String out = '';
  for (int n = index + 1; n > 0; n = (n - 1) ~/ 26) {
    out = String.fromCharCode(0x41 + (n - 1) % 26) + out;
  }
  return out;
}

/// [title] 清理成合法、且与 [taken] 不重名（不分大小写）的表名。
String xlsxSheetName(String title, List<String> taken) {
  String clip(String s, int max) {
    int end = min(s.length, max);
    if (end > 0 && end < s.length) {
      final int last = s.codeUnitAt(end - 1);
      if (last >= 0xD800 && last <= 0xDBFF) end--;
    }
    return s.substring(0, end);
  }

  String base = _xmlSafe(title)
      .replaceAll(RegExp(r'[\[\]:*?/\\\x00-\x1F]'), ' ')
      .replaceAll(RegExp(r"^[\s']+|[\s']+$"), '');
  // `History` 是 Excel 保留名。
  if (base.isEmpty || base.toLowerCase() == 'history') base = 'Sheet $base';
  base = base.trim();
  final Set<String> used = <String>{
    for (final String n in taken) n.toLowerCase(),
  };
  String name = clip(base, kXlsxMaxSheetName);
  for (int i = 2; used.contains(name.toLowerCase()); i++) {
    final String suffix = ' ($i)';
    name = '${clip(base, kXlsxMaxSheetName - suffix.length)}$suffix';
  }
  return name;
}

/// Excel 把文字里的 `_xHHHH_` 当转义读：原文恰好长这样时，先把开头的下划线自己转义。
final RegExp _escapeLike = RegExp('_(?=x[0-9A-Fa-f]{4}_)');

/// 单元格文本：去掉 XML 1.0 不许出现的字符，换行统一成 `\n`。
String xlsxText(String s) => _xmlSafe(
  s.replaceAll('\r\n', '\n').replaceAll('\r', '\n'),
).replaceAll(_escapeLike, '_x005F_');

/// 控制字符、落单的代理项、U+FFFE / U+FFFF。
final RegExp _xmlUnsafe = RegExp(
  r'[\x00-\x08\x0B\x0C\x0E-\x1F\uFFFE\uFFFF]|'
  r'[\uD800-\uDBFF](?![\uDC00-\uDFFF])|'
  r'(?<![\uD800-\uDBFF])[\uDC00-\uDFFF]',
);

String _xmlSafe(String s) => s.replaceAll(_xmlUnsafe, '');

String _escape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');
