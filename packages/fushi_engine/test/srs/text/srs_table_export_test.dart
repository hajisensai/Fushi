// 复习卡导出成表格文本：.csv / .tsv 与文本导入往返、多笔记类型、.xlsx 结构与上限、字段转纯文本。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:fushi_engine/srs/apkg/srs_export_options.dart';
import 'package:fushi_engine/srs/apkg/srs_apkg_import.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_note_type_store.dart';
import 'package:fushi_engine/srs/srs_storage.dart';
import 'package:fushi_engine/srs/text/srs_table_export.dart';
import 'package:fushi_engine/srs/text/srs_text_import.dart';
import 'package:fushi_engine/srs/text/srs_xlsx_writer.dart';
import 'package:fushi_srs/fushi_srs.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

import '../support/srs_test_storage.dart';

const String _profile = '01928c3e-0000-7000-8000-0000000000c5';

Future<SrsDbStore> _openStore() async {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final SrsStorage storage = await openTestSrsStorage();
  int t = DateTime.utc(2026, 11, 16, 12).millisecondsSinceEpoch;
  return SrsDbStore.open(
    core: storage.core,
    profileUid: _profile,
    deviceId: 'dev',
    trustedClock: SrsTrustedClock(wallClockMs: () => t++, bootClockMs: () => 0),
    engine: FfiFsrsEngine.create(),
  );
}

