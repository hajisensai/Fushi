// 分词服务：宿主一侧唯一的「文本 → 词」入口。
//
// 分词是引擎 isolate 里的一条命令（`FushiDicts.tokenize`，最长匹配、一次 FFI 切完
// 整段），宿主 isolate 上没有同步的分词。要在 build / 同步步进里用分词结果的调用方
// （texthooker 行、暂停句扫词）走「先显示未分词文本、分词到了再补上」：
//
//   [TokenizationService.peek]  同步看缓存——有就直接用；
//   [TokenizationService.words] 异步取——结果进缓存，同一句只分一次、只补一次。
//
// 缓存按句（原文）为键，跟着引擎实例代次与扫描窗口整体失效：词典集合一变引擎就换
// 新实例（`EngineSnapshot.serial`），旧切分一条都不能再用。
library;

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
  static int _boundSerial = -1;
  static int _boundScanLength = -1;

  /// 缓存跟上引擎当前代次与扫描窗口；任一变了就整体作废。
  static void _bind() {
    final int serial = FushiDicts.snapshot.serial;
    final int scanLength = FushiDicts.scanLength;
    if (serial == _boundSerial && scanLength == _boundScanLength) return;
    _boundSerial = serial;
    _boundScanLength = scanLength;
    _cache.clear();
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

  /// 同步的切分：分过就是分好的词，没分过就是逐码元的占位切分（**不**发起分词）。
  /// 给「步进前已经 `await` 过 [words]」的同步消费者（手柄按词步进的纯函数）当默认
  /// 分词器：没等过就退化成逐字步进，不会拿到半套结果。
  static List<String> peekOrUnsegmented(String text) =>
      peek(text) ?? unsegmented(text);

  /// [text] 的最长匹配分词。命中切首条结果的 matched 长度，未命中切一个 **UTF-16
  /// 码元**（未命中的增补平面字因此被劈成两个半码元碎片，BUG-3086 的调用方依赖这
  /// 一点）。各段按序拼回即原文。
  ///
  /// 引擎里没有装任何集合 / 原生失败时退化成逐码元。同一句并发调用共用一次命令。
  static Future<List<String>> words(String text) {
    if (text.isEmpty) return Future<List<String>>.value(const <String>[]);
    final List<String>? hit = peek(text);
    if (hit != null) return Future<List<String>>.value(hit);
    // 回调必须是语句体：`=> _inFlight.remove(text)` 会把被移除的 future（它自己）
    // 当返回值交给 whenComplete 去等，永远等不完。
    return _inFlight[text] ??= _tokenize(text).whenComplete(() {
      _inFlight.remove(text);
    });
  }

  static Future<List<String>> _tokenize(String text) async {
    final List<FushiTokenizedText?>? results = await FushiDicts.tokenize(
      <String>[text],
      withReadings: false,
    );
    final FushiTokenizedText? r = results?.first;
    final List<String> words = r == null
        ? unsegmented(text)
        : slice(text, r.lengths);
    // 回信时快照已经是这次命令用的那一代（快照事件先于回信到达）。
    _bind();
    _put(text, words);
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
  /// 切完整批——浏览器扩展整页分词用。返回与 [texts] 等长、按序对应的结果；引擎里
  /// 没有集合、某段原生失败时该段退化成逐码元、读音为空。不进按句缓存（带读音的
  /// 结果是另一份数据，调用方是一次性的整页请求）。
  static Future<List<List<WordWithReading>>> wordsWithReadings(
    List<String> texts,
  ) async {
    final List<FushiTokenizedText?>? results =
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
    _boundSerial = -1;
    _boundScanLength = -1;
  }
}
