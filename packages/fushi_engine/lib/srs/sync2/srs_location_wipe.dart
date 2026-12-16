/// Deletes ONLY SRS sync data (`fushi-srs/`) on a remote [SyncAssetStore] or
/// local [SrsFolderLocation], leaving all other Fushi sync data (books,
/// reader progress, videos, manga, settings) untouched.
library;

import 'dart:io';

import 'package:fushi_engine/srs/sync2/srs_folder_location.dart';
import 'package:fushi_engine/srs/sync2/srs_location_store.dart'
    show kSrsSync2Namespace;
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:path/path.dart' as p;

/// Deletes SRS sync directories under `fushi-srs/` on [backend].
///
/// When [dir] is provided, only `fushi-srs/<dir>` is deleted; when null, all
/// entries under `fushi-srs/` are deleted. Never touches any other namespace.
Future<int> srsWipeRemoteSrs(SyncAssetStore backend, {String? dir}) async {
  final String nsId = await backend.ensureNamespace(kSrsSync2Namespace);
  final List<AssetEntry> children = await backend.listChildren(nsId);
  int deleted = 0;
  for (final AssetEntry child in children) {
    if (dir != null && child.name != dir) continue;
    await backend.deleteAsset(child.id, isFolder: child.isFolder);
    deleted++;
  }
  return deleted;
}

/// Deletes SRS sync directories under `<folder>/fushi-srs/` for [location].
///
/// When [dir] is provided, only `fushi-srs/<dir>` is deleted; when null, all
/// entries under `fushi-srs/` are deleted. Never touches files outside `fushi-srs`.
Future<int> srsWipeFolderSrs(SrsFolderLocation location, {String? dir}) async {
  final Directory nsDir = Directory(p.join(location.path, kSrsSync2Namespace));
  if (!nsDir.existsSync()) return 0;
  if (dir != null) {
    if (dir.isEmpty ||
        dir == '.' ||
        dir == '..' ||
        dir.contains('/') ||
        dir.contains('\\') ||
        p.isAbsolute(dir)) {
      throw ArgumentError.value(dir, 'dir', 'must be a single directory name');
    }
    final Directory target = Directory(p.join(nsDir.path, dir));
    if (!target.existsSync()) return 0;
    await target.delete(recursive: true);
    return 1;
  }
  int deleted = 0;
  await for (final FileSystemEntity entity in nsDir.list(followLinks: false)) {
    await entity.delete(recursive: true);
    deleted++;
  }
  return deleted;
}
