/// 复习页一张卡的作答计时：总用时（出题 → 评分）与其中的翻面前用时（出题 → 翻到答案面）。
///
/// 两块表共用一个「此刻可跑」判据（[setMayRun]，复习页由 `StudyClockRunGate` 喂：切后台 / 窗口失焦 / 被别的
/// 页面、对话框盖住时为 false）：不可跑期间两块表都不走，回来接着走——切走的时间不算作答用时。翻面
/// （[flip]）只停翻面前那块；评分（[finish]）两块都停，读数留到下一次 [startCard]。
///
/// 与设计系统无关的纯状态类；时间源可注入（测试用）。
class SrsAnswerTimer {
  SrsAnswerTimer({int Function()? nowMs}) : _now = nowMs ?? _monotonicMs();

  final int Function() _now;

  /// 有卡在作答（出了题、还没评分）。
  bool _active = false;
  bool _flipped = false;
  bool _mayRun = true;

  /// 正在走的那一段的起点（null = 没在走）。
  int? _since;
  int _totalMs = 0;
  int _questionMs = 0;

  /// 两块表此刻是否在走。
  bool get running => _since != null;

  /// 出题到现在的作答用时（不含切走的时间）。
  int get totalMs => _totalMs + _openMs;

  /// 翻面前用时；还没翻面时就是到现在为止的用时。
  int get questionMs => _flipped ? _questionMs : _questionMs + _openMs;

  int get _openMs {
    final int? since = _since;
    if (since == null) return 0;
    final int ms = _now() - since;
    return ms < 0 ? 0 : ms;
  }

  /// 出了一张新题：两块表清零，按当前判据起表。
  void startCard() {
    _since = null;
    _totalMs = 0;
    _questionMs = 0;
    _active = true;
    _flipped = false;
    _sync();
  }

  /// 翻到答案面：翻面前用时定格，总用时照走。重复调用无效。
  void flip() {
    if (!_active || _flipped) return;
    _settle();
    _flipped = true;
    _sync();
  }

  /// 评分了（或卡离开了屏幕）：两块表都停，读数保留。
  void finish() {
    _settle();
    _active = false;
  }

  /// 此刻能不能计时（前台、没被盖住）。
  void setMayRun(bool mayRun) {
    if (_mayRun == mayRun) return;
    _mayRun = mayRun;
    _sync();
  }

  void _sync() {
    final bool want = _active && _mayRun;
    if (want && _since == null) {
      _since = _now();
    } else if (!want) {
      _settle();
    }
  }

  /// 把正在走的那一段记进累计并停下。
  void _settle() {
    final int ms = _openMs;
    if (_since == null) return;
    _since = null;
    _totalMs += ms;
    if (!_flipped) _questionMs += ms;
  }

  static int Function() _monotonicMs() {
    final Stopwatch sw = Stopwatch()..start();
    return () => sw.elapsedMilliseconds;
  }
}
