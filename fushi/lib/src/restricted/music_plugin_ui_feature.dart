import 'package:fushi_music/fushi_music.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/restricted/restricted_slot.dart';

/// 本机插件的界面：安装 / 启停 / 登录。只在 `isMusicPluginSourcesAvailable` 为真时取。
abstract interface class MusicPluginUiFeature {
  /// 插件列表与安装入口（曲库「在线 › 插件」与插件管理页的正文）。
  Widget managementBody({required AppModel appModel});

  /// `.fushiplug` 拖放落点（BUG-4712），包住 [child]。
  Widget dropTarget({
    required MusicPluginManager manager,
    required Widget child,
  });

  /// 选文件 → 看清单 → 确认安装；返回是否真的装上了。
  Future<bool> pickAndInstall(BuildContext context, MusicPluginManager manager);

  /// 插件账号登录页（登录成功时 pop true）。
  Widget loginPage({
    required AppModel appModel,
    required MusicPluginManifest manifest,
  });
}

final RestrictedSlot<MusicPluginUiFeature> musicPluginUiFeature =
    RestrictedSlot<MusicPluginUiFeature>('music plugin UI');
