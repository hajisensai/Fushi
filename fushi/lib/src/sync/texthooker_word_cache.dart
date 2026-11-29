import 'package:flutter/foundation.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart';

/// 台词行分词结果缓存（工作台实时台词列表用）。
///
/// 分词是词典引擎 isolate 里的一条命令（[TokenizationService.words]），build 里拿不到
/// 同步结果。过渡表现：**先显示未分词文本，分词到了再补上**——[wordsFor] 对还没分过的
/// (id, 文本) 先返回整行作为一段（各段拼回即原文的不变式照样成立），同时发起分词；
/// 结果回来后写进缓存并调 [onChanged]（页面 setState 重建一次）。同一 (id, 文本) 只发起
/// 一次、只补一次，之后每次 rebuild 都是同一份分好的词，不会再闪。
///
/// 判据是「id + 文本」而不是只认 id：渐进折叠
/// （[TexthookerService.foldProgressiveLines]）会**复用最早那条的 id 并把文本换成
/// 合并后的整句**，只认 id 的话列表永远停在第一次入缓存的前缀（真机：本句音轨面板
/// 已是「エル・プサイ・コングルゥ」，列表那条还停在「エル・プ」）。
///
/// **分词失败不吞**（口径同 `native_always_no_fallback`）：失败的行留在未分词态并记为
/// 失败，[failure] 给出最近一次的错误（页面据此显示错误条与「重试」），错误本身经
/// [FlutterError.reportError] 交给全局错误通道。失败之后新来的行也不再发命令（引擎
/// 起不来时每来一行就失败一次没有意义），直到 [retry]——它把失败的行连同期间攒下的
/// 未分词行重新发一遍。
class TexthookerWordCache {
  TexthookerWordCache({
    required void Function() onChanged,
    int maxEntries = 800,
  }) : this.withTokenizer(
         onChanged: onChanged,
         maxEntries: maxEntries,
         words: TokenizationService.words,
         peek: TokenizationService.peek,
       );

  /// 单测用：换掉引擎命令（[words]）与按句缓存（[peek]）。
  @visibleForTesting
  TexthookerWordCache.withTokenizer({
    required void Function() onChanged,
    required Future<List<String>> Function(String text) words,
    List<String>? Function(String text)? peek,
    int maxEntries = 800,
  }) : _onChanged = onChanged,
       _words = words,
       _peek = peek ?? _noPeek,
       _maxEntries = maxEntries;

  static List<String>? _noPeek(String _) => null;

  final void Function() _onChanged;
  final Future<List<String>> Function(String text) _words;
  final List<String>? Function(String text) _peek;
  final int _maxEntries;
  final Map<String, _CachedWords> _cache = <String, _CachedWords>{};

  /// 最近一次分词失败的错误；null = 没有未处理的失败。
  Object? get failure => _failure;
  Object? _failure;

  int get length => _cache.length;

  /// [id] 行、当前文本为 [text] 的分词结果；还没分好（或分词失败）时是 `[text]`
  /// （未分词的一整段）。
  List<String> wordsFor(String id, String text) {
    final _CachedWords? cached = _cache[id];
    if (cached != null && cached.text == text) return cached.words;
    // 这句刚在别处分过（回看、折叠回同一句）就直接用，连「未分词」那一帧都不出现。
    final List<String>? ready = _peek(text);
    final _CachedWords entry = ready != null
        ? _CachedWords(text, ready, _WordsState.ready)
        : _CachedWords(text, <String>[text], _WordsState.pending);
    _put(id, entry);
    if (ready == null && _failure == null) _request(id, text);
    return entry.words;
  }

  /// 重新分词：失败的行与失败期间攒下没发的行各发一次命令。
  void retry() {
    if (_failure == null) return;
    _failure = null;
    final List<MapEntry<String, _CachedWords>> again =
        <MapEntry<String, _CachedWords>>[
          for (final MapEntry<String, _CachedWords> e in _cache.entries)
            if (e.value.state != _WordsState.ready) e,
        ];
    for (final MapEntry<String, _CachedWords> e in again) {
      _cache[e.key] = _CachedWords(
        e.value.text,
        e.value.words,
        _WordsState.pending,
      );
      _request(e.key, e.value.text);
    }
    _onChanged();
  }

  void _put(String id, _CachedWords entry) {
    // 覆盖同 id 旧项时先删再插，保持「最近写入在末尾」的淘汰序。
    _cache.remove(id);
    _cache[id] = entry;
    if (_cache.length > _maxEntries) {
      _cache.remove(_cache.keys.first);
    }
  }

  Future<void> _request(String id, String text) async {
    final List<String> words;
    try {
      words = await _words(text);
    } catch (error, stack) {
      // 这一行停在未分词态、记为失败；页面显示错误条，用户点重试再发。
      if (_cache[id]?.text == text) {
        _cache[id] = _CachedWords(text, <String>[text], _WordsState.failed);
      }
      _failure = error;
      _onChanged();
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stack,
          library: 'texthooker',
          context: ErrorDescription('while splitting a texthooker line'),
        ),
      );
      return;
    }
    // 回来时这一行已经换了文本（渐进折叠）或被淘汰：那一份自有它自己的请求。
    if (_cache[id]?.text != text) return;
    _cache[id] = _CachedWords(text, words, _WordsState.ready);
    _onChanged();
  }
}

enum _WordsState { pending, ready, failed }

class _CachedWords {
  const _CachedWords(this.text, this.words, this.state);

  final String text;
  final List<String> words;
  final _WordsState state;
}
