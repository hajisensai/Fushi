// 分词服务：宿主一侧唯一的「文本 → 词」入口。
//
// 分词是引擎 isolate 里的一条命令（`FushiDicts.tokenize`，最长匹配、一次 FFI 切完
// 整段），宿主 isolate 上没有同步的分词：
//
//   [TokenizationService.words] 异步取——结果进缓存，同一句只分一次；
//   [TokenizationService.peek]  同步看缓存——build 里「这句刚分过」时省掉未分词那一帧。
//
// 要在同步步进里用分词结果的调用方（手柄按词步进）先 `await words(句子)`，再把**拿到
// 的那份**切分作为值交给纯函数——没有「从缓存里再读一次、读不到就退化」的隐式协议。
//
// 缓存与在飞登记按句（原文）为键，跟着两个代次与扫描窗口整体失效：宿主侧内容代次
// [FushiDicts.contentGeneration]（排期 / 派生登记各加一，发出之后的内容命令一定按新
// 集合算）加上引擎快照代次 `EngineSnapshot.serial`（引擎装好新集合、或映射被释放 /
// 引擎被销毁推新快照时换）。词典集合一变，旧切分一条都不能再用，换代之前发出的在飞
// 分词也不给换代之后的同句调用复用。
library;

import 'dart:async';
import 'dart:collection';

import '../engine/fushidicts.dart';

/// 一段文本的切分 + 每段读音。
typedef WordWithReading = ({String text, String reading});

/// 见文件头。全部静态：缓存是宿主 isolate 局部的。
abstract final class TokenizationService {
  /// 缓存的句数上限（texthooker 一屏几十行、字幕一句一条，几百条足够盖住回看）。
  static const int _maxEntries = 512;

  /// 缓存的原文总码元上限（约 0.5 MB 的 UTF-16，加上切出来的子串同量级）。
  static const int _maxChars = 256 * 1024;

  static final LinkedHashMap<String, List<String>> _cache =
      LinkedHashMap<String, List<String>>();
  static final Map<String, Future<List<String>>> _inFlight =
      <String, Future<List<String>>>{};
  static int _chars = 0;
  static String _boundKey = '';

  /// 这一刻的引擎代次 + 扫描窗口（缓存与在飞登记的有效期）。
  static String _currentKey() =>
      '${FushiDicts.contentGeneration}:${FushiDicts.snapshot.serial}:'
      '${FushiDicts.scanLength}';

  /// 缓存跟上引擎当前代次与扫描窗口；变了就把缓存与在飞登记整体作废（在飞的命令
  /// 照常把结果交给发起它的调用方，只是不再被新调用复用、也不进缓存）。
  static void _bind() {
    final String key = _currentKey();
    if (key == _boundKey) return;
    _boundKey = key;
    _cache.clear();
    _inFlight.clear();
    _chars = 0;
  }

  /// [text] 已经分好的词（各段按序拼回即原文）；还没分过（或词典集合变了）返回 null。
  /// 不发命令、不等待——给 build 用。
  static List<String>? peek(String text) {
    _bind();
    final List<String>? hit = _cache.remove(text);
    if (hit == null) return null;
    _cache[text] = hit; // 移到最新
    return hit;
  }

  /// [text] 的最长匹配分词。命中切首条结果的 matched 长度，未命中切一个 **UTF-16
  /// 码元**（未命中的增补平面字因此被劈成两个半码元碎片，BUG-3086 的调用方依赖这
  /// 一点）。各段按序拼回即原文。
  ///
  /// 引擎里没有装任何集合时是逐码元（没有词典就没有词）。同一代里同一句的并发调用
  /// 共用一次命令。命令失败（引擎 isolate 起不来、原生库加载失败……）Future 以那个
  /// 错误结束——不退化成逐码元，调用方自己决定怎么显示 / 重试。
  static Future<List<String>> words(String text) {
    if (text.isEmpty) return Future<List<String>>.value(const <String>[]);
    final List<String>? hit = peek(text);
    if (hit != null) return Future<List<String>>.value(hit);
    final Future<List<String>>? pending = _inFlight[text];
    if (pending != null) return pending;
    final Future<List<String>> request = _tokenize(text, _boundKey);
    _inFlight[text] = request;
    // 回调必须是语句体：`=> _inFlight.remove(text)` 会把被移除的 future（它自己）
    // 当返回值交给 whenComplete 去等，永远等不完。换代后同一句可能已登记了新一代的
    // 请求，只摘自己那一项。失败照样摘掉（下一次调用重新发命令 = 重试）。
    unawaited(
      request
          .then<void>((List<String> _) {}, onError: (Object _) {})
          .whenComplete(() {
            if (identical(_inFlight[text], request)) _inFlight.remove(text);
          }),
    );
    return request;
  }

