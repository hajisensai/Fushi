/// MV 匹配与绑定编排已迁入引擎（#5551），这里原样转出并保留既有类名别名。
library;

import 'package:fushi_engine/media/music/metadata/music_video_service.dart'
    show EngineMusicHostVideoMatcher;

export 'package:fushi_engine/media/music/metadata/music_video_service.dart';

/// 既有 app 侧调用点别名（实现已统一到引擎 [EngineMusicHostVideoMatcher]）。
typedef AppMusicHostVideoMatcher = EngineMusicHostVideoMatcher;
