import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_dictionary/fushi_dictionary.dart' show FushiRubySpan;

import 'package:fushi/src/media/audiobook/mining_audio_clip.dart';

/// 「选择句子上下文」对话框里可被手改文本的三种槽位。
///
/// 用来在 UI ↔ 宿主 ↔ 草稿之间指明「改的是哪一句」，避免各层用裸字符串
/// （'prev'/'current'/'next'）互相比较。[SentenceContextSlot.current] 的 index 恒为 0
/// （当前句只有一句，且不在草稿列表里，见 [MiningSentenceDraft.currentSentenceEdit]）。
enum SentenceContextSlot { prev, current, next }

/// 单句草稿条目：一次查词时累积的「这一句」+ 可选句子音频区间。
///
/// [sentence] 永远是宿主裁好的整句文本（reader `getSentenceContext`）。
/// [audioRange] 只有有声书/歌词模式才有值，纯阅读时为 null。多句合并制卡时由
/// [MiningSentenceDraft] 把各条 [audioRange] 收敛成首句起→末句止的合并区间；跨章/
/// 跨音频文件无法合并时退化为「只合文本」（[mergeMiningAudioRanges] 返回 null）。
///
/// [editedSentence] 是用户在「选择句子上下文」对话框里手改后的文本（未改为 null）。
/// **只改卡片文本、不改音频身份**——与 galgame hook 制卡的 `sentenceOverride` 同一
/// 纪律：[audioRange] 恒为宿主按原句算出的区间，手改错别字/删旁白不该让试听与写卡
/// 的音频区间跟着漂。
class MiningDraftSentence {
  const MiningDraftSentence({
    required this.sentence,
    this.audioRange,
    this.rubySpans = const <FushiRubySpan>[],
    this.editedSentence,
    this.removed = false,
  });

  final String sentence;
  final List<FushiRubySpan> rubySpans;
  final AudioPlaybackRange? audioRange;

  /// 用户手改后的文本；null = 没改过，用 [sentence]。
  ///
  /// 空串 `''` 是合法的手改值，意为**只去掉这句的文字、保留它的音频**：
  /// [joinMinedSentences] 丢弃空句，故卡片文本里没有这一句；而
  /// [MiningSentenceDraft.composeAudioRange] 只按 [removed] 过滤，这句的音频区间
  /// 照旧参与合并。与 [removed]（文字和音频都去掉）是两种不同的操作。
  final String? editedSentence;

  /// 用户在对话框里把这句从卡片里移除了（仍占着上下文的一个位置，可恢复）。
  ///
  /// 用来剔掉夹在中间的旁白/语气词：「−」按钮只能从两端减句，中间那句没别的办法
  /// 拿掉。被移除的句子**既不进卡片文本，也不参与音频区间合并**——它不再是这张卡的
  /// 一部分（夹在中间时合并区间首尾不变，音频照旧连续；在两端时区间随之收窄）。
  /// 只想去掉文字、保留音频时用 `editedSentence == ''`，不用它。
  final bool removed;

  /// 参与合成/预览的实际文本（改过用改后的，没改用原句）。
  String get effectiveSentence => editedSentence ?? sentence;

  /// 换一份手改文本（保留原句、音频区间与移除状态）。[edited] 传 null 还原成原句。
  MiningDraftSentence withEditedSentence(String? edited) => MiningDraftSentence(
    sentence: sentence,
    audioRange: audioRange,
    rubySpans: rubySpans,
    editedSentence: edited,
    removed: removed,
  );

  /// 换一份移除状态（保留原句、手改文本与音频区间）。
  MiningDraftSentence withRemoved(bool value) => MiningDraftSentence(
    sentence: sentence,
    audioRange: audioRange,
    rubySpans: rubySpans,
    editedSentence: editedSentence,
    removed: value,
  );
}

/// [MiningSentenceDraft.snapshot] 的结果，不随草稿后续改动变化。
class MiningDraftSnapshot {
  MiningDraftSnapshot._(MiningSentenceDraft draft)
    : _prev = draft._prev,
      _next = draft._next,
      _contextEdits = Map<String, String>.of(draft._contextEdits),
      _removedContext = Set<String>.of(draft._removedContext),
      _currentEdit = draft._currentEdit,
      _clearOnUnlock = draft._clearOnUnlock;

