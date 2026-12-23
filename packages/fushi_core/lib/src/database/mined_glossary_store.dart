/// 制卡释义的存取：长样式抽出去重、读时拼回（表语义见 mined_glossary_tables.dart）。
///
/// 拼回必须与写入时逐字节相同。抽出的只是 `<style …>` 与 `</style>` 之间的正文，标签留在
/// 原处，位置单独记在引用行里——标记正文里没有任何占位符，释义原文写什么都不会被误认。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import 'database.dart';
import 'database_sql_keys.dart';

/// 样式正文（UTF-16 码元数）到这么长才抽出：更短的不值一行引用。只影响新写入怎么存，
/// 改它不影响已有行的读取。
const int kMinedGlossaryStyleMinChars = 256;

const String _styleOpen = '<style';
const String _styleClose = '</style>';

/// 文本列读回时开头的 U+FEFF 会被 UTF-8 解码丢掉，所以抽出的正文与标记都不能以它开头。
const int _bom = 0xFEFF;

int _skipBom(String text, int from) {
  int i = from;
  while (i < text.length && text.codeUnitAt(i) == _bom) {
    i++;
  }
  return i;
}

/// 抽走样式后的释义。
typedef SplitMinedGlossary = ({
  String markup,
  List<({int position, String css})> styles,
});

/// 把 [html] 里够长的样式正文抽出来。[joinMinedGlossary] 是逆运算。
SplitMinedGlossary splitMinedGlossary(String html) {
  final List<({int position, String css})> styles =
      <({int position, String css})>[];
  final StringBuffer markup = StringBuffer();
  int copied = 0;
  int from = 0;
  while (true) {
    final int open = html.indexOf(_styleOpen, from);
    if (open < 0) break;
    final int tagEnd = html.indexOf('>', open);
    if (tagEnd < 0) break;
    final int close = html.indexOf(_styleClose, tagEnd + 1);
    if (close < 0) break;
    final int body = _skipBom(html, tagEnd + 1);
    if (close - body >= kMinedGlossaryStyleMinChars) {
      markup.write(html.substring(copied, body));
      styles.add((position: markup.length, css: html.substring(body, close)));
      copied = close;
    }
    from = close + _styleClose.length;
  }
  if (styles.isEmpty) return (markup: html, styles: styles);
  markup.write(html.substring(copied));
  return (markup: markup.toString(), styles: styles);
}

/// 把 [styles]（按位置升序）插回 [markup]。
String joinMinedGlossary(
  String markup,
  Iterable<({int position, String css})> styles,
) {
  final StringBuffer html = StringBuffer();
  int copied = 0;
  for (final ({int position, String css}) s in styles) {
    html
      ..write(markup.substring(copied, s.position))
      ..write(s.css);
    copied = s.position;
  }
  if (copied == 0) return markup;
  html.write(markup.substring(copied));
  return html.toString();
}

/// 写制卡历史 [glossaries]（id → 释义）的释义。每条历史只写一次（历史行插入的同一事务里、
/// 或 v190 搬存量时）；空释义不占行。[styleIds] 是同一事务里多次调用共用的「正文 → 样式 id」。
Future<void> insertMinedGlossaries(
  FushiDatabase db,
  Map<int, String> glossaries, {
  Map<String, int>? styleIds,
}) async {
  final Map<String, int> ids = styleIds ?? <String, int>{};
  final List<MinedGlossariesCompanion> bodies = <MinedGlossariesCompanion>[];
  final List<MinedGlossaryStyleRefsCompanion> refs =
      <MinedGlossaryStyleRefsCompanion>[];
  for (final MapEntry<int, String> e in glossaries.entries) {
    // 整条开头的 U+FEFF 本来就读不回来；先去掉，样式位置才按读回的标记算。
    final String html = e.value.substring(_skipBom(e.value, 0));
    if (html.isEmpty) continue;
    final SplitMinedGlossary split = splitMinedGlossary(html);
    bodies.add(
      MinedGlossariesCompanion.insert(
        minedSentenceId: Value<int>(e.key),
        markup: split.markup,
      ),
    );
    for (final ({int position, String css}) s in split.styles) {
      refs.add(
        MinedGlossaryStyleRefsCompanion.insert(
          minedSentenceId: e.key,
          position: s.position,
          styleId: ids[s.css] ??= await _styleIdOf(db, s.css),
        ),
      );
    }
  }
  if (bodies.isEmpty) return;
  await db.batch((Batch b) {
    b
      ..insertAll(db.minedGlossaries, bodies)
      ..insertAll(db.minedGlossaryStyleRefs, refs);
  });
}

