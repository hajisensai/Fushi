import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart' show MatchableOffset;
import 'package:fushi_core/fushi_core.dart' show FushiDatabase;

import 'package:fushi/src/reader/reader_audio_cue_offset_index.dart';

/// 小说阅读器「本页音频槽的 cue」子域（G6 从阅读器 State 拆出）。
///
/// 持有一个音频槽绑定期间与 cue 相关的全部状态，生命周期 = 音频槽绑定（[clear] 在
/// 解绑时整体失效，重接后由页面重灌）：
///
/// - **cue 来源身份**：独立 / 配对 SRT 书的 uid（[srtBookUid]）、普通有声书的 bookKey
///   （[audiobookBookKey]）、TTS 朗读会话的内存 cue（[ttsCues]，不在库里）。cue 同步
///   分支据此走 SRT / EPUB / TTS。
/// - **全书 cue 缓存**（[allCues]）与「是否逐句音频（sasayaki 编码）」判据
///   （[sentenceAudio]）：在 `_primeAudioCuesForCurrentBook` 灌一次，装章时复用，不再
///   每章重查全书 cue（BUG-395 判据按 cue 内容算，不按书源）。
/// - **SRT 书 cue → 正文章映射**（[srtChapterOf] / [srtChapterRange]）：从**正文本身**
///   读回（[GeneratedBodyCueChapters]，每章带的 `data-cue-id`），值是正文的 spine
///   index。不按切章规则从 cue 重算：正文是「这本书按哪套章节生成」的唯一记录（旧书按
///   500 cue / 10 分钟生成，新书按内嵌章节标记 / 音频文件边界生成，见
///   [planCueChapters]），重算只会与其中一种对得上。配对进用户 EPUB 的 SRT 书正文里
///   没有 cue span，映射为空，查询一律 null（跨章导航由页面按 chapterHref / 正文反查）。
/// - **查词「音频坐标 → cue」预解码索引**（[cueForOffset]，查词卡顿 P2）：按播放器
///   cue 列表身份 + 章号自检失效。
/// - **音频槽已落定**（[slotResolved]）：开书时有声书槽解析完一次即置真，
///   内容就绪前的等待据此判断。
///
/// 只做 cue 状态与纯查询；把 cue 灌进播放器、下发 WebView 由页面装配时完成。
final class ReaderAudioCueSet {
  String? _srtBookUid;
  String? _audiobookBookKey;
  List<AudioCue>? _ttsCues;

  List<AudioCue>? _allCues;
  bool _sentenceAudio = false;

  Map<int, int>? _srtCueChapterMap;
  List<(int firstIdx, int lastIdx)?>? _srtChapterRanges;

  /// 进行中 / 已完成的正文读回（同一次音频槽绑定只读一次）。
  Future<void>? _srtChapterMapLoad;

  /// 音频槽绑定代次：[clear] 加一，读盘期间解绑 / 换绑的结果按代次丢弃。
  int _binding = 0;

  AudioCueOffsetIndex? _offsetIndex;

  bool _slotResolved = false;

  /// 当前挂着的是 SRT 书（独立或配对）时它的 uid。
  String? get srtBookUid => _srtBookUid;

  /// 当前挂着的是普通有声书（或 TTS 朗读会话，键 = 本书 bookKey）时它的 bookKey。
  String? get audiobookBookKey => _audiobookBookKey;

  /// 当前挂着的是 TTS 朗读会话时，它的全书 cue（只在会话内存里，不在库里）。
  List<AudioCue>? get ttsCues => _ttsCues;

  /// 全书 cue 缓存（音频槽绑定期间有效）。
  List<AudioCue>? get allCues => _allCues;

  /// [allCues] 是逐句音频（sasayaki 编码）的 cue：逐句高亮走 range 路径。
  bool get sentenceAudio => _sentenceAudio;

  /// 有声书音频槽已在开书时解析落定（有无音频都算）。
  bool get slotResolved => _slotResolved;

  /// 开书时有声书槽解析完成。
  void markSlotResolved() => _slotResolved = true;

  /// 挂上 SRT 书。
  void bindSrtBook(String uid) => _srtBookUid = uid;

  /// 挂上普通有声书。
  void bindAudiobook(String bookKey) => _audiobookBookKey = bookKey;

  /// 挂上 TTS 朗读会话：cue 来自会话内存，键用本书 [bookKey]。
  void bindTts({required List<AudioCue> cues, required String bookKey}) {
    _ttsCues = cues;
    _audiobookBookKey = bookKey;
  }

  /// 把 [cues] 定为全书 cue 缓存，按 cue 内容（是否 sasayaki 编码）算 [sentenceAudio]。
  void adoptAllCues(List<AudioCue> cues) {
    _allCues = cues;
    _sentenceAudio = cues.any(
      (AudioCue c) => SubtitleRematchCodec.tryDecode(c.textFragmentId) != null,
    );
  }

  /// TTS 会话：全书 cue 就是会话内存里的 cue，每句一条句级片段，恒为逐句音频。
  void adoptTtsCues(List<AudioCue> cues) {
    _allCues = cues;
    _sentenceAudio = true;
  }

