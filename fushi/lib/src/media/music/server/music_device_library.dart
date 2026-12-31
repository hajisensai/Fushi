/// 并进本机曲库显示的「别的设备上的音乐」（反馈 OS0rqfT2Yf）的数据形状：哪台设备、它的专辑 /
/// 艺人 / 曲目。纯内存对象，由 `interconnect_music_catalog.dart` 按配对设备的曲库生成，
/// `MusicLibrarySnapshot.withDevices` 并进快照——不写数据库，也不产生任何本机文件。
library;

import 'package:flutter/foundation.dart' show immutable;
import 'package:fushi_core/fushi_core.dart' show MusicRemoteTrackRow;
import 'package:fushi_engine/media/music/server/music_server.dart';

/// 一台已配对设备（条目来自哪台、现在连不连得上）。
@immutable
class MusicDeviceSource {
  const MusicDeviceSource({
    required this.hostKey,
    required this.name,
    required this.online,
  });

  /// 判定好的配对身份键（`HostIdentity.key`，与 [MusicServerBrowser.serverId] 同值）；没有
  /// hostId 的老配对是地址伪 id，不是配对地址行上记的 hostId。
  final String hostKey;
  final String name;

  /// 最近一次探测连得上；离线的条目照常列出（减淡、换成断开图标），点了提示并重新探测。
  final bool online;

  @override
  bool operator ==(Object other) =>
      other is MusicDeviceSource &&
      other.hostKey == hostKey &&
      other.name == name &&
      other.online == online;

  @override
  int get hashCode => Object.hash(hostKey, name, online);
}

/// 一首设备曲目：现造的远程曲目行（不落库，`libraryAddedAt` 恒为 null）+ 署名艺人 uid。
typedef MusicDeviceTrack = ({MusicRemoteTrackRow row, List<String> artistIds});

/// 一台设备的曲库。
@immutable
class MusicDeviceLibrary {
  const MusicDeviceLibrary({
    required this.device,
    required this.browser,
    this.albums = const <MusicServerAlbum>[],
    this.artists = const <MusicServerArtist>[],
    this.tracks = const <MusicDeviceTrack>[],
    this.discAlbumIds = const <String>{},
  });

  final MusicDeviceSource device;

  /// 打开专辑页 / 取封面用；离线时是一个连上才发请求的句柄。
  final MusicServerBrowser browser;
  final List<MusicServerAlbum> albums;
  final List<MusicServerArtist> artists;
  final List<MusicDeviceTrack> tracks;

  /// 其中的「光盘」专辑（从光盘添加的，或有盘面扫描图的）。
  final Set<String> discAlbumIds;
}

/// 混进曲库专辑网格的一张远端专辑：用户打开了混排的服务器，或已配对设备（[device] 非空）。
class MusicServerAlbumRef {
  const MusicServerAlbumRef({
    required this.browser,
    required this.album,
    this.device,
  });

  final MusicServerBrowser browser;
  final MusicServerAlbum album;

  /// 来自已配对设备时是哪台；服务器专辑为 null。
  final MusicDeviceSource? device;
}

/// 一位艺人在各设备上的情况（艺人 uid 由名字派生，两台设备上的同一位艺人同一个 uid）。
@immutable
class MusicArtistDevices {
  const MusicArtistDevices({
    required this.devices,
    required this.albumCount,
    this.coverUrl,
  });

  final List<MusicDeviceSource> devices;

  /// 各设备上、本机没有的专辑数，几台设备上的同一张（同一 uid）只算一次；都没给时为 0。
  final int albumCount;
  final String? coverUrl;

  /// 至少有一台连得上。
  bool get anyOnline => devices.any((MusicDeviceSource d) => d.online);
}
