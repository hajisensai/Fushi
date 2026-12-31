import 'dart:io';

import 'package:fushi/src/sync/remote_zip.dart';
import 'package:fushi/src/sync/sync_asset_range_reader.dart';
import 'package:fushi/src/sync/sync_obfuscator.dart';
import 'package:fushi_engine/dictionary/dictionary_edition.dart';
import 'package:fushi_engine/sync/remote_json.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/sync_asset_store.dart';
import 'package:fushi_engine/utils/archive/zip_central_directory.dart';
import 'package:fushi_engine/utils/archive/zip_range_archive.dart';
import 'package:meta/meta.dart';

/// 云盘词典包的后缀。
const String kCloudDictionarySuffix = '.fushidict';

/// Hibiki 时代写下的同一后缀（W9-4 改名前）。**只读不写**：云根迁移只把根文件夹
/// 改名、内容原样保留，用户云上仍有旧后缀资产；只认新后缀会让他们的远端词典凭空消失。
const String kLegacyCloudDictionarySuffix = '.hibikidict';

/// 词典包**版次旁注**的后缀（反馈 ZHr8nhs8vF）：`<词典名>~<版次标识>-<包字节数>` + 本后缀，
/// 内容是 [DictionaryEdition] 的 JSON。老版本列举时只认词典包后缀，看不见它。
const String kDictionaryEditionMarkerSuffix = '.fushidictedition';

/// 资产名里的词典名；不是词典包为 null。
String? cloudDictionaryNameOf(String assetName) {
  for (final String suffix in const <String>[
    kCloudDictionarySuffix,
    kLegacyCloudDictionarySuffix,
  ]) {
    if (assetName.endsWith(suffix)) {
      return assetName.substring(0, assetName.length - suffix.length);
    }
  }
  return null;
}

/// 词典 [name] 的版次旁注资产名。字节数把旁注钉在它描述的那份包上：老版本会按原名重传自己
/// 那份（BUG-6811 的修复），那之后旧旁注对不上大小，不再采信。
@visibleForTesting
String dictionaryEditionMarkerName(
  String name,
  DictionaryEdition edition,
  int packageBytes,
) =>
    '$name~${edition.fingerprint}-$packageBytes$kDictionaryEditionMarkerSuffix';

typedef _Marker = ({
  AssetEntry asset,
  String name,
  String fingerprint,
  int packageBytes,
});

final RegExp _markerPattern = RegExp(r'^(.+)~([0-9a-f]{16})-([0-9]{1,15})$');

_Marker? _parseMarker(AssetEntry asset) {
  if (!asset.name.endsWith(kDictionaryEditionMarkerSuffix)) return null;
  final RegExpMatch? m = _markerPattern.firstMatch(
    asset.name.substring(
      0,
      asset.name.length - kDictionaryEditionMarkerSuffix.length,
    ),
  );
  if (m == null) return null;
  return (
    asset: asset,
    name: m[1]!,
    fingerprint: m[2]!,
    packageBytes: int.parse(m[3]!),
  );
}

/// 云盘上的一个词典包。
class CloudDictionary {
  const CloudDictionary(this.name, this.asset);

  final String name;
  final AssetEntry asset;
}

/// 云盘 `__dictionaries__` 里的词典包与各自的版次。
class CloudDictionaries {
  CloudDictionaries._(this._store, this._namespace, this.packages);

  final SyncAssetStore _store;
  final String _namespace;

  /// 按词典名（新旧后缀并存时取新后缀那份）。
  final Map<String, CloudDictionary> packages;

  /// 每个包的版次；读不出来的只有名字，同时登记在 [unread]。
  final Map<String, DictionaryEdition> editions = <String, DictionaryEdition>{};

  /// 版次读不出来的词典名：没有旁注的旧包，而且不需要（或没法）读包里的清单。
  final Set<String> unread = <String>{};

  /// 每个词典名下的全部旁注（含对不上的旧旁注）。
  final Map<String, List<AssetEntry>> _markers = <String, List<AssetEntry>>{};

