import 'dart:convert';
import 'dart:typed_data';

import 'package:fushi_dictionary/src/engine/fushidicts.dart';

/// 一段文本里的一个词元：UTF-16 起点 / 长度与词典形（原形）。
typedef LemmaToken = ({int start, int length, String lemma});

/// 查词弹窗「内容内搜索」变形匹配一次最多送来的文本段数与总字符数。超出的请求整批拒绝
/// （弹窗退回子串匹配），不截断——截断会让命中数静默少一截。
const int kLemmaTokensMaxTexts = 20000;
const int kLemmaTokensMaxChars = 600000;

/// 解原生 `fushidicts_corpus_terms` 的线格式（`N × {u32 M, M × {u32 start16, u32 len16,
/// u32 字节数, 词典形}}`）成 [count] 段词元。格式不对抛 [FormatException]。
List<List<LemmaToken>> decodeCorpusTermBytes(Uint8List bytes, int count) {
  final ByteData data = ByteData.sublistView(bytes);
  int at = 0;
  int u32() {
    if (at + 4 > bytes.length) {
      throw const FormatException('corpus terms: truncated');
    }
    final int v = data.getUint32(at, Endian.little);
    at += 4;
    return v;
  }

  final List<List<LemmaToken>> out = <List<LemmaToken>>[];
  for (int s = 0; s < count; s++) {
    final int n = u32();
    final List<LemmaToken> tokens = <LemmaToken>[];
    for (int i = 0; i < n; i++) {
      final int start = u32();
      final int length = u32();
      final int size = u32();
      if (at + size > bytes.length) {
        throw const FormatException('corpus terms: truncated lemma');
      }
      tokens.add((
        start: start,
        length: length,
        lemma: utf8.decode(
          Uint8List.sublistView(bytes, at, at + size),
          allowMalformed: true,
        ),
      ));
      at += size;
    }
    out.add(tokens);
  }
  return out;
}

/// 一批文本的词元与原形：本机词典引擎（与「我库里的例句」同一条原生词形还原
/// `fushidicts_corpus_terms`，词典验证过的变形还原，日英同一条路径）一次 FFI 处理整批，
/// 在后台作业 isolate 里跑。引擎里没装任何词典 / 随包原生库没有该导出时返回 null。
///
/// 查词弹窗的变形匹配（搜 take 命中 took / taken，搜 する 命中 した）三个宿主
/// （app 内弹窗、应用外覆盖窗、浏览器扩展经 `/api/lookup/lemmas`）都只走这一处。
Future<List<List<LemmaToken>>?> lemmaTokensFor(List<String> texts) async {
  if (texts.isEmpty) return const <List<LemmaToken>>[];
  try {
    return await FushiDicts.runWithCorpusTerms<List<List<LemmaToken>>>(
      (FushiCorpusTermsFn terms) =>
          decodeCorpusTermBytes(terms(texts), texts.length),
    );
  } on UnsupportedError {
    return null;
  }
}

/// 解弹窗 / 扩展送来的请求体 `{texts: [String…]}`；形状不对或超过上限返回 null。
List<String>? parseLemmaTokensRequest(Object? request) {
  if (request is! Map) return null;
  final Object? raw = request['texts'];
  if (raw is! List || raw.length > kLemmaTokensMaxTexts) return null;
  final List<String> texts = <String>[];
  int chars = 0;
  for (final Object? t in raw) {
    if (t is! String) return null;
    chars += t.length;
    if (chars > kLemmaTokensMaxChars) return null;
    texts.add(t);
  }
  return texts;
}

/// 回包的 JSON 形状：`{tokens: [[[start, length, lemma], …], …]}`，`tokens` 为 null =
/// 宿主给不出原形（弹窗退回子串匹配）。
Map<String, Object?> lemmaTokensToJson(List<List<LemmaToken>>? tokens) =>
    <String, Object?>{
      'tokens': tokens == null
          ? null
          : <List<List<Object>>>[
              for (final List<LemmaToken> segment in tokens)
                <List<Object>>[
                  for (final LemmaToken t in segment)
                    <Object>[t.start, t.length, t.lemma],
                ],
            ],
    };

/// [lemmaTokensToJson] 里 `tokens` 一项的逆：中转（远端回包、串流副屏的中继）收到的 JSON
/// 还原成词元；形状不对返回 null。
List<List<LemmaToken>>? lemmaTokensFromJson(Object? tokens) {
  if (tokens is! List) return null;
  final List<List<LemmaToken>> out = <List<LemmaToken>>[];
  for (final Object? segment in tokens) {
    if (segment is! List) return null;
    final List<LemmaToken> list = <LemmaToken>[];
    for (final Object? t in segment) {
      if (t is! List || t.length != 3) return null;
      final Object? start = t[0], length = t[1], lemma = t[2];
      if (start is! int || length is! int || lemma is! String) return null;
      list.add((start: start, length: length, lemma: lemma));
    }
    out.add(list);
  }
  return out;
}

/// 弹窗桥 `popupLemmas` 的完整回复（app 内弹窗与应用外覆盖窗共用）：解请求 → [resolve]
/// （缺省 = 本机引擎 [lemmaTokensFor]；结果来自别的设备时由宿主换成问那台设备）→ JSON
/// 形状。请求非法时 `tokens: null`。
Future<Map<String, Object?>> popupLemmasBridgeReply(
  Object? request, {
  Future<List<List<LemmaToken>>?> Function(List<String> texts)? resolve,
}) async {
  final List<String>? texts = parseLemmaTokensRequest(request);
  if (texts == null) return lemmaTokensToJson(null);
  return lemmaTokensToJson(await (resolve ?? lemmaTokensFor)(texts));
}
