import 'dart:async';

import 'package:flutter_test/flutter_test.dart' show Fake;
import 'package:fushi_music/fushi_music.dart';

/// 插件中继的假目录：[plugins] 是「配对设备」上可用的插件；[gate] 非空时 [list] 卡住，
/// 模拟配对设备应答慢 / 连不上（真机单台上限 8 秒）。
class FakeMusicPluginRelay extends Fake implements MusicPluginRelay {
  FakeMusicPluginRelay({List<MusicPluginRelayedPlugin>? plugins})
    : plugins = plugins ?? <MusicPluginRelayedPlugin>[];

  final StreamController<void> controller = StreamController<void>.broadcast();
  final List<MusicPluginRelayedPlugin> plugins;
  Completer<void>? gate;

  /// [list] 被调了几次（含此刻卡在 [gate] 上的那次）。
  int listCalls = 0;

  @override
  Stream<void> get changes => controller.stream;

  /// 借用的上锁插件 → 此刻还用不用得了。
  final Map<String, bool> guests = <String, bool>{};

  @override
  bool isGuest(String id) => guests.containsKey(id);

  @override
  bool isGuestOpen(String id) => guests[id] ?? false;

  @override
  Future<List<MusicPluginRelayedPlugin>> list() async {
    listCalls++;
    await gate?.future;
    return plugins;
  }

  /// 只列目录，不代跑：打开一律报「没装」（页面按来源出错显示，不影响来源列表）。
  @override
  Future<MusicPluginRuntime> open(String id) async =>
      throw MusicPluginUnavailableException(
        'offline',
        pluginId: id,
        reason: MusicPluginUnavailableReason.notInstalled,
      );
}

/// 一个经中继可用的音源插件（有首页与搜索能力，曲库页的「推荐」与搜索来源都会列它）。
MusicPluginRelayedPlugin fakeRelayedMusicPlugin(String id) =>
    MusicPluginRelayedPlugin(
      via: 'Desk',
      info: MusicPluginPackageInfo(
        manifest: MusicPluginManifest(
          id: id,
          name: 'Plugin $id',
          version: '1.0.0',
          api: 1,
          capabilities: const <String>['home', 'search', 'stream'],
          searchTypes: const <String>['track'],
          permissions: const <String>['network'],
          networkDomains: const <String>['example.com'],
        ),
        digest: 'digest-$id',
        signer: null,
        files: const <String>[],
      ),
    );
