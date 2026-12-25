import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/utils/net/app_http.dart';
import 'package:path/path.dart' as path;

import 'package:fushi/src/media/manga/cookie/manga_cookie_jar.dart';
import 'package:fushi/src/media/novel/online/lnreader_acquisition_backend.dart';
import 'package:fushi/src/media/novel/online/lnreader_cloudflare.dart';
import 'package:fushi/src/media/novel/online/lnreader_ctl.dart';
import 'package:fushi/src/media/novel/online/lnreader_downloaded_book_images.dart';
import 'package:fushi/src/media/novel/online/lnreader_extensions_section.dart';
import 'package:fushi/src/media/novel/online/lnreader_fetch_bridge.dart';
import 'package:fushi/src/media/novel/online/lnreader_installed_sources_section.dart';
import 'package:fushi/src/media/novel/online/lnreader_manager.dart';
import 'package:fushi/src/media/novel/online/lnreader_models.dart';
import 'package:fushi/src/media/novel/online/lnreader_online_book.dart';
import 'package:fushi/src/media/novel/online/lnreader_runtime.dart';
import 'package:fushi/src/media/novel/online/lnreader_source_browse_page.dart';
import 'package:fushi/src/media/novel/online/lnreader_state_store.dart';
import 'package:fushi/src/media/novel/online_book/lnreader_installed.dart';
import 'package:fushi/src/media/novel/online_book/online_novel_chapter_loader.dart';
import 'package:fushi/src/media/novel/online_book/online_novel_missing_images.dart';
import 'package:fushi/src/media/online/online_sources_search_page.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/restricted/online_novel_acquisition_feature.dart';
import 'package:fushi/src/restricted/online_novel_feature.dart';
import 'package:fushi/src/restricted/online_novel_ops_feature.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';

/// 装配小说在线源（LNReader 插件宿主）。
void installOnlineNovelFeature() {
  onlineNovelFeature.install(const _LnReaderFeature());
  onlineNovelAcquisitionBackend.install(
    (AppModel appModel) => LnReaderNovelAcquisitionBackend(appModel: appModel),
  );
  onlineNovelOpsFeature.install(const LnReaderOpsFeature());
}

class _LnReaderFeature implements OnlineNovelFeature {
  const _LnReaderFeature();

  @override
  String get legacyBuiltinStoreUrl => kLnReaderLegacyOfficialStoreUrl;

  @override
  OnlineNovelHost createHost({
    required FushiDatabase database,
    required Directory rootDirectory,
    required Future<void> Function() ensureImported,
  }) {
    late final LnReaderManager manager;
    // Cloudflare 放行 cookie 落在 LNReader 根目录下（删目录即彻底卸载）。
    final LnReaderCloudflare cloudflare = LnReaderCloudflare(
      MangaCookieJar(File(path.join(rootDirectory.path, 'cookies.json'))),
    );
    final WebViewLnReaderRuntime runtime = WebViewLnReaderRuntime(
      fetchBridge: LnReaderFetchBridge(
        clientFactory: createAppHttpClient,
        cloudflare: cloudflare,
      ),
      onStoragePersist: (String pluginId, Map<String, Object?> data) =>
          manager.persistStorage(pluginId, data),
    );
    manager = LnReaderManager(
      rootDirectory: rootDirectory,
      store: LnReaderStateStore(database),
      ensureImported: ensureImported,
      runtime: runtime,
      cloudflare: cloudflare,
      httpClientFactory: createAppHttpClient,
      // 只有真实 app 进页即刷新用户添加的仓库（单测构造的 manager 不碰外网）。
      refreshOnInitialise: true,
      fetchDownloadCounts: true,
    );
    unawaited(manager.initialise());
    return manager;
  }

  @override
  void disposeHost(OnlineNovelHost host) => (host as LnReaderManager).dispose();

  @override
  OnlineNovelChapterLoader? chapterLoaderFor({
    required EpubBookRow? row,
    required String extractDir,
    required FushiDatabase database,
    required OnlineNovelHost Function() host,
  }) => lnReaderOnlineChapterLoaderFor(
    row: row,
    extractDir: extractDir,
    database: database,
    manager: () => host() as LnReaderManager,
  );

  @override
  OnlineNovelMissingImagesRetrier? downloadedBookImagesFor({
    required EpubBookRow? row,
    required String extractDir,
    required FushiDatabase database,
    required OnlineNovelHost Function() host,
  }) => lnReaderDownloadedBookImagesFor(
    row: row,
    extractDir: extractDir,
    database: database,
    manager: () => host() as LnReaderManager,
  );

  @override
  Widget installedSourcesSliver(
    BuildContext context, {
    required OnlineNovelHost host,
    required VoidCallback onBrowseExtensions,
  }) {
    final LnReaderManager manager = host as LnReaderManager;
    return LnReaderInstalledSourcesSection(
      key: const ValueKey<String>('book_lnreader_sources'),
      manager: manager,
      onOpenSource: (LnReaderInstalledPlugin plugin) =>
          Navigator.of(context).push(
            adaptivePageRoute<void>(
              context: context,
              builder: (BuildContext context) =>
                  LnReaderSourceBrowsePage(manager: manager, plugin: plugin),
            ),
          ),
      onSearchAll: () => Navigator.of(context).push(
        adaptivePageRoute<void>(
          context: context,
          builder: (BuildContext context) => OnlineSourcesSearchPage(
            keyPrefix: 'novel_global_search',
            catalogs: () => lnReaderSearchCatalogs(manager),
          ),
        ),
      ),
      onBrowseExtensions: onBrowseExtensions,
    );
  }

  @override
  Widget extensionsSliver({
    required OnlineNovelHost host,
    required bool stores,
    VoidCallback? onOpenStores,
  }) => LnReaderExtensionsSection(
    key: ValueKey<String>(
      'book_lnreader_extensions_${stores ? 'stores' : 'extensions'}',
    ),
    manager: host as LnReaderManager,
    showStores: stores,
    showCatalog: !stores,
    onOpenStores: onOpenStores,
  );
}