  final List<MiningDraftSentence> _prev;
  final List<MiningDraftSentence> _next;
  final Map<String, String> _contextEdits;
  final Set<String> _removedContext;
  final String? _currentEdit;
  final bool _clearOnUnlock;
}

/// 草稿里前文 / 后文此刻各有几句（见 [MiningSentenceDraft.contextCounts]）。
typedef SentenceContextCounts = ({int prev, int next});

/// 没有任何上下文句。
const SentenceContextCounts kNoSentenceContext = (prev: 0, next: 0);

/// 会话级「查词窗口多句合一制卡」草稿缓冲（TODO-393 句子上下文再设计）。
///
/// 数据模型语义（TODO-393 取代 TODO-382 的「单按钮逐句追加」；TODO-405 弹窗 UI 改➕➖
/// 递增递减步进器）：草稿不再是一串自由累积的句子，而是围绕「当前正查句」的**有方向上
/// 下文**——[prevSentences]（上 N 句，紧挨当前句之前）与 [nextSentences]（下 N 句，紧挨
/// 当前句之后）。用户在弹窗里点➕➖递增/递减「上 N 句 / 下 N 句」时，宿主一次性把那 N 句
/// 解析出来 [setContext] 设进来（**整体替换**而非追加），故步进器把句数升到 2 会整体覆盖
/// 句数 1，不会越攒越多。制卡时 [composeText] 按「上 → 当前 → 下」顺序合成 sentence 字段，
/// 音频区间按同序合并。
///
/// 为什么要整体替换而非逐句追加：用户原话「+句改成上 1/2/3…句、下 1/2/3…句（点➕➖递增
/// 递减）」——这是一个「选多少句上下文」的标量选择，不是「再加一句」的累加动作。换词查询
/// （新 lookup）时宿主 [clear]，故每次查词的上下文都从零开始，不带上一个词的句子（修缓存
/// 串味）。
///
/// 三表面（书籍/有声书/视频）共用同一套草稿模型。
///
/// 纯状态容器：不持有任何 UI/平台句柄，可单测。
class MiningSentenceDraft {
  List<MiningDraftSentence> _prev = const <MiningDraftSentence>[];
  List<MiningDraftSentence> _next = const <MiningDraftSentence>[];

  /// 上下文句的手改文本表：**键是原句（trim 后）**，不是下标。
  ///
  /// 为什么不用下标：[setContext] 是整体替换，宿主按新句数重新解析一遍上下文，
  /// 「前加一句」会把已有的前文句整体后移一位——用下标记编辑，用户改完一句再点
  /// 一次「＋」，改动就贴到了别的句子上。原句文本在加减句数时不变，故用它做键，
  /// 编辑能稳定跟着那一句走。代价：同一段里出现两遍的完全相同的句子会被一起改，
  /// 这在语义上也说得通（同样的原句改成同样的新句），故不额外做去重。
  final Map<String, String> _contextEdits = <String, String>{};

  /// 被用户移除的上下文句，键同 [_contextEdits]（原句 trim 后）——加减句数后
  /// 移除状态得跟着那一句走，不能留在原下标上砸到别的句子。
  final Set<String> _removedContext = <String>{};

  /// 当前句的手改文本（未改为 null）。当前句不在 [_prev]/[_next] 里——它由宿主在
  /// 制卡瞬间现取（reader 的 `currentSentence.text` / 视频的 `_lastLookupSentence`），
  /// 故必须在草稿里单独收口，不能去改 `MediaSource.currentSentence`（那是全局态，
  /// 会连带污染收藏句、落库快照与音频高亮）。
  String? _currentEdit;

  int _revision = 0;

  /// 每改一次草稿加一：据此判断「从那以后有没有人动过」。
  int get revision => _revision;

  /// 此刻的完整内容（上下文、手改、移除，以及锁定期间欠着的清空）。
  MiningDraftSnapshot snapshot() => MiningDraftSnapshot._(this);