Future<int> _styleIdOf(FushiDatabase db, String css) async {
  final $MinedGlossaryStylesTable t = db.minedGlossaryStyles;
  final String hash = sha256.convert(utf8.encode(css)).toString();
  final int? existing =
      await (db.selectOnly(t)
            ..addColumns(<Expression<Object>>[t.id])
            ..where(t.contentHash.equals(hash)))
          .map((TypedResult r) => r.read(t.id)!)
          .getSingleOrNull();
  return existing ??
      await db
          .into(t)
          .insert(
            MinedGlossaryStylesCompanion.insert(contentHash: hash, css: css),
          );
}

/// 制卡历史 [ids] 的释义，按 id；没有释义的不在里面。
///
/// [withStyles] 为 false 时不读样式表，长样式的正文留空（`<style></style>`）：只要释义文字
/// 的地方（桌面小组件）用。
Future<Map<int, String>> loadMinedGlossaries(
  FushiDatabase db,
  Iterable<int> ids, {
  required bool withStyles,
}) async {
  final Set<int> wanted = ids.toSet();
  if (wanted.isEmpty) return const <int, String>{};
  Future<Map<int, String>> markups() async => <int, String>{
    for (final MinedGlossaryRow r
        in await (db.select(db.minedGlossaries)..where(
              ($MinedGlossariesTable t) => t.minedSentenceId.isInKeys(wanted),
            ))
            .get())
      r.minedSentenceId: r.markup,
  };
  if (!withStyles) return markups();
  // 标记、引用、样式要是同一时刻的：中间插进一次删除会拼出缺样式的释义。
  return db.transaction(() async {
    final Map<int, String> out = await markups();
    final Map<int, List<MinedGlossaryStyleRefRow>> refs =
        <int, List<MinedGlossaryStyleRefRow>>{};
    for (final MinedGlossaryStyleRefRow r
        in await (db.select(db.minedGlossaryStyleRefs)
              ..where(
                ($MinedGlossaryStyleRefsTable t) =>
                    t.minedSentenceId.isInKeys(wanted),
              )
              ..orderBy(<OrderClauseGenerator<$MinedGlossaryStyleRefsTable>>[
                ($MinedGlossaryStyleRefsTable t) =>
                    OrderingTerm.asc(t.minedSentenceId),
                ($MinedGlossaryStyleRefsTable t) =>
                    OrderingTerm.asc(t.position),
              ]))
            .get()) {
      (refs[r.minedSentenceId] ??= <MinedGlossaryStyleRefRow>[]).add(r);
    }
    if (refs.isEmpty) return out;
    final Set<int> styleIds = <int>{
      for (final List<MinedGlossaryStyleRefRow> l in refs.values)
        for (final MinedGlossaryStyleRefRow r in l) r.styleId,
    };
    final Map<int, String> css = <int, String>{
      for (final MinedGlossaryStyleRow s in await (db.select(
        db.minedGlossaryStyles,
      )..where(($MinedGlossaryStylesTable t) => t.id.isInKeys(styleIds))).get())
        s.id: s.css,
    };
    refs.forEach((int id, List<MinedGlossaryStyleRefRow> l) {
      out[id] = joinMinedGlossary(out[id]!, <({int position, String css})>[
        for (final MinedGlossaryStyleRefRow r in l)
          (position: r.position, css: css[r.styleId]!),
      ]);
    });
    return out;
  });
}
