import 'dart:io';

import 'package:fushi_engine/sync/interconnect_plugin_relay.dart';
import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/src/restricted/restricted_slot.dart';
import 'package:fushi/src/sync/shared_plugin_store.dart';

/// 在**本机**安装并运行音乐 / 歌词插件（JS 沙箱、包管理、凭据保险库、替别的设备中继）。
///
/// 只经互联用对端插件的那一半是中性的（`media/music/plugin_client/`、
/// `package:fushi_music/fushi_music.dart`），不在这里。界面与控制通道的登记另在
/// `music_plugin_ui_feature.dart` / `music_plugin_ops_feature.dart`：本文件被底层的门
/// （`music_plugin_gate.dart`）引用，不能把界面 / AppModel 拖进它的 import 图。
abstract interface class MusicPluginFeature {
  /// 本机原生库带不带插件运行时。
  bool get runtimeSupported;

  /// 能装 / 能跑插件的管理器（音乐域持有并收尾）。
  MusicPluginManager createManager({
    required Directory rootDir,
    required MusicPluginLogSink log,
    required bool Function() sessionUnlocked,
    required void Function() onLockChanged,
    MusicPluginRelay? relay,
  });

  /// 互联「插件中继」host：替没有插件运行时的「我的设备」代跑 [manager] 里的插件。
  InterconnectPluginRelayHost createRelayHost({
    required MusicPluginManager Function() manager,
    required Future<bool> Function() enabled,
    required Future<bool> Function(String peerToken) isOwnerDevicePeer,
    required Future<Set<String>> Function() sharedItems,
  });

  /// 互联「来源共享」读写 [manager] 里插件包的面。
  SharedPluginStore sharedStore(MusicPluginManager manager);
}

final RestrictedSlot<MusicPluginFeature> musicPluginFeature =
    RestrictedSlot<MusicPluginFeature>('music plugins');