  static Future<List<String>> _tokenize(String text, String issuedAt) async {
    final List<FushiTokenizedText>? results = await FushiDicts.tokenize(
      <String>[text],
      withReadings: false,
    );
    final FushiTokenizedText? r = results?.first;
    final List<String> words = r == null
        ? unsegmented(text)
        : slice(text, r.lengths);
    // 回信时快照已经是这次命令用的那一代（快照事件先于回信到达）；发出之后换过代
    // （排期 / 派生登记换了内容代次，装好 / 释放换了快照代次）的结果只交给发起方，
    // 不进缓存。
    _bind();
    if (_boundKey == issuedAt) _put(text, words);
    return words;
  }

  static void _put(String text, List<String> words) {
    if (text.length > _maxChars) return;
    if (_cache.remove(text) != null) _chars -= text.length;
    _cache[text] = words;
    _chars += text.length;
    while (_chars > _maxChars || _cache.length > _maxEntries) {
      final String oldest = _cache.keys.first;
      _cache.remove(oldest);
      _chars -= oldest.length;
    }
  }

  /// 批量分词 + 每段读音（每段 `lookup(段, 1)` 的首条读音，未命中为空串），一条命令
  /// 切完整批——浏览器扩展整页分词 / 查词浮层词块用。返回与 [texts] 等长、按序对应的
  /// 结果；引擎里没有集合时逐码元、读音为空（没有词典就没有词）。命令失败（含某段
  /// 原生分词失败）Future 以那个错误结束，与 [words] 同口径。不进按句缓存（带读音的
  /// 结果是另一份数据，调用方是一次性的整页请求）。
  static Future<List<List<WordWithReading>>> wordsWithReadings(
    List<String> texts,
  ) async {
    final List<FushiTokenizedText>? results =
        texts.every((String t) => t.isEmpty)
        ? null
        : await FushiDicts.tokenize(texts);
    return <List<WordWithReading>>[
      for (int i = 0; i < texts.length; i++)
        _withReadings(texts[i], results?[i]),
    ];
  }

  /// [text] 从 [index] 起的那个词：引擎在该位置的最长匹配，未命中为该位置的一个
  /// 码元；[index] 越界为空串。只把扫描窗口送过 isolate 边界，不整段分词。
  static Future<String> wordAt({
    required String text,
    required int index,
  }) async {
    if (index < 0 || index >= text.length) return '';
    final String rest = text.substring(index);
    final int length = await FushiDicts.matchedLength(rest);
    return length > 0 ? rest.substring(0, length) : text[index];
  }

  static List<WordWithReading> _withReadings(
    String text,
    FushiTokenizedText? r,
  ) {
    if (text.isEmpty || r == null) {
      return <WordWithReading>[
        for (final String c in unsegmented(text)) (text: c, reading: ''),
      ];
    }
    final List<String> words = slice(text, r.lengths);
    return <WordWithReading>[
      for (int i = 0; i < words.length; i++)
        (text: words[i], reading: r.readings[i]),
    ];
  }

  /// 还没有分词结果时的占位切分：逐 UTF-16 码元。
  static List<String> unsegmented(String text) => <String>[
    for (int i = 0; i < text.length; i++) text[i],
  ];

  /// 按每段码元数把 [text] 切开。
  static List<String> slice(String text, List<int> lengths) {
    final List<String> words = <String>[];
    int pos = 0;
    for (final int length in lengths) {
      words.add(text.substring(pos, pos + length));
      pos += length;
    }
    return words;
  }

  /// 测试收尾：清空缓存与在飞登记。
  static void resetForTest() {
    _cache.clear();
    _inFlight.clear();
    _chars = 0;
    _boundKey = '';
  }
}