  /// 整体换回 [snapshot] 那时的内容。锁定时锁住的那一段不动，只换回「解锁时要不要清空」；
  /// 没锁而 [snapshot] 欠着清空（那时锁着、内容属于更早的查词）时按已清空算。
  void restore(MiningDraftSnapshot snapshot) {
    if (isLocked) {
      _revision++;
      _clearOnUnlock = snapshot._clearOnUnlock;
      return;
    }
    if (snapshot._clearOnUnlock) {
      clear();
      return;
    }
    _revision++;
    _prev = snapshot._prev;
    _next = snapshot._next;
    _contextEdits
      ..clear()
      ..addAll(snapshot._contextEdits);
    _removedContext
      ..clear()
      ..addAll(snapshot._removedContext);
    _currentEdit = snapshot._currentEdit;
    _publishContextCounts();
  }

  /// 锁定时钉住的当前句（拍板台 gclRWg-hGa）；null = 没锁。见 [lock]。
  MiningDraftSentence? _pinnedCurrent;
  Object? _pinnedAnchor;

  /// 锁定期间宿主要求过清空（换了词 / 卡已落地 / 弹窗关了），解锁时补做。
  bool _clearOnUnlock = false;

  final ValueNotifier<bool> _locked = ValueNotifier<bool>(false);

  /// 上下文是否锁定。查词弹窗的「高级制卡」按钮据此换成锁形。
  ValueListenable<bool> get locked => _locked;

  /// 上下文已锁定：之后查的词制卡都用锁住的那一段（前文 + 钉住的当前句 + 后文，连同它们的
  /// 手改、移除与音频区间），直到 [unlock]。
  bool get isLocked => _locked.value;

  /// 锁定时宿主给的音画锚点（视频的 cue：调轴与留白按它所属的字幕流算）；没锁为 null。
  Object? get lockedAnchor => _pinnedAnchor;

  /// 锁定当前上下文：同一段话里连着给几个词制卡时只选一次前后句（拍板台 gclRWg-hGa）。
  ///
  /// [current] 是此刻查词所在的那一句（原句 + 音频区间 + 注音），[anchor] 见
  /// [lockedAnchor]。锁定期间 [clear] 不生效（解锁时补做）、[setContext] / [editSentence] /
  /// [setSentenceRemoved] 也不生效——锁住的就是用户选好的这一段；`compose*` 忽略调用方
  /// 传进来的当前句。媒体本身换了（换集 / 换曲）走 [reset]。
  void lock(MiningDraftSentence current, {Object? anchor}) {
    if (isLocked) return;
    _revision++;
    _pinnedCurrent = current;
    _pinnedAnchor = anchor;
    _clearOnUnlock = false;
    _locked.value = true;
  }

  /// 解除锁定。锁定期间换过词或已经制过卡的，锁住的那一段随之丢弃（[clear] 补做）；
  /// 还停在锁定时那次查词的，前后句选择原样留着。
  void unlock() {
    if (!isLocked) return;
    _revision++;
    final bool drop = _clearOnUnlock;
    _pinnedCurrent = null;
    _pinnedAnchor = null;
    _clearOnUnlock = false;
    _locked.value = false;
    if (drop) clear();
  }

  /// 媒体换了（换集 / 换曲 / 换有声书音频）：锁住的句子与音频区间都属于旧媒体，连锁一起丢。
  void reset() {
    unlock();
    clear();
  }

  final ValueNotifier<SentenceContextCounts> _contextCounts =
      ValueNotifier<SentenceContextCounts>(kNoSentenceContext);

  /// 前文 / 后文各有几句（含被移除的，同 [length]）。查词弹窗「上 N 句 / 下 N 句」的显示只跟
  /// 着它：弹窗不自己加减，草稿在哪里变（弹窗、「高级制卡」对话框、制卡成功后清空、换词），
  /// 每一层弹窗显示的都是真正会写进卡片的那几句。
  ValueListenable<SentenceContextCounts> get contextCounts => _contextCounts;

  void _publishContextCounts() =>
      _contextCounts.value = (prev: _prev.length, next: _next.length);

  /// 当前句的手改文本；null = 没改过。
  String? get currentSentenceEdit => _currentEdit;

