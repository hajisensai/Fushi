/// 「程序打开的播放页，算不算一次观看」的判据（BUG：AI 逐集打开核对字幕，整套原盘进了
/// 「继续观看」）。
///
/// `fushi_cli library open` / AI 助手打开视频多半是为了处理字幕、看一眼画面：打开、暂停、
/// 跳到某句、再跳回去。这些都不是用户在看，不能写断点 / 最近播放时刻 / 观看时长。页面从
/// [pending] 起步，连续播满 [kUnattendedOpenClaimMs] 才转正，之后与用户自己点开的一样记。
///
/// 只认播放头自己往前走的量：跳转（一拍前进超过 [_kMaxTickAdvanceMs] 或后退）不累计。
/// 不认鼠标 / 按键：按 Esc 关掉 AI 留下的播放页也是操作，认了就又把它记成看过。
///
/// 纯逻辑，与设计系统无关。
library;

/// 程序打开的播放页要连续播放多久才算观看（片内毫秒）。
const int kUnattendedOpenClaimMs = 60 * 1000;

/// 位置回调每秒至多一拍；高倍速下一拍也走不到这么远，超过的是跳转。
const int _kMaxTickAdvanceMs = 8 * 1000;

/// 见库文档。
final class VideoUnattendedOpenGate {
  /// [unattended] 为 false（用户自己打开）时恒不拦。
  VideoUnattendedOpenGate({required bool unattended}) : _pending = unattended;

  bool _pending;
  int? _lastPositionMs;
  int _playedMs = 0;

  /// 还没算观看：一切观看记录都不写。
  bool get pending => _pending;

  /// 播放位置走了一拍。返回 true = 就在这一拍转正（只返回一次）。
  bool observe(int positionMs) {
    if (!_pending) return false;
    final int? last = _lastPositionMs;
    _lastPositionMs = positionMs;
    if (last == null) return false;
    final int advance = positionMs - last;
    if (advance <= 0 || advance > _kMaxTickAdvanceMs) return false;
    _playedMs += advance;
    if (_playedMs < kUnattendedOpenClaimMs) return false;
    _pending = false;
    return true;
  }
}