  /// 本音频槽的全书 cue 来源：TTS 会话内存 > SRT 书 > 普通有声书。两种库源加载后
  /// sasayaki 判据完全一致（BUG-395），不按书源分叉高亮策略。返回 null = 本书无任何
  /// 音频 cue 源。只读不缓存，缓存由调用方 [adoptAllCues]。
  Future<List<AudioCue>?> loadAll(FushiDatabase db) async {
    final List<AudioCue>? tts = _ttsCues;
    if (tts != null) return tts;
    final String? srtUid = _srtBookUid;
    final AudiobookCueStore store = AudiobookCueStore.of(db);
    if (srtUid != null) return store.cuesOf(AudiobookCueOwner.srtBook(srtUid));
    final String? bookKey = _audiobookBookKey;
    if (bookKey != null) return store.cuesOf(AudiobookCueOwner.book(bookKey));
    return null;
  }

  /// 已读回过 SRT 书的 cue → 正文章映射（可能为空映射：正文不是 cue 生成的）。
  bool get hasSrtChapterMap =>
      _srtCueChapterMap != null && _srtChapterRanges != null;

  /// 采用从正文读回的 cue → 章映射（[GeneratedBodyCueChapters]）。
  void adoptSrtChapters(GeneratedBodyCueChapters body) {
    _srtCueChapterMap = body.chapterOfCue;
    _srtChapterRanges = body.ranges;
  }

  /// 挂着 SRT 书、还没读回过映射时，用 [readBody]（读本书正文各章文档，调用方放到
  /// 后台 isolate）读回并采用；同一次绑定只读一次，并发调用共用同一个 future。读盘期间
  /// 音频槽被解绑 / 换绑（[clear]）时结果作废。不是 SRT 书时立即完成。
  Future<void> ensureSrtChapterMap(
    Future<GeneratedBodyCueChapters> Function() readBody,
  ) {
    if (_srtBookUid == null) return Future<void>.value();
    return _srtChapterMapLoad ??= _loadSrtChapterMap(readBody);
  }

  Future<void> _loadSrtChapterMap(
    Future<GeneratedBodyCueChapters> Function() readBody,
  ) async {
    final int binding = _binding;
    final GeneratedBodyCueChapters body = await readBody();
    if (binding != _binding) return;
    adoptSrtChapters(body);
  }

  /// cue 句号 [sentenceIndex] 在正文第几章（spine index）；没读回映射 / 不在正文里
  /// 返回 null。
  int? srtChapterOf(int sentenceIndex) => _srtCueChapterMap?[sentenceIndex];

  /// 正文第 [chapter] 章带的首末句号；没读回映射 / 越界 / 该章没有 cue 返回 null。
  (int first, int last)? srtChapterRange(int chapter) {
    final List<(int, int)?>? ranges = _srtChapterRanges;
    if (ranges == null || chapter < 0 || chapter >= ranges.length) return null;
    return ranges[chapter];
  }

  /// 查词：可匹配坐标 [offset] 在第 [chapter] 章落到 [chapterCues]（播放器当前 cue
  /// 列表）的哪一条。索引按列表身份 + 章号自检失效，换书 / 换章 / 重设 cue 后首次查词
  /// 重建；语义与 `sentenceAudioCuesForSection` + 顺序首个命中逐位相同。
  AudioCue? cueForOffset(
    List<AudioCue> chapterCues,
    int chapter,
    MatchableOffset offset,
  ) {
    AudioCueOffsetIndex? index = _offsetIndex;
    if (index == null || !index.matches(chapterCues, chapter)) {
      index = AudioCueOffsetIndex.build(chapterCues, chapter);
      _offsetIndex = index;
    }
    return index.cueAt(offset);
  }

  /// SRT 书：按句子文本在正文第 [chapter] 章的 cue 里找句子（先全等、再包含）。
  /// 不是 SRT 书 / 没有缓存 cue / 句子为空时返回 null。
  AudioCue? srtCueForSentence(String sentence, int chapter) {
    if (_srtBookUid == null) return null;
    final List<AudioCue>? all = _allCues;
    if (all == null || all.isEmpty) return null;

    int startIdx = 0;
    int endIdx = all.length;
    final (int, int)? range = srtChapterRange(chapter);
    if (range != null) {
      startIdx = range.$1;
      endIdx = range.$2 + 1;
    }

    final String needle = sentence.trim();
    if (needle.isEmpty) return null;

    for (int i = startIdx; i < endIdx && i < all.length; i++) {
      if (all[i].text.trim() == needle) return all[i];
    }
    for (int i = startIdx; i < endIdx && i < all.length; i++) {
      if (all[i].text.length > 2 && needle.contains(all[i].text)) {
        return all[i];
      }
    }
    return null;
  }

  /// SRT 书制卡的句子音频候选：正文第 [chapter] 章的 cue（没有映射时为全书 cue）。
  /// 不是 SRT 书 / 没有缓存 cue 时返回 null，调用方退到按章节取 cue。
  List<AudioCue>? srtMiningCues(int chapter) {
    final List<AudioCue>? all = _allCues;
    if (_srtBookUid == null || all == null || all.isEmpty) return null;
    final (int, int)? range = srtChapterRange(chapter);
    if (range == null) return all;
    final int safeFirst = range.$1.clamp(0, all.length);
    final int safeLast = (range.$2 + 1).clamp(safeFirst, all.length);
    return all.sublist(safeFirst, safeLast);
  }

  /// 音频槽解绑：来源身份、全书 cue 缓存、切章映射、坐标索引一并失效（
  /// [slotResolved] 是开书一次性的事实，不随解绑清）。
  void clear() {
    _binding++;
    _srtChapterMapLoad = null;
    _srtBookUid = null;
    _audiobookBookKey = null;
    _ttsCues = null;
    _allCues = null;
    _sentenceAudio = false;
    _srtCueChapterMap = null;
    _srtChapterRanges = null;
    _offsetIndex = null;
  }
}
