/// 字幕列表的版式。[auto] = 按设计系统（[VideoPanelSkin.defaultSubtitleListLayout]）：
/// M3E（非 Apple、非墨水屏）走中性深色浮动面板 + 分段列表卡，否则走经典行
/// （`SubtitleTranscriptRow`，Apple / 墨水屏的生产路径）。[classic] / [m3e] 显式钉死
/// 一种（经典行的几何守卫测试钉 [classic]）。
///
/// 单独成文件：面板契约（video_m3e_panel_theme.dart）要用它给出默认版式，而字幕
/// 面板本身 import 契约，放在面板文件里会成 import 环。
///
/// @docImport 'video_m3e_panel_theme.dart';
library;

enum VideoSubtitleListLayout { auto, m3e, classic }
