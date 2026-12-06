import 'package:fushi_core/fushi_core.dart' show VideoBookRow, rootRegistry;
import 'package:fushi_engine/media/collections/shelf_sort.dart'
    show naturalCompare;
import 'package:fushi_engine/media/video/bluray/bluray_menu_info.dart';
import 'package:fushi_engine/media/video/disc/disc_format.dart'
    show discRootForMemberPath;

/// One physical disc inside a library entry (a collection or a standalone work).
///
/// A disc collection stores one member per selected title (BD MPLS / DVD
/// title); several members can
/// share one disc root, and a multi-disc box set has several roots. [book] is
/// the member the disc session is opened with: the most recently played one on
/// this disc, otherwise the first in library order.
class DiscRef {
  const DiscRef({
    required this.rootPath,
    required this.book,
    required this.lastPlayedAt,
    required this.label,
  });

  final String rootPath;
  final VideoBookRow book;

  /// Latest `lastPlayedAt` among this disc's members (milliseconds), or null
  /// when none of them was ever played.
  final int? lastPlayedAt;

  /// What the user sees for this disc: the folder name that tells it apart
  /// from the other discs of the entry (`Disc 2`, `ぼっち・ざ・ろっく！ vol.3`),
  /// never a generic wrapper like `BD` (see [discLabelsForRoots]).
  final String label;
}

/// Folder names that only wrap a disc (`…/vol.3/BD/BDMV`) and say nothing about
/// which disc it is. Compared case-insensitively.
const Set<String> _genericDiscFolderNames = <String>{
  'bd',
  'bd-rom',
  'bd_rom',
  'bdrom',
  'bdmv',
  'bluray',
  'blu-ray',
  'disc',
  'disk',
  'dvd',
  'dvd-rom',
  'dvdrom',
  'uhd',
  'video_ts',
};

List<String> _pathSegments(String path) => path
    .split(RegExp(r'[\\/]+'))
    .where((String s) => s.isNotEmpty)
    .toList(growable: false);

bool _isGenericDiscFolder(String name) =>
    _genericDiscFolderNames.contains(name.trim().toLowerCase());

/// Index of the deepest folder of [segments] that is not a generic wrapper;
/// the last one when every folder is generic.
int _ownNameIndex(List<String> segments) {
  for (int i = segments.length - 1; i >= 0; i--) {
    if (!_isGenericDiscFolder(segments[i])) return i;
  }
  return segments.length - 1;
}

/// Display labels for the disc roots [roots] of one entry, same order.
///
/// A disc's own name is its root folder, skipping generic wrappers (a box set
/// laid out as `vol.1/BD/BDMV` … `vol.6/BD/BDMV` is six `BD` folders: the
/// user-facing name is the `vol.N` folder above). When two discs still end up
/// with the same name (`Season 1/Disc 1` and `Season 2/Disc 1`), each label
/// becomes the path from the first folder that differs down to its own name.
List<String> discLabelsForRoots(List<String> roots) {
  final List<List<String>> segments = <List<String>>[
    for (final String root in roots) _pathSegments(root),
  ];
  final List<int> own = <int>[
    for (final List<String> s in segments) _ownNameIndex(s),
  ];
  final List<String> names = <String>[
    for (int i = 0; i < roots.length; i++)
      segments[i].isEmpty ? roots[i] : segments[i][own[i]],
  ];
  if (names.toSet().length == names.length) return names;
  int common = segments.isEmpty ? 0 : segments.first.length;
  for (final List<String> s in segments.skip(1)) {
    int i = 0;
    while (i < common && i < s.length && s[i] == segments.first[i]) {
      i++;
    }
    common = i;
  }
  return <String>[
    for (int i = 0; i < roots.length; i++)
      if (segments[i].isEmpty || common > own[i])
        names[i]
      else
        segments[i].sublist(common, own[i] + 1).join(' / '),
  ];
}

/// The disc roots behind [members], sorted by disc number / directory name
/// (natural order, so `Disc 10` sorts after `Disc 2`).
///
/// This is the single place the app asks "which discs does this entry have";
/// it maps a member path to its disc root with the engine's pure path rule.
List<DiscRef> collectDiscRefs(Iterable<VideoBookRow> members) {
  final Map<String, List<VideoBookRow>> byRoot = <String, List<VideoBookRow>>{};
  for (final VideoBookRow book in members) {
    final String? root = discRootForMemberPath(
      rootRegistry.localPathOrEmpty(book.videoPath),
    );
    if (root == null) continue;
    byRoot.putIfAbsent(root, () => <VideoBookRow>[]).add(book);
  }
  final List<String> roots = byRoot.keys.toList(growable: false);
  final List<String> labels = discLabelsForRoots(roots);
  final List<DiscRef> discs = <DiscRef>[
    for (int i = 0; i < roots.length; i++)
      _discRefFor(roots[i], byRoot[roots[i]]!, labels[i]),
  ];
  discs.sort((DiscRef a, DiscRef b) {
    final int byName = naturalCompare(a.label, b.label);
    return byName != 0 ? byName : a.rootPath.compareTo(b.rootPath);
  });
  return discs;
}

DiscRef _discRefFor(String root, List<VideoBookRow> books, String label) {
  VideoBookRow chosen = books.first;
  int? latest;
  for (final VideoBookRow book in books) {
    final int? played = book.lastPlayedAt;
    if (played != null && (latest == null || played > latest)) {
      latest = played;
      chosen = book;
    }
  }
  return DiscRef(
    rootPath: root,
    book: chosen,
    lastPlayedAt: latest,
    label: label,
  );
}