void main() {
  late Directory tmp;
  late SrsDbStore store;
  late SrsNoteTypeView lapis;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('srs_table_export_');
    store = await _openStore();
    lapis = (await store.noteTypes()).firstWhere(
      (SrsNoteTypeView t) => t.name == 'Lapis',
    );
  });

  tearDown(() => tmp.delete(recursive: true));

  Future<String> add(
    String front,
    String back, {
    SrsNoteTypeView? type,
    String? deckId,
    List<String> tags = const <String>[],
  }) {
    final SrsNoteTypeView nt = type ?? lapis;
    return store.createNote(
      noteTypeId: nt.id,
      deckId: deckId,
      tags: tags,
      fieldsById: <String, String>{
        nt.fields[0].id: front,
        nt.fields[1].id: back,
      },
    );
  }

  Future<SrsTableExport> export(
    SrsTableFormat format, {
    bool keepHtml = false,
    String? deckId,
  }) => exportSrsTable(
    store: store,
    directory: tmp,
    baseName: 'out',
    deckId: deckId,
    options: SrsTableExportOptions(format: format, keepHtml: keepHtml),
  );

  Future<SrsImportReport> reimport(SrsTextFile file, {SrsTextDupeMode? mode}) =>
      runSrsTextImport(
        store: store,
        file: file,
        options: SrsTextImportOptions(
          noteTypeId: lapis.id,
          deckId: store.defaultDeckId,
          fieldColumns: srsTextDefaultFieldColumns(<String>[
            for (final SrsFieldDef f in lapis.fields) f.name,
          ], file),
          tagsColumn: file.tagsColumn,
          deckColumn: file.deckColumn,
          guidColumn: file.guidColumn,
          dupeMode: mode ?? file.ifMatches!,
        ),
      );

  test('纯文本 .csv：BOM + 文件头，字段去排版，文本导入能认全', () async {
    final String deck = await store.ensureDeckPath('JP::N5');
    await add(
      '<b>猫</b>',
      'a "cat", <br>#2<img src="cat.jpg">[sound:cat.mp3]',
      deckId: deck,
      tags: <String>['animal', 'n5'],
    );
    final SrsTableExport r = await export(SrsTableFormat.csv);
    expect(r.notes, 1);
    expect(r.path, endsWith('out.csv'));
    expect((await File(r.path!).readAsBytes()).take(3), <int>[
      0xEF,
      0xBB,
      0xBF,
    ]);

    final SrsTextFile f = await parseSrsTextFile(r.path!);
    expect(f.delimiter, ',');
    expect(f.delimiterFromHeader, isTrue);
    expect(f.html, isFalse);
    expect(f.noteType, 'Lapis');
    expect(f.ifMatches, SrsTextDupeMode.preserve);
    expect(f.total, 1);
    final int n = lapis.fields.length;
    expect(
      <int?>[f.deckColumn, f.tagsColumn, f.guidColumn],
      <int>[n + 1, n + 2, n + 3],
    );
    expect(f.columns.take(n), lapis.fields.map((SrsFieldDef d) => d.name));
    final List<String> row = f.rows.single;
    expect(row[0], '猫');
    expect(row[1], 'a "cat",<br>#2', reason: '导入按纯文本读，换行变 <br>');
    expect(row[n], 'JP::N5');
    expect(row[n + 1], 'animal n5');
  });

  test('纯文本文件照默认导回去不冲掉原卡的图片和音频', () async {
    const String back = 'cat<img src="cat.jpg">[sound:cat.mp3]';
    final String id = await add('猫', back);
    final SrsTableExport r = await export(SrsTableFormat.csv);
    final SrsImportReport report = await reimport(
      await parseSrsTextFile(r.path!),
    );
    expect(report.notesAdded, 0);
    expect((await store.note(id))!.field(lapis.fields[1].id), back);
  });

  for (final SrsTableFormat format in <SrsTableFormat>[
    SrsTableFormat.csv,
    SrsTableFormat.tsv,
  ]) {
    test('保留排版代码的 .${format.extension}：改完导回去更新原卡，媒体引用还在', () async {
      const String back = 'cat, "neko"\tx<br><img src="cat.jpg">[sound:a.mp3]';
      final String id = await add('#猫', back, tags: <String>['animal']);
      final SrsTableExport r = await export(format, keepHtml: true);
      final File edited = File(r.path!);
      await edited.writeAsString(
        (await edited.readAsString()).replaceFirst('cat, ', 'kitten, '),
      );
      final SrsTextFile f = await parseSrsTextFile(edited.path);
      expect(f.html, isTrue);
      expect(f.ifMatches, SrsTextDupeMode.update);
      expect(f.total, 1, reason: '# 开头的正面不能被当成注释行');
      final SrsImportReport report = await reimport(f);
      expect(report.notesAdded, 0);
      expect(report.notesUpdated, 1);
      final SrsNoteView after = (await store.note(id))!;
      expect(after.field(lapis.fields[0].id), '#猫');
      expect(
        after.field(lapis.fields[1].id),
        back.replaceFirst('cat, ', 'kitten, '),
      );
      expect(after.tags, <String>['animal']);
    });
  }

  test('只导出给定牌组的子树；没有笔记时不写文件', () async {
    final String jp = await store.ensureDeckPath('JP');
    final String n5 = await store.ensureDeckPath('JP::N5');
    final String en = await store.ensureDeckPath('EN');
    await add('猫', 'cat', deckId: n5);
    await add('dog', '犬', deckId: en);
    final SrsTableExport r = await export(SrsTableFormat.tsv, deckId: jp);
    expect(r.notes, 1);
    expect((await parseSrsTextFile(r.path!)).rows.single.first, '猫');

    final String empty = await store.ensureDeckPath('Empty');
    final SrsTableExport none = await exportSrsTable(
      store: store,
      directory: tmp,
      baseName: 'none',
      deckId: empty,
      options: const SrsTableExportOptions(format: SrsTableFormat.csv),
    );
    expect(none.path, isNull);
    expect(File('${tmp.path}/none.csv').existsSync(), isFalse);
  });

  test('多个笔记类型：.csv 每类型一个文件装进 .zip；.xlsx 每类型一张表', () async {
    final String cloned = await store.cloneNoteType(lapis.id, 'A/B: lapis');
    final SrsNoteTypeView other = (await store.noteType(cloned))!;
    await add('猫', 'cat');
    await add('犬', 'dog', type: other);

    final SrsTableExport csv = await export(SrsTableFormat.csv);
    expect(csv.notes, 2);
    expect(csv.path, endsWith('out-csv.zip'));
    final Archive zip = ZipDecoder().decodeBytes(
      await File(csv.path!).readAsBytes(),
    );
    expect(zip.files.map((ArchiveFile f) => f.name), <String>{
      'Lapis.csv',
      'A_B_ lapis.csv',
    });
    expect(
      utf8.decode(zip.findFile('A_B_ lapis.csv')!.content as List<int>),
      allOf(contains('#notetype:A/B: lapis\n'), contains('犬')),
    );

    final SrsTableExport xlsx = await export(SrsTableFormat.xlsx);
    expect(xlsx.path, endsWith('out.xlsx'));
    final _Book book = _Book.read(File(xlsx.path!));
    expect(book.sheets.keys, unorderedEquals(<String>['Lapis', 'A B  lapis']));
    final List<List<String>> rows = book.sheets['Lapis']!;
    expect(rows.first.first, lapis.fields.first.name);
    expect(rows.first.last, 'Tags', reason: '.xlsx 只用来看，不带 GUID');
    expect(rows[1].take(2), <String>['猫', 'cat']);
  });

  test('后台 isolate 导出与当前 isolate 逐字节相同', () async {
    await add('猫', 'cat<br>neko');
    final List<int> here = await File(
      (await export(SrsTableFormat.csv)).path!,
    ).readAsBytes();
    final SrsTableExport bg = await exportSrsTableInBackground(
      store: store,
      directory: tmp,
      baseName: 'bg',
      options: const SrsTableExportOptions(format: SrsTableFormat.csv),
    );
    expect(await File(bg.path!).readAsBytes(), here);
  });

  group('字段转纯文本', () {
    const Map<String, String> cases = <String, String>{
      '': '',
      'a<br>b<br/>c': 'a\nb\nc',
      '<div>a</div><div>b</div>': 'a\nb',
      'a\nb': 'a b',
      '<ruby>猫<rp>(</rp><rt>ねこ</rt><rp>)</rp></ruby>がいる': '猫がいる',
      '<style>.a{color:red}</style>x<!-- note -->': 'x',
      '1 &lt; 2 &amp;&nbsp;3': '1 < 2 & 3',
      '<img src="a.jpg">[sound:a.mp3]x': 'x',
      '<ul><li>one</li><li>two</li></ul>': 'one\ntwo',
      '<tr><td>a</td><td>b</td></tr>': 'a b',
    };
    cases.forEach((String html, String text) {
      test(jsonEncode(html), () => expect(srsFieldPlainText(html), text));
    });
  });

  group('.xlsx 写出', () {
    test('特殊字符、公式样文字、超长格、超行数续表', () async {
      final SrsXlsxWriter w = await SrsXlsxWriter.create(maxRows: 3);
      w.beginSheet('S', <String>['H']);
      w.addRow(<String>['=1+1 <&> "q"\u0001\r\nnext']);
      w.addRow(<String>['_x0041_']);
      w.addRow(<String>['x' * (kXlsxMaxCellLength + 5)]);
      final File out = File('${tmp.path}/w.xlsx');
      await w.close(out);
      expect(w.truncatedCells, 1);
      final _Book book = _Book.read(out);
      expect(book.sheets.keys, <String>['S', 'S (2)']);
      expect(book.sheets['S'], <List<String>>[
        <String>['H'],
        <String>['=1+1 <&> "q"\nnext'],
        <String>['_x005F_x0041_'],
      ]);
      expect(book.sheets['S (2)']!.first, <String>['H']);
      expect(book.sheets['S (2)']![1].single.length, kXlsxMaxCellLength);
      expect(book.formulas, 0);
    });

    test('表名：非法字符、长度、重名、保留名', () {
      expect(xlsxSheetName('a[b]:c', const <String>[]), 'a b  c');
      expect(xlsxSheetName('x' * 40, const <String>[]).length, 31);
      expect(xlsxSheetName('Lapis', const <String>['lapis']), 'Lapis (2)');
      expect(xlsxSheetName('History', const <String>[]), 'Sheet History');
      expect(xlsxSheetName("''", const <String>[]), 'Sheet');
      expect(
        <int>[0, 25, 26, 701, 702].map((int i) => xlsxColumnName(i)),
        <String>['A', 'Z', 'AA', 'ZZ', 'AAA'],
      );
    });
  });

  test('导出选择的持久化：旧值（只有 .apkg 开关）照读，坏格式回落 .apkg', () {
    const SrsAnkiExportOptions anki = SrsAnkiExportOptions(
      withScheduling: false,
    );
    expect(
      SrsExportSettings.fromJson(anki.toJson()),
      const SrsExportSettings(anki: anki),
    );
    const SrsExportSettings all = SrsExportSettings(
      format: SrsExportFormat.tsv,
      anki: anki,
      keepHtml: true,
    );
    expect(SrsExportSettings.fromJson(all.toJson()), all);
    expect(
      SrsExportSettings.fromJson(const <String, Object?>{'format': 'pdf'}),
      const SrsExportSettings(),
    );
  });
}

