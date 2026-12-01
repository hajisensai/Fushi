import 'package:drift/native.dart';
import 'package:fushi/src/media/novel/online/lnreader_legacy_state.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_state_store.dart';
import 'package:fushi_core/fushi_core.dart';

/// 单测用的 LNReader 状态库：内存 Drift 库上的 [LnReaderStateStore]。调用方在
/// `tearDown` 里 `close` 返回的库。
({FushiDatabase db, LnReaderStateStore store}) newLnReaderTestStore() {
  final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
  return (db: db, store: LnReaderStateStore(db));
}

/// 单测读 manager 列表的捷径：生产代码只能从 [LnReaderReady] 上取列表，单测里
/// 「此刻应当已就绪」是断言的一部分——没就绪就抛，不会把空占位当真相。
extension LnReaderManagerTestView on LnReaderManager {
  LnReaderReady get readyView => switch (state) {
    final LnReaderReady ready => ready,
    final LnReaderState other => throw StateError('LNReader not ready: $other'),
  };

  List<LnReaderInstalledPlugin> get installed => readyView.installed;

  List<LnReaderStore> get stores => readyView.stores;

  LnReaderInstalledPlugin? installedById(String id) =>
      readyView.installedById(id);

  bool hasUpdate(LnReaderRepoPlugin plugin) => readyView.hasUpdate(plugin);

  /// 导入失败的原始错误；没失败为 null。
  Exception? get loadError => switch (state) {
    LnReaderLoadFailed(:final LnReaderStateUnavailable error) => error.cause,
    _ => null,
  };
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

/// v182 `state.json` 里一项 `installed` 的形态（写旧状态夹具、按字段比对用）。生产
/// 代码不再写这种 JSON，只有导入读它（`LnReaderInstalledPlugin.tryFromJson`）。
Map<String, Object?> lnReaderLegacyPluginJson(LnReaderInstalledPlugin plugin) =>
    <String, Object?>{
      'id': plugin.id,
      'name': plugin.name,
      'site': plugin.site,
      'lang': plugin.lang,
      'version': plugin.version,
      'url': plugin.url,
      'iconUrl': plugin.iconUrl,
      'storeUrl': plugin.storeUrl,
      'enabled': plugin.enabled,
      'pinned': plugin.pinned,
      'sortOrder': plugin.sortOrder,
      'installedAt': plugin.installedAt,
      'mergeLineBreaks': plugin.mergeLineBreaks,
    };