/// The disc a one-tap "play disc" opens: the most recently watched one, else
/// the first disc of the set.
DiscRef? preferredDisc(List<DiscRef> discs) {
  DiscRef? best;
  for (final DiscRef disc in discs) {
    final int? played = disc.lastPlayedAt;
    if (played == null) continue;
    if (best == null || played > best.lastPlayedAt!) best = disc;
  }
  return best ?? (discs.isEmpty ? null : discs.first);
}

/// Why a disc's authored menu cannot be opened here. The disc label stays
/// (it is a file-structure fact); this is a runtime capability.
enum DiscMenuUnavailableReason {
  /// The disc lives on a remote source that cannot share it as a disc (cloud
  /// storage, media servers): there is nothing libbluray could read.
  remote,

  /// The disc lives on a paired host whose Fushi predates disc shares
  /// (`liveLibrary.discShareV1`): update it, or download the disc.
  remoteHostTooOld,

  /// A VIDEO_TS folder DVD on a paired host: libdvdnav streams images only.
  remoteDvdFolder,

  /// The paired host could not be reached to share the disc.
  remoteUnreachable,

  /// A BD-J (Java) menu on Android / iOS: those packages ship no JVM.
  mobileBdj,

  /// A BD-J menu on a desktop build that ships no installable BD-J component.
  missingBdjComponent,
}

/// The platform facts the menu capability depends on.
enum DiscMenuPlatform { windows, macos, linux, android, ios }

/// Pure capability rule. HDMV menus work on every platform that ships the
/// navigation-capable player; BD-J needs Java:
///
/// - Android / iOS never run BD-J (no JVM in the package) — say so.
/// - Windows ships an optional private component; when the installer is part
///   of this build the session itself offers to install it, so it is not a
///   blocker. Without the installer the component is genuinely missing.
/// - macOS / Linux use a system Java runtime; whether it exists is only known
///   when libbluray starts, so the session tries and reports a real failure.
DiscMenuUnavailableReason? resolveDiscMenuAvailability({
  required bool local,
  required bool requiresJava,
  required DiscMenuPlatform platform,
  required bool bdjComponentInstallable,
}) {
  if (!local) return DiscMenuUnavailableReason.remote;
  if (!requiresJava) return null;
  return switch (platform) {
    DiscMenuPlatform.android ||
    DiscMenuPlatform.ios => DiscMenuUnavailableReason.mobileBdj,
    DiscMenuPlatform.windows =>
      bdjComponentInstallable
          ? null
          : DiscMenuUnavailableReason.missingBdjComponent,
    DiscMenuPlatform.macos || DiscMenuPlatform.linux => null,
  };
}

/// Remote disc (a paired host's disc share): [shareSupported] is the host's
/// capability, [streamBlocked] a structural limit of this disc ([RemoteDiscStreamBlock]
/// in remote_disc_menu_source.dart, passed as a bool to keep this rule pure);
/// past those the BD-J rules are the same as for a local disc.
DiscMenuUnavailableReason? resolveRemoteDiscMenuAvailability({
  required bool shareSupported,
  required bool dvdFolder,
  required bool requiresJava,
  required DiscMenuPlatform platform,
  required bool bdjComponentInstallable,
}) {
  if (!shareSupported) return DiscMenuUnavailableReason.remoteHostTooOld;
  if (dvdFolder) return DiscMenuUnavailableReason.remoteDvdFolder;
  return resolveDiscMenuAvailability(
    local: true,
    requiresJava: requiresJava,
    platform: platform,
    bdjComponentInstallable: bdjComponentInstallable,
  );
}

/// Reads the disc index (no video decoding) and applies
/// [resolveDiscMenuAvailability]. An unreadable index is not a capability
/// verdict: the session reports the real open failure instead.
Future<DiscMenuUnavailableReason?> probeDiscMenuAvailability({
  required String rootPath,
  required DiscMenuPlatform platform,
  required bool bdjComponentInstallable,
  Future<BlurayMenuInfo?> Function(String root) readMenuInfo =
      readBlurayMenuInfo,
}) async {
  final BlurayMenuInfo? info = await readMenuInfo(rootPath);
  return resolveDiscMenuAvailability(
    local: true,
    requiresJava: info?.requiresJava ?? false,
    platform: platform,
    bdjComponentInstallable: bdjComponentInstallable,
  );
}

/// What the detail page's primary button does for a disc entry.
enum DiscPrimaryKind {
  /// Open the authored disc menu ("播放原盘").
  playDisc,

  /// Plain playback of the main title, with an optional reason subtitle.
  playTitle,
}

/// Primary-button decision for a disc entry. [openMenuByDefault] is the
/// "原盘默认进入菜单" setting: off means the user wants the title directly.
DiscPrimaryKind resolveDiscPrimaryKind({
  required bool hasDisc,
  required bool openMenuByDefault,
  required DiscMenuUnavailableReason? unavailable,
}) {
  if (!hasDisc || !openMenuByDefault || unavailable != null) {
    return DiscPrimaryKind.playTitle;
  }
  return DiscPrimaryKind.playDisc;
}

/// `1:02:03` / `12:34` for the "continue watching xx:xx" secondary button.
String formatDiscResumePosition(int positionMs) {
  final int totalSeconds = positionMs ~/ 1000;
  final int hours = totalSeconds ~/ 3600;
  final int minutes = (totalSeconds % 3600) ~/ 60;
  final int seconds = totalSeconds % 60;
  final String ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$ss';
  }
  return '$minutes:$ss';
}
