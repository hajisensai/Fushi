import 'package:fushi/src/media/video/subtitle_track_pick.dart';

/// 可由用例作废的选择票（页面上由 `VideoTrackTicket` 担任）。
class FakePickTicket implements SubtitlePickTicket {
  @override
  bool isCurrent = true;

  @override
  bool holds = false;

  @override
  void land() => holds = true;

  @override
  void abandon() => holds = false;
}

/// 用户选的、期间没有别的选择。
SubtitleTrackPick userPick() => SubtitleTrackPick.ticketed(FakePickTicket());