  /// 是否有任何手改（上下文句或当前句）。移除不算手改（见 [setSentenceRemoved]）。
  bool get hasEdits => _contextEdits.isNotEmpty || _currentEdit != null;

  /// 预览 / 制卡用的当前句原文：锁定时是钉住的那句，否则是 [lookupSentence]。
  String currentSentenceText(String lookupSentence) =>
      _pinnedCurrent?.sentence ?? lookupSentence;

  /// 当前已选的「上 N 句」（紧挨当前句之前，按阅读顺序：最靠前的句在 [0]）。
  List<MiningDraftSentence> get prevSentences =>
      List<MiningDraftSentence>.unmodifiable(_prev);

  /// 当前已选的「下 N 句」（紧挨当前句之后，按阅读顺序：最靠后的句在末尾）。
  List<MiningDraftSentence> get nextSentences =>
      List<MiningDraftSentence>.unmodifiable(_next);

  /// 草稿是否为空（没有选任何上下文句，也没有锁定）。锁定时恒为 false：哪怕锁住的只有
  /// 一句，卡片用的也是它而不是这次查词的句子。
  bool get isEmpty => !isLocked && _prev.isEmpty && _next.isEmpty;

  /// 已选上下文句总条数（上 N + 下 N，含被移除的——它们仍占着「上 N 句」的位置，
  /// 宿主按这个数重解析上下文）。
  int get length => _prev.length + _next.length;

  /// 真正会进卡片的上下文句条数（[length] 去掉被移除的）。弹窗角标用它。
  int get keptLength => <MiningDraftSentence>[
    ..._prev,
    ..._next,
  ].where((MiningDraftSentence e) => !e.removed).length;

  /// 整体设置上下文：[prev]（上 N 句，阅读顺序）与 [next]（下 N 句，阅读顺序）。
  /// 空白/纯空格句被过滤（不污染计数与合并文本）。**整体替换**当前上下文——
  /// 用户改选「上 1 句→上 2 句」时调用方传新一组，不会与上一组叠加。
  void setContext({
    List<MiningDraftSentence> prev = const <MiningDraftSentence>[],
    List<MiningDraftSentence> next = const <MiningDraftSentence>[],
  }) {
    if (isLocked) return;
    _revision++;
    _prev = <MiningDraftSentence>[
      for (final MiningDraftSentence e in prev)
        if (e.sentence.trim().isNotEmpty) _withStoredEdit(e),
    ];
    _next = <MiningDraftSentence>[
      for (final MiningDraftSentence e in next)
        if (e.sentence.trim().isNotEmpty) _withStoredEdit(e),
    ];
    _publishContextCounts();
  }

  /// 宿主重新解析出来的条目贴回已有的手改文本（见 [_contextEdits] 的键选择说明）。
  /// 调用方传进来的条目若自带 [MiningDraftSentence.editedSentence]，以表里的为准，
  /// 表里没有才保留自带的。
  MiningDraftSentence _withStoredEdit(MiningDraftSentence entry) {
    final String key = entry.sentence.trim();
    final String? stored = _contextEdits[key];
    final MiningDraftSentence edited = stored == null
        ? entry
        : entry.withEditedSentence(stored);
    return _removedContext.contains(key) ? edited.withRemoved(true) : edited;
  }

  /// 把某一句上下文从卡片里移除（[removed] = true）或恢复（false）。
  ///
  /// 只对前文 / 后文生效：当前句是查词所在的那一句，移掉它这张卡就没有意义了，
  /// [SentenceContextSlot.current] 恒返回 false。下标越界同样返回 false、草稿不变。
  bool setSentenceRemoved({
    required SentenceContextSlot slot,
    required int index,
    required bool removed,
  }) {
    if (isLocked || slot == SentenceContextSlot.current) return false;
    _revision++;
    final bool prevDir = slot == SentenceContextSlot.prev;
    final List<MiningDraftSentence> list = prevDir ? _prev : _next;
    if (index < 0 || index >= list.length) return false;
    final MiningDraftSentence entry = list[index];
    final String key = entry.sentence.trim();
    if (removed) {
      _removedContext.add(key);
    } else {
      _removedContext.remove(key);
    }
    final List<MiningDraftSentence> updated = List<MiningDraftSentence>.of(
      list,
    );
    updated[index] = entry.withRemoved(removed);
    if (prevDir) {
      _prev = updated;
    } else {
      _next = updated;
    }
    return true;
  }

