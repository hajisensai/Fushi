import 'package:drift/native.dart';
import 'package:fushi/src/media/novel/online/lnreader_legacy_state.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_state_store.dart';
import 'package:fushi_core/fushi_core.dart';

/// 单测用的 LNReader 状态库：内存 Drift 库上的 [LnReaderStateStore]。调用方在
/// `tearDown` 里 `close` 返回的库。
({FushiDatabase db, LnReaderStateStore store}) newLnReaderTestStore() {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  return (db: db, store: LnReaderStateStore(db));
}

/// 旧状态已导入（或没有旧状态）的宿主步骤替身。
Future<void> lnReaderAlreadyImported() async {}

/// 直接往表里放已装插件 / 仓库（单测的「预置状态」）。
Future<void> seedLnReaderState(
  LnReaderStateStore store, {
  List<LnReaderStore> stores = const <LnReaderStore>[],
  List<LnReaderInstalledPlugin> plugins = const <LnReaderInstalledPlugin>[],
}) => store.importLegacy(
  LnReaderLegacySnapshot(
    stores: stores,
    plugins: plugins,
    storage: const <String, Map<String, Object?>>{},
    unreadable: const <String>[],
  ),
  importedAt: 0,
);

/// 一个已装插件（只关心 id 时用）。
LnReaderInstalledPlugin testInstalledLnReaderPlugin(
  String id, {
  String name = '',
  String site = 'https://example.com/',
  String lang = '日本語',
  String version = '1.0.0',
  String storeUrl = '',
}) => LnReaderInstalledPlugin(
  id: id,
  name: name.isEmpty ? id : name,
  site: site,
  lang: lang,
  version: version,
  url: '',
  iconUrl: '',
  storeUrl: storeUrl,
  enabled: true,
  pinned: false,
  sortOrder: 0,
  installedAt: 0,
);