/// 按 XML 真读一遍工作簿：表名 → 行 → 格。
class _Book {
  _Book(this.sheets, this.formulas);

  factory _Book.read(File file) {
    final Archive zip = ZipDecoder().decodeBytes(file.readAsBytesSync());
    XmlDocument part(String name) => XmlDocument.parse(
      utf8.decode(zip.findFile(name)!.content as List<int>),
    );
    final Map<String, String> targets = <String, String>{
      for (final XmlElement r in part(
        'xl/_rels/workbook.xml.rels',
      ).findAllElements('Relationship'))
        r.getAttribute('Id')!: r.getAttribute('Target')!,
    };
    // 每个部件都是合法 XML。
    for (final ArchiveFile f in zip.files) {
      part(f.name);
    }
    int formulas = 0;
    final Map<String, List<List<String>>> sheets =
        <String, List<List<String>>>{};
    for (final XmlElement s in part(
      'xl/workbook.xml',
    ).findAllElements('sheet')) {
      final XmlDocument doc = part('xl/${targets[s.getAttribute('r:id')]}');
      formulas += doc.findAllElements('f').length;
      sheets[s.getAttribute('name')!] = <List<String>>[
        for (final XmlElement row in doc.findAllElements('row'))
          <String>[
            for (final XmlElement t in row.findAllElements('t')) t.innerText,
          ],
      ];
    }
    return _Book(sheets, formulas);
  }

  final Map<String, List<List<String>>> sheets;
  final int formulas;
}