  /// 用户在「选择句子上下文」对话框里手改某一句的文本。
  ///
  /// 要从卡片里拿掉一整句（文字 + 音频）走 [setSentenceRemoved]，不走这里。
  ///
  /// [slot] 指明改的是前文 / 当前句 / 后文；[index] 是该方向列表里的下标
  /// （[SentenceContextSlot.current] 忽略 index）。
  ///
  /// - 前文 / 后文：[text] 与原句相同（trim 后）时**还原**；为空白时写入空串
  ///   `''`——**只去掉这句的文字，音频区间保留**（见
  ///   [MiningDraftSentence.editedSentence]）。用户清空某句是想「字幕不要、声音
  ///   要」；把清空当成删句会让最外侧那句的音频一起消失（反馈 _RLnsVq_QZ）。
  /// - 当前句：空白仍等于还原。当前句的音频恒在区间里，它的文字承载查词高亮与
  ///   填空，不允许清空。
  ///
  /// 返回是否落地（false = 下标越界，草稿未变）。**只改文本，不动音频区间**。
  bool editSentence({
    required SentenceContextSlot slot,
    required int index,
    required String text,
  }) {
    if (isLocked) return false;
    _revision++;
    final String trimmed = text.trim();
    if (slot == SentenceContextSlot.current) {
      _currentEdit = trimmed.isEmpty ? null : trimmed;
      return true;
    }
    final bool prevDir = slot == SentenceContextSlot.prev;
    final List<MiningDraftSentence> list = prevDir ? _prev : _next;
    if (index < 0 || index >= list.length) return false;
    final MiningDraftSentence entry = list[index];
    final String key = entry.sentence.trim();
    final bool restore = trimmed == key;
    if (restore) {
      _contextEdits.remove(key);
    } else {
      // trimmed 为空 = 只清文字、保留音频（空串照常入表，加减句后跟着那一句走）。
      _contextEdits[key] = trimmed;
    }
    final List<MiningDraftSentence> updated = List<MiningDraftSentence>.of(
      list,
    );
    updated[index] = entry.withEditedSentence(restore ? null : trimmed);
    if (prevDir) {
      _prev = updated;
    } else {
      _next = updated;
    }
    return true;
  }

  /// 清空草稿（制卡成功、换词查询或关闭弹窗栈后调用）。手改文本一并丢弃——
  /// 换了词条/换了句子，上一句的改写没有任何意义。锁定时留到解锁再清（见 [lock]）。
  void clear() {
    _revision++;
    if (isLocked) {
      _clearOnUnlock = true;
      return;
    }
    _prev = const <MiningDraftSentence>[];
    _next = const <MiningDraftSentence>[];
    _contextEdits.clear();
    _removedContext.clear();
    _currentEdit = null;
    _publishContextCounts();
  }

  /// 把「上 N 句 + 当前句 + 下 N 句」按阅读顺序合成最终 sentence 字段文本。
  /// [currentSentence] 是制卡时弹窗里正查的那一句（夹在上下文中间）。
  String composeText(String currentSentence) => joinMinedSentences(<String>[
    for (final MiningDraftSentence entry in _sentences(currentSentence))
      entry.effectiveSentence,
  ]);

  Iterable<MiningDraftSentence> _sentences(
    String currentSentence, [
    List<FushiRubySpan> spans = const <FushiRubySpan>[],
  ]) sync* {
    yield* _prev.where((MiningDraftSentence e) => !e.removed);
    yield MiningDraftSentence(
      sentence: currentSentenceText(currentSentence),
      rubySpans: _pinnedCurrent?.rubySpans ?? spans,
      editedSentence: _currentEdit,
    );
    yield* _next.where((MiningDraftSentence e) => !e.removed);
  }

