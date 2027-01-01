import 'package:fushi/src/mining/galgame_audio_source.dart';

/// 「同一 hook 面、不同调用点、几乎同时送来的同一句」的归并账本。
///
/// 背景：同一 hook 面（faceId）的所有调用点都算选定线程，因为剧情换分支时调用点会变，
/// 严格分开就会断流（BUG-1159）。代价是老游戏用系统函数画字时，描边与正文各调一次
/// `GetGlyphOutlineA`，同一句由两个调用点各送一份，工作台每句出现两遍。
///
/// 判据全是结构性的，不看函数名、游戏名或文本内容：
/// * faceId 相同且非 0，threadId 不同（同一调用点自己重复的永远不归并）；
/// * hook 原文逐字相同；
/// * 两份的 hook 时间戳（native `GetTickCount64`，与轮询节奏无关）相差不超过 [windowMs]；
/// * **每个调用点对一句只能贡献一份**：同一调用点再次送来同文，就是新的一句，即使还在
///   窗口内。所以真正重复的台词有几遍就留几遍，不靠窗口长短来猜。
class GalSameMomentFold {
  /// LunaHook 每个调用点各自计时，末字之后静默 200 ms 才出句（`injector_main.cpp` 的
  /// `flushDelay`）。同一次绘制的两遍因此只差绘制先后加计时器粒度；相差超过一个出句周期
  /// 的就不是同一次绘制。多出的 50 ms 留给两个计时器的轮询与时钟粒度。
  static const int windowMs = 250;

  /// 账本上限。除了窗口内的归并，换线程回捞历史时还要认得出早先归并过的那几份。
  static const int _capacity = 512;

  final List<GalSameMomentLine> _lines = <GalSameMomentLine>[];

  /// [line] 是否为已保留的某一句的另一份；是则登记它的贡献并返回那一句，否则返回 null，
  /// 由调用方保留 [line] 并 [keep]。
  GalSameMomentLine? claimTwin(GalHookedLine line) {
    if (line.faceId == 0 || line.threadId == 0) return null;
    GalSameMomentLine? twin;
    // 回捞会把消费过的行重新送来一遍，先按事件序号认回它当初归属的那一句。
    for (final GalSameMomentLine kept in _lines) {
      if (kept._seqByThread[line.threadId] == line.seq) return kept;
      if (twin == null && kept._accepts(line)) twin = kept;
    }
    twin?._seqByThread[line.threadId] = line.seq;
    return twin;
  }

  /// 登记 [line] 成了工作台里的 [entryId] 这一行；[twin] 是它并入的那一句（若有）。
  void keep(GalHookedLine line, String entryId, {GalSameMomentLine? twin}) {
    if (line.faceId == 0 || line.threadId == 0) return;
    if (twin != null) {
      twin
        ..entryId = entryId
        ..ownerThreadId = line.threadId;
      return;
    }
    _lines.add(GalSameMomentLine._(line, entryId));
    if (_lines.length > _capacity) {
      _lines.removeRange(0, _lines.length - _capacity);
    }
  }

  void clear() => _lines.clear();
}

/// 账本里的一句：原文、时刻、已贡献过的调用点，以及它现在是工作台里的哪一行。
class GalSameMomentLine {
  GalSameMomentLine._(GalHookedLine line, this.entryId)
    : _faceId = line.faceId,
      _text = line.text,
      _timestampMs = line.timestampMs,
      ownerThreadId = line.threadId,
      _seqByThread = <int, int>{line.threadId: line.seq};

  final int _faceId;
  final String _text;
  final int _timestampMs;
  final Map<int, int> _seqByThread;

  /// 工作台里承载这一句的行 id。
  String entryId;

  /// 那一行的事件身份（seq / 时间戳 / 线程）取自哪个调用点。
  int ownerThreadId;

  bool _accepts(GalHookedLine line) =>
      _faceId == line.faceId &&
      !_seqByThread.containsKey(line.threadId) &&
      (line.timestampMs - _timestampMs).abs() <= GalSameMomentFold.windowMs &&
      _text == line.text;
}
