/// 一行视频在本机的「原件」：普通视频文件，和原盘标题所在的盘（它的原件是那张盘的码流 /
/// `.iso` 镜像，`disc/disc_streams.dart`）。
///
/// 归档（`video_archive.dart`）删它、按它判「都没了」；归档标记同步
/// （`video_archive_sync.dart`）与打开已归档条目时按它判「其实还在」。三处问的是同一件事，
/// 只在这里认一次——从前同步那边只认普通文件，原盘的标记在别的设备上永远落不下来。
library;

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

import 'package:fushi_engine/media/video/disc/disc_streams.dart';
import 'package:fushi_engine/media/video/dvd/dvd_title_path.dart'
    show isDiscImagePath, kDvdVideoDirectory;
import 'package:fushi_engine/media/video/media_path_probe.dart'
    show MediaPathPresence, awaitMediaPathExists;
import 'package:fushi_engine/media/video/video_local_files.dart';

/// 见库文档。纯数据，建它不碰文件系统。
class VideoOriginals {
  const VideoOriginals._({
    required this.files,
    required this.titleDiscs,
    required this.streamDiscs,
  });

  /// 账本独占的导入副本不是用户的原件，文件与盘都不算（[isLedgerOwnedVideoCopy]）。
  factory VideoOriginals.of(VideoBookRow row) {
    final Map<String, DiscUnit> titleDiscs = <String, DiscUnit>{};
    final Map<String, DiscUnit> streamDiscs = <String, DiscUnit>{};
    for (final String path in <String>[
      rootRegistry.localPathOrEmpty(row.videoPath),
      ...playlistEntryPaths(row.playlistJson),
    ].where(isLocalVideoFilePath)) {
      if (discUnitForStreamFilePath(path) case final DiscUnit disc) {
        streamDiscs[discUnitKey(disc)] = disc;
      }
      if (isLedgerOwnedVideoCopy(path)) continue;
      if (discUnitForMemberPath(path) case final DiscUnit disc) {
        titleDiscs[discUnitKey(disc)] = disc;
      }
    }
    return VideoOriginals._(
      files: localVideoFileCandidates(
        videoPath: rootRegistry.localPathOrEmpty(row.videoPath),
        playlistJson: row.playlistJson,
      ),
      titleDiscs: titleDiscs,
      streamDiscs: streamDiscs,
    );
  }

  /// 普通视频文件（含直接指着码流 / 镜像的成员）。
  final List<String> files;

  /// 原盘标题成员所在的盘（[discUnitKey] → 盘）。
  final Map<String, DiscUnit> titleDiscs;

  /// 直接指着码流 / 镜像文件的成员所在的盘（BUG-4245 修复前逐个入库的码流行）。
  final Map<String, DiscUnit> streamDiscs;

  /// 没有本机原件（网络流、受管副本）。
  bool get isEmpty => files.isEmpty && titleDiscs.isEmpty;

  /// 这一行用着哪些盘的码流。
  Set<String> get discKeys => <String>{...titleDiscs.keys, ...streamDiscs.keys};

  /// 判「所在的存储够不够得着」看哪些路径：普通文件看它自己；盘看盘结构目录里的一项
  /// ——归档只删码流，`STREAM` 空着、结构还在，正说明盘够得着、码流是真没了。
  List<String> get storageAnchors => <String>[
    ...files,
    for (final DiscUnit disc in titleDiscs.values)
      if (isDiscImagePath(disc.rootPath))
        disc.rootPath
      else if (disc.isDvd)
        p.join(disc.rootPath, kDvdVideoDirectory, 'VIDEO_TS.VOB')
      else
        p.join(disc.rootPath, 'BDMV', 'STREAM'),
  ];

  /// 原件此刻在不在：有一件在就是 present，都答「不在」才是 missing，其余 unavailable。
  /// 怎么问盘由调用方定（[file] / [disc]）：必达还是有界，见 `media_path_probe.dart`。
  Future<MediaPathPresence> presence({
    required Future<MediaPathPresence> Function(String path) file,
    required Future<MediaPathPresence> Function(DiscUnit disc) disc,
  }) async {
    bool unavailable = false;
    for (final Future<MediaPathPresence> Function() ask
        in <Future<MediaPathPresence> Function()>[
          for (final String path in files) () => file(path),
          for (final DiscUnit unit in titleDiscs.values) () => disc(unit),
        ]) {
      switch (await ask()) {
        case MediaPathPresence.present:
          return MediaPathPresence.present;
        case MediaPathPresence.unavailable:
          unavailable = true;
        case MediaPathPresence.missing:
          break;
      }
    }
    return unavailable
        ? MediaPathPresence.unavailable
        : MediaPathPresence.missing;
  }
}

/// [disc] 的码流清单 → 在 / 不在 / 说不清（目录在却列不出）。
MediaPathPresence discStreamsPresence(List<String>? streams) =>
    switch (streams) {
      null => MediaPathPresence.unavailable,
      final List<String> found when found.isEmpty => MediaPathPresence.missing,
      _ => MediaPathPresence.present,
    };

/// 这一行的本机原件此刻还有没有在盘上的（必达：等得到真实答复为止）。盘列不出时按「还在」
/// 答：说不清就不能当成没了。
Future<bool> videoBookFilesOnDisk(VideoBookRow row) async =>
    await VideoOriginals.of(row).presence(
      file: (String path) async => await awaitMediaPathExists(path)
          ? MediaPathPresence.present
          : MediaPathPresence.missing,
      disc: (DiscUnit disc) async =>
          discStreamsPresence(await listDiscStreamFiles(disc)),
    ) !=
    MediaPathPresence.missing;
