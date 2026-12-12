/// 音乐服务器曲库的进程级共享件（Apple Music developer token 缓存、转码码率上限）：不依赖
/// AppModel，音乐会话装配（`MusicHost`）与服务器页面共用。从 `music_servers.dart` 拆出——那里的
/// 来源装配函数收 AppModel，import 闭包连到它（`import_cycle_guard_test`）。
library;

import 'package:fushi_engine/media/music/apple_music/apple_music_token_source.dart';
import 'package:fushi_engine/media/music/server/music_server.dart'
    show MusicServerBrowser;

/// app 内共享的 developer token 来源：浏览器实例每次新建，token 缓存要跨实例复用。
final AppleMusicTokenSource appleMusicTokenSource = AppleMusicTokenSource();

/// 设置里可选的转码码率上限（kbps）；0（原样直出）另列。
const List<int> kMusicServerBitrateChoices = <int>[320, 192, 128];

/// 服务器码率上限（设置）→ [MusicServerBrowser.streamFor] 的参数：0 = 原样直出。
int? musicServerBitrateLimit(int settingKbps) =>
    settingKbps <= 0 ? null : settingKbps;