  /// 列举 [namespace] 并弄清每个包的版次。
  ///
  /// 旁注的标识与 [local] 同名那份相同 → 就是同一份，不读内容；否则读旁注。没有旁注的包
  /// （老版本传的）只在判断用得上时读包内清单：本机有同名的，或它被别的版次点名替代过；读到
  /// 就补一份旁注，以后不再读。后端不能按区间读时（FTP），只有本机确实更新过这一本才为它下载
  /// 整包到 [tempFile]，其余算读不出来。
  ///
  /// 单个包读失败经 [onError] 记一条、按读不出来算，不影响其余。
  static Future<CloudDictionaries> read(
    SyncAssetStore store,
    String namespace, {
    required Map<String, DictionaryEdition> local,
    required File Function() tempFile,
    required void Function(String what, Object error) onError,
  }) async {
    final Map<String, CloudDictionary> packages = <String, CloudDictionary>{};
    final List<_Marker> markers = <_Marker>[];
    for (final AssetEntry e in await store.listChildren(namespace)) {
      if (e.isFolder) continue;
      final _Marker? marker = _parseMarker(e);
      if (marker != null) markers.add(marker);
      final String? name = cloudDictionaryNameOf(e.name);
      if (name == null) continue;
      if (packages.containsKey(name) &&
          !e.name.endsWith(kCloudDictionarySuffix)) {
        continue;
      }
      packages[name] = CloudDictionary(name, e);
    }

    final CloudDictionaries cloud = CloudDictionaries._(
      store,
      namespace,
      packages,
    );
    final Map<String, _Marker> current = <String, _Marker>{};
    for (final _Marker m in markers) {
      (cloud._markers[m.name] ??= <AssetEntry>[]).add(m.asset);
      final CloudDictionary? package = packages[m.name];
      if (package != null && _describes(m.packageBytes, package.asset)) {
        current[m.name] = m;
      }
    }

    for (final CloudDictionary c in packages.values) {
      final _Marker? marker = current[c.name];
      if (marker == null) continue;
      final DictionaryEdition? mine = local[c.name];
      if (mine != null && mine.fingerprint == marker.fingerprint) {
        cloud.editions[c.name] = mine;
        continue;
      }
      try {
        final DictionaryEdition? edition = await store
            .readJsonAsset<DictionaryEdition>(
              marker.asset.id,
              _editionFromJson,
            );
        if (edition != null && edition.name == c.name) {
          cloud.editions[c.name] = edition;
        }
      } catch (e) {
        onError('read dictionary edition "${marker.asset.name}"', e);
      }
    }

    final Set<String> superseded = <String>{
      for (final DictionaryEdition e in <DictionaryEdition>[
        ...local.values,
        ...cloud.editions.values,
      ])
        for (final DictionaryEdition old in e.supersedes) old.name,
    };
    final SyncAssetRangeReader? ranges = plainAssetRangeReaderOf(store);
    for (final CloudDictionary c in packages.values) {
      if (cloud.editions.containsKey(c.name)) continue;
      cloud.editions[c.name] = DictionaryEdition(name: c.name);
      cloud.unread.add(c.name);
      if (!local.containsKey(c.name) && !superseded.contains(c.name)) continue;
      try {
        final DictionaryEdition? edition = await cloud._readPackage(
          c,
          ranges: ranges,
          download: superseded.contains(c.name) ? tempFile : null,
        );
        if (edition == null || edition.name != c.name) continue;
        cloud.editions[c.name] = edition;
        cloud.unread.remove(c.name);
        final int? bytes = c.asset.sizeBytes;
        if (bytes != null) await cloud._writeMarker(edition, bytes);
      } on ZipCentralDirectoryException {
        // 传到一半断线留下的半个包（BUG-6811）：读不出版次，由编排的残包检查按原名重传；
        // 不归这里报错。
      } catch (e) {
        onError('read dictionary package "${c.asset.name}"', e);
      }
    }
    return cloud;
  }

  /// 包 [c] 自己声明的版次。[ranges] 为 null 或服务器不支持区间读时，[download] 非空才下载
  /// 整包来读。
  Future<DictionaryEdition?> _readPackage(
    CloudDictionary c, {
    required SyncAssetRangeReader? ranges,
    required File Function()? download,
  }) async {
    if (ranges != null) {
      try {
        return await SyncAssetPackageService.readDictionaryPackageEdition(
          await openRemoteZip(ranges, c.asset),
        );
      } on SyncAssetRangeUnsupported {
        // 落到整包下载那一支。
      }
    }
    if (download == null) return null;
    final File file = download();
    try {
      await _store.getAsset(c.asset.id, file);
      return await withZipFile<DictionaryEdition?>(
        file.path,
        SyncAssetPackageService.readDictionaryPackageEdition,
      );
    } finally {
      if (await file.exists()) await file.delete();
    }
  }

  /// 把词典 [name] 的包换成 [package]（资产名 [assetName]），并让旁注跟上。
  ///
  /// 先传包、再写新旁注、最后清旧的：中途断开时旧旁注对不上新包的大小，下次按没有旁注处理。
  Future<void> replacePackage(
    String name, {
    required String assetName,
    required File package,
    required DictionaryEdition edition,
    SyncTransferProgress? onProgress,
  }) async {
    final int bytes = await package.length();
    await _store.putAsset(
      _namespace,
      assetName,
      package,
      onProgress: onProgress,
    );
    final CloudDictionary? old = packages[name];
    if (old != null && old.asset.name != assetName) {
      await _store.deleteAsset(old.asset.id);
    }
    await _writeMarker(edition, bytes);
  }

  /// 删掉词典包 [c] 和它的旁注。
  Future<void> remove(CloudDictionary c) async {
    await _store.deleteAsset(c.asset.id);
    await _deleteMarkers(c.name);
  }

  Future<void> _writeMarker(DictionaryEdition edition, int packageBytes) async {
    final String markerName = dictionaryEditionMarkerName(
      edition.name,
      edition,
      packageBytes,
    );
    await _store.putJsonAsset(_namespace, markerName, edition.toJson());
    await _deleteMarkers(edition.name, keep: markerName);
  }

  Future<void> _deleteMarkers(String name, {String? keep}) async {
    for (final AssetEntry marker in _markers[name] ?? const <AssetEntry>[]) {
      if (marker.name != keep) await _store.deleteAsset(marker.id);
    }
    _markers.remove(name);
  }

  /// 旁注记的包大小是不是 [asset] 这一份：混淆层会给包加一段魔数头。
  static bool _describes(int packageBytes, AssetEntry asset) {
    final int? size = asset.sizeBytes;
    return size == null ||
        size == packageBytes ||
        size == packageBytes + SyncObfuscator.magicHeaderLength;
  }
}

@remoteJsonParser
DictionaryEdition _editionFromJson(Object? json) =>
    DictionaryEdition.fromJson((json! as Map<Object?, Object?>).cast());