  /// 与正文同序合并。手改过的句子原位置已经失效，只保留其新正文。
  /// 两种格式都只用来源标注。未注音的基字原样保留，全篇无标注则留空。
  ({String furigana, String reading}) composeRuby(
    String currentSentence,
    List<FushiRubySpan> currentRuby,
  ) {
    final List<String> furigana = <String>[];
    final List<String> readings = <String>[];
    bool annotated = false;
    String escape(String text) => const HtmlEscape(
      HtmlEscapeMode.element,
    ).convert(text).replaceAll('[', '&#91;').replaceAll(']', '&#93;');
    for (final MiningDraftSentence entry in _sentences(
      currentSentence,
      currentRuby,
    )) {
      final String text = entry.effectiveSentence;
      if (text.trim().isEmpty) continue;
      final StringBuffer marked = StringBuffer();
      final StringBuffer reading = StringBuffer();
      int start = 0;
      if (text == entry.sentence) {
        for (final FushiRubySpan span in entry.rubySpans) {
          if (span.start < start ||
              span.end <= span.start ||
              span.end > text.length ||
              span.reading.trim().isEmpty) {
            continue;
          }
          final String base = text.substring(span.start, span.end);
          if (RegExp(r'\s').hasMatch(base)) continue;
          final String prefix = escape(text.substring(start, span.start));
          final String rt = escape(span.reading);
          marked.write(prefix);
          if (span.start > 0 && text[span.start - 1].trim().isNotEmpty) {
            marked.write(' ');
          }
          marked.write('${escape(base)}[$rt]');
          reading
            ..write(prefix)
            ..write(rt);
          annotated = true;
          start = span.end;
        }
      }
      final String rest = escape(text.substring(start));
      furigana.add('$marked$rest'.trim());
      readings.add('$reading$rest'.trim());
    }
    return annotated
        ? (furigana: furigana.join('<br>'), reading: readings.join('<br>'))
        : (furigana: '', reading: '');
  }

  /// 把「上 N 句区间 + 当前句区间 + 下 N 句区间」按阅读顺序合并成一个区间。
  /// 跨音频文件无法合并时返回 null（调用方退化为只合文本）。
  AudioPlaybackRange? composeAudioRange(AudioPlaybackRange? currentRange) {
    return mergeMiningAudioRanges(<AudioPlaybackRange?>[
      for (final MiningDraftSentence entry in _prev)
        if (!entry.removed) entry.audioRange,
      if (_pinnedCurrent case final MiningDraftSentence pinned)
        pinned.audioRange
      else
        currentRange,
      for (final MiningDraftSentence entry in _next)
        if (!entry.removed) entry.audioRange,
    ]);
  }
}

