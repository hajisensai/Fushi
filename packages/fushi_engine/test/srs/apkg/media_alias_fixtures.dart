// 媒体别名（运行时 BUG-5950、模板 / CSS 静态引用 BUG-5958）测试的合成夹具：带 / 不带脚本的笔记类型、任意下划线媒体的旧格式包、按内容寻址的
// 媒体落盘（与 SrsMediaStore 同样是 `<sha1>.<ext>`）。不含任何第三方牌组 / 模板内容。
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import 'apkg_test_support.dart';
import 'srs_apkg_import_test.dart' show crtSecs, legacyDconf;

const int kScriptNt = 1700000100001;
const int kScriptNt2 = 1700000100002;
const int kPlainNt = 1700000100003;

/// 运行时拼媒体名的正面模板（合成）。
const String kScriptFront =
    '{{Front}}<div id="bg"></div><script>'
    "var kind = document.body.classList.contains('night') ? 'night' : 'day';"
    "document.getElementById('bg').style.backgroundImage = "
    "'url(_bg_' + kind + '.webp)';</script>";

/// 本机名：与 SrsMediaStore 一样按内容 sha1 + 原扩展名。
String storedNameOf(String name, List<int> bytes) {
  final int dot = name.lastIndexOf('.');
  final String ext = dot < 0 ? '' : name.substring(dot);
  return '${sha1.convert(bytes)}$ext';
}

/// 导入用的媒体落盘：按内容寻址（同内容同名，不同内容不同名）。
///
/// 与 SrsMediaStore.storeHashed 一样直接拿导入器在媒体 worker 里算好的 [digest] 定名、不自己再算
/// （BUG-5927）；断言里的期望名用 [storedNameOf] 独立按字节算，所以 [digest] 算错会直接对不上。
Future<String> contentAddressedSink(
  String name,
  Uint8List bytes,
  String digest,
) async {
  final int dot = name.lastIndexOf('.');
  final String ext = dot < 0 ? '' : name.substring(dot);
  return '$digest$ext';
}

/// 两个字段（Front / Back）、一张模板的普通笔记类型。
Map<String, Object?> aliasModel(
  int id,
  String name, {
  required String qfmt,
  String afmt = '{{FrontSide}}<hr id=answer>{{Back}}',
  String css = '.card { color: black; }',
  int mod = 100,
}) => <String, Object?>{
  'id': id,
  'name': name,
  'type': 0,
  'mod': mod,
  'css': css,
  'flds': <Object?>[
    <String, Object?>{'name': 'Front', 'ord': 0, 'id': id * 10 + 1},
    <String, Object?>{'name': 'Back', 'ord': 1, 'id': id * 10 + 2},
  ],
  'tmpls': <Object?>[
    <String, Object?>{
      'name': 'Card 1',
      'ord': 0,
      'qfmt': qfmt,
      'afmt': afmt,
      'id': id * 10 + 3,
    },
  ],
};

/// 旧格式包：[models] 里每个笔记类型带一条笔记（一张新卡，在默认牌组），[media] 是「包内名 → 字节」。
/// [noteFields] 给出第 i 条笔记的字段值（缺省 `front i` / `back i`）。
Uint8List aliasApkg({
  required List<Map<String, Object?>> models,
  required Map<String, List<int>> media,
  List<List<String>> noteFields = const <List<String>>[],
}) {
  final List<String> names = media.keys.toList();
  return zipOf(<String, List<int>>{
    'collection.anki21': buildLegacyCollection(
      crtSecs: crtSecs,
      conf: <String, Object?>{'rollover': 4, 'localOffset': 0},
      models: <String, Object?>{
        for (final Map<String, Object?> m in models) '${m['id']}': m,
      },
      decks: <String, Object?>{
        '1': <String, Object?>{'id': 1, 'name': 'Default', 'dyn': 0, 'conf': 1},
      },
      dconf: legacyDconf(),
      notes: <FxNote>[
        for (final (int i, Map<String, Object?> m) in models.indexed)
          FxNote(
            id: 1700000000000 + i,
            guid: 'alias-${m['id']}',
            mid: m['id']! as int,
            fields: i < noteFields.length
                ? noteFields[i]
                : <String>['front $i', 'back $i'],
            cards: <FxCard>[FxCard(id: 900 + i, ord: 0, did: 1)],
          ),
      ],
    ),
    'media': utf8.encode(
      jsonEncode(<String, String>{
        for (final (int i, String n) in names.indexed) '$i': n,
      }),
    ),
    for (final (int i, String n) in names.indexed) '$i': media[n]!,
  });
}
