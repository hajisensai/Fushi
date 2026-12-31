/// 本地 MV 后台自动匹配已迁入引擎（#5551）；这里只包一层 [ChangeNotifier] 给 app UI 监听，
/// 业务逻辑零副本。
library;

import 'package:flutter/foundation.dart' show ChangeNotifier;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/metadata/music_video_auto_match.dart';
import 'package:fushi_engine/media/music/metadata/music_video_service.dart';

export 'package:fushi_engine/media/music/metadata/music_video_auto_match.dart';

/// app 侧带 [ChangeNotifier] 的薄封装，全部匹配与去重逻辑委派给引擎
/// [EngineMusicVideoAutoMatcher]。
class MusicVideoAutoMatcher extends ChangeNotifier {
  MusicVideoAutoMatcher({
    required FushiDatabase? Function() database,
    required bool Function() enabled,
    MusicVideoService Function(FushiDatabase db)? service,
    MusicVideoNearbyCollector? collect,
  }) {
    _engine = EngineMusicVideoAutoMatcher(
      database: database,
      enabled: enabled,
      service: service,
      collect: collect,
      onChanged: notifyListeners,
    );
  }

  late final EngineMusicVideoAutoMatcher _engine;

  bool get isRunning => _engine.isRunning;

  /// 本轮新绑定的曲目数。
  int get boundThisRun => _engine.boundThisRun;

  /// 请求一轮匹配（音乐来源扫描完 / 打开「有 MV 时背景放 MV」）。
  Future<void> schedule() => _engine.schedule();
}