/// 制卡前「上下文预览」纯数据（Niratan「选择句子上下文」模态）：宿主把当前草稿的
/// 真实上下文句（[MiningSentenceDraft.prevSentences] / [nextSentences]，已按阅读顺序）+
/// 当前正查句 [current] + 查到的词在当前句里的字符偏移 [currentOffset] 打包成一个
/// JSON-safe Map 回给弹窗，供其渲染「前文 / 当前句(词高亮) / 后文」三栏预览。
///
/// 返回结构（字段名与 popup.js 的 `sentenceContextPreview` 消费方约定一致）：
/// ```
/// { 'prev': [句...], 'current': '当前句', 'currentOffset': int?, 'next': [句...],
///   'prevRemoved': [bool...], 'nextRemoved': [bool...],
///   'prevOriginal': [句...], 'nextOriginal': [句...], 'total': int,
///   'locked': bool }
/// ```
/// `prev`/`next` 仍列出被移除的句子（对话框要画成删除线、给「恢复」入口），
/// `prevRemoved`/`nextRemoved` 与之逐位对应；`total` 只数会进卡片的句子（清空了
/// 文字的句子音频仍在卡上，照样计数）。`prev`/`next` 吐的是生效文本（手改过用
/// 改后的，清空文字为 `''`），`prevOriginal`/`nextOriginal` 逐位给出宿主原句，
/// 供对话框的「恢复原文」入口用。
/// `locked`：上下文已锁定（[MiningSentenceDraft.lock]），这时 `current` 是锁住的那句、
/// 不是这次查词的句子。只认 `prev`/`next`/`total` 的旧消费方不受影响。
/// [currentOffset] 只是给 JS 定位高亮起点用（词的实际表现形由弹窗侧持有），失配时
/// 弹窗回退到首次出现匹配——与卡片渲染 `_sentenceValue` 同一容错策略。纯函数、可单测。
Map<String, Object?> buildSentenceContextPreview({
  required MiningSentenceDraft draft,
  required String current,
  int? currentOffset,
}) {
  final List<String> prev = <String>[
    for (final MiningDraftSentence e in draft.prevSentences)
      e.effectiveSentence,
  ];
  final List<String> next = <String>[
    for (final MiningDraftSentence e in draft.nextSentences)
      e.effectiveSentence,
  ];
  // 当前句被手改过就吐改后的文本，并把 offset 置空：偏移是按**原句**算的，套到改后
  // 的文本上会把高亮划在错的位置；置空后消费方回退 indexOf（弹窗侧与卡片渲染
  // `_sentenceValue` 同一容错），命中不了就整句不高亮，比划错强。
  final String? edited = draft.currentSentenceEdit;
  return <String, Object?>{
    'prev': prev,
    'current': edited ?? draft.currentSentenceText(current),
    // 锁定时当前句未必是这次查词的那一句，偏移同样对不上，交给消费方按词去找。
    'currentOffset': edited == null && !draft.isLocked ? currentOffset : null,
    'next': next,
    'prevRemoved': <bool>[
      for (final MiningDraftSentence e in draft.prevSentences) e.removed,
    ],
    'nextRemoved': <bool>[
      for (final MiningDraftSentence e in draft.nextSentences) e.removed,
    ],
    'prevOriginal': <String>[
      for (final MiningDraftSentence e in draft.prevSentences) e.sentence,
    ],
    'nextOriginal': <String>[
      for (final MiningDraftSentence e in draft.nextSentences) e.sentence,
    ],
    'total': draft.keptLength,
    'locked': draft.isLocked,
  };
}

/// 把多句合成一段制卡用文本。纯函数（无副作用、可单测）。
///
/// 逐句 trim、丢弃空句、用换行连接。单句时等价于原行为（trim 后直接返回）。
String joinMinedSentences(List<String> sentences) {
  return sentences
      .map((String s) => s.trim())
      .where((String s) => s.isNotEmpty)
      .join('\n');
}

/// 把一组（可能含 null 的）句子音频区间合并成「首句起→末句止」的单一区间。
///
/// 合并语义（乙方案·与设计文档一致）：
/// - 过滤掉 null（纯阅读句没有音频区间，不参与）。
/// - 全部为 null → 返回 null（无音频可合）。
/// - 所有非空区间必须落在同一 `audioFileIndex`；一旦跨音频文件（跨章/跨文件）→
///   返回 null，调用方据此退化为「只合文本」，**绝不静默拼接坏音频**。
/// - 同文件内取最小 start、最大 end（首句起→末句止）。
///
/// 纯函数，可单测。
AudioPlaybackRange? mergeMiningAudioRanges(List<AudioPlaybackRange?> ranges) {
  final List<AudioPlaybackRange> present = <AudioPlaybackRange>[
    for (final AudioPlaybackRange? range in ranges)
      if (range != null) range,
  ];
  if (present.isEmpty) return null;

  final int fileIndex = present.first.audioFileIndex;
  int startMs = present.first.startMs;
  int endMs = present.first.endMs;
  for (final AudioPlaybackRange range in present) {
    // 跨音频文件无法合并：退化为只合文本（返回 null）。
    if (range.audioFileIndex != fileIndex) return null;
    if (range.startMs < startMs) startMs = range.startMs;
    if (range.endMs > endMs) endMs = range.endMs;
  }
  return AudioPlaybackRange(
    audioFileIndex: fileIndex,
    startMs: startMs,
    endMs: endMs,
  );
}

/// 以 [cues]（已按播放 / 阅读顺序排好）里第 [anchorIndex] 条为锚，取它之前最多
/// [prevCount] 条、之后最多 [nextCount] 条，作「上 N 句 / 下 N 句」制卡上下文。
///
/// 「一条 cue 就是一句」的表面（视频字幕、有声书歌词模式）共用这一个切法：上下文句
/// 就是相邻的 cue，不必去正文 DOM 里按句读点重新切句。到列表两端自然封顶（返回条数
/// 不再增长，高级制卡对话框据此禁用对应的「加一句」）。[anchorIndex] 越界时两侧都
/// 返回空列表——宿主据此清空上下文，而不是拿错位的句子凑数。纯函数，可单测。
///
/// 元素类型泛型：视频把同时显示的多行（ASS 一句拆多条 Dialogue）先合成一句
/// （`groupSimultaneousCues`，元素是 `List<AudioCue>`）再用同一个切法。
({List<T> prev, List<T> next}) cueContextNeighbors<T>({
  required List<T> cues,
  required int anchorIndex,
  required int prevCount,
  required int nextCount,
}) {
  if (anchorIndex < 0 || anchorIndex >= cues.length) {
    return (prev: <T>[], next: <T>[]);
  }
  final int safePrev = prevCount < 0 ? 0 : prevCount;
  final int safeNext = nextCount < 0 ? 0 : nextCount;
  final int prevStart = (anchorIndex - safePrev).clamp(0, anchorIndex);
  final int nextEnd = (anchorIndex + 1 + safeNext).clamp(
    anchorIndex + 1,
    cues.length,
  );
  return (
    prev: cues.sublist(prevStart, anchorIndex),
    next: cues.sublist(anchorIndex + 1, nextEnd),
  );
}

/// 「一条 cue 就是一句」表面（有声书歌词模式）的上下文句草稿：切法同
/// [cueContextNeighbors]，每句的音频区间取**该 cue 自己**的起止与所属音频文件
/// （[miningCueAudioRange]，与当前句同一套修零长 / 首尾留白 / A/V 偏移）。
///
/// BUG-3434：旧接线把相邻 cue 交给「按查词句章节号 + 句内字符位置求区间」的路径，
/// 相邻句落在下一章 / 上一章时被换算到查词句所在章，合并后成了「本章开头 → 查词句
/// 结尾」的整章区间；无位置信息的普通字幕又回落全文文本匹配，重复短句取到更早一句
/// 的音频。相邻句本身就是 cue，它的音频坐标就是它自己——这里不经任何章号 / 文本
/// 推断，也就不可能被带到别的章或别的同文句上。
///
/// [textOf] 给每条 cue 的展示文本（歌词模式与当前句同源，缺省取 `cue.text`）。
/// 区间的 `audioFileIndex` 越出 `[0, audioFileCount)` 时该句只留文本（与当前句
/// `_sentenceAudioRangeFor` 的越界判定一致）。纯函数，可单测。
({List<MiningDraftSentence> prev, List<MiningDraftSentence> next})
cueContextDraftSentences({
  required List<AudioCue> cues,
  required int anchorIndex,
  required int prevCount,
  required int nextCount,
  required int audioFileCount,
  String Function(AudioCue cue)? textOf,
  int delayMs = 0,
  int headPadMs = kMiningHeadPadMs,
  int tailPadMs = kMiningTailPadMs,
}) {
  final ({List<AudioCue> prev, List<AudioCue> next}) around =
      cueContextNeighbors(
        cues: cues,
        anchorIndex: anchorIndex,
        prevCount: prevCount,
        nextCount: nextCount,
      );
  MiningDraftSentence toEntry(AudioCue cue) {
    final AudioPlaybackRange range = miningCueAudioRange(
      cues: cues,
      cue: cue,
      delayMs: delayMs,
      headPadMs: headPadMs,
      tailPadMs: tailPadMs,
    );
    final bool fileKnown =
        range.audioFileIndex >= 0 && range.audioFileIndex < audioFileCount;
    return MiningDraftSentence(
      sentence: textOf == null ? cue.text : textOf(cue),
      audioRange: fileKnown ? range : null,
    );
  }

  return (
    prev: <MiningDraftSentence>[
      for (final AudioCue cue in around.prev) toEntry(cue),
    ],
    next: <MiningDraftSentence>[
      for (final AudioCue cue in around.next) toEntry(cue),
    ],
  );
}
