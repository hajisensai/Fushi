/// app 当互联 host 的**测试装配夹具**（引擎那一半见
/// `packages/fushi_engine/test/support/host_test_assembly.dart`，这里一并带出去）。
library;

import 'package:fushi_engine/sync/subscriptions/host_subscription_host.dart';
import 'package:fushi_engine/sync/downloads/host_download_host.dart';
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine.dart';
import 'package:fushi_engine/sync/interconnect_module.dart';
import 'package:fushi_engine/sync/optional_host_modules.dart';
import 'package:fushi_engine/sync/torrent_engine/host_torrent_engine_routes.dart';
import 'package:fushi_engine/sync/subscriptions/host_subscription_module.dart';
import 'package:fushi_engine/sync/downloads/host_download_routes.dart';
import 'package:fushi/src/sync/app_host_services.dart';
import 'package:fushi_engine/sync/local_library_host_service.dart'
    show
        LibraryBookDiskCleanup,
        LibraryDictionaryDeletedCleanup,
        LibraryHostDependencies,
        LibraryPdfBookImporter;
import 'package:fushi_engine/sync/online_library_sync.dart'
    show OnlineLibraryParticipant;
import 'package:fushi_engine/sync/online_manga_host_reader.dart'
    show OnlineMangaHostReader;

import '../../../packages/fushi_engine/test/support/host_test_assembly.dart';

export '../../../packages/fushi_engine/test/support/host_test_assembly.dart';

/// 只给用得到的那几样的 [AppHostServices]，其余一律记「测试没装」。
AppHostServices partialAppHostServices({
  required FushiRemoteLookupService Function() remoteLookupServiceFactory,
  FushiRemoteMiningService Function()? miningServiceFactory,
  VideoRemoteService Function()? videoRemoteServiceFactory,
  Future<void> Function()? videoRemoteStopped,
  FushiRemoteHistoryService Function()? historyServiceFactory,
  FushiLibraryHostService Function()? libraryServiceFactory,
  MangaOcrService Function()? mangaOcrServiceFactory,
  Map<String, MangaOcrService> Function()? mangaOcrModelServicesFactory,
  Future<HostJobManager> Function()? hostJobsFactory,
  HostDownloadHost Function()? downloadsFactory,
  HostSubscriptionHost Function()? subscriptionsFactory,
  HostTorrentEngine Function()? torrentEngineFactory,
  HostAssistantProvider Function()? assistantFactory,
  EngineMusicLibraryHost Function()? musicLibraryFactory,
  VideoSubtitleBackfillRunner? videoSubtitleBackfill,
  HostSelfUpdater Function()? hostSelfUpdater,
  InterconnectLeaderboardLinkHost Function()? leaderboardLinkHost,
  InterconnectSourceShareHost Function()? sourceShareHost,
  InterconnectPluginRelayHost? Function()? pluginRelayHost,
  SrsRemoteStoreService? Function()? srsRemoteStore,
  bool Function()? srsSync2Joined,
  PrefStore Function()? prefsStore,
  AiSettingsSource Function()? aiRelaySettings,
}) => AppHostServices(
  remoteLookupServiceFactory: remoteLookupServiceFactory,
  miningServiceFactory: testSlot<FushiRemoteMiningService Function()>(
    miningServiceFactory,
  ),
  videoRemoteServiceFactory: testSlot<VideoRemoteService Function()>(
    videoRemoteServiceFactory,
  ),
  videoRemoteStopped: testSlot<Future<void> Function()>(videoRemoteStopped),
  historyServiceFactory: testSlot<FushiRemoteHistoryService Function()>(
    historyServiceFactory,
  ),
  libraryFactory: testSlot<AppLibraryHost>(
    libraryServiceFactory == null
        ? null
        : AppLibraryHost(
            dependencies: const LibraryHostDependencies(
              pdfBookImporter: HostNotApplicable<LibraryPdfBookImporter>(
                kTestNotWired,
              ),
              bookDiskCleanup: HostNotApplicable<LibraryBookDiskCleanup>(
                kTestNotWired,
              ),
              dictionaryDeletedCleanup:
                  HostNotApplicable<LibraryDictionaryDeletedCleanup>(
                    kTestNotWired,
                  ),
              onlineMangaReader: HostNotApplicable<OnlineMangaHostReader>(
                kTestNotWired,
              ),
              onlineLibraryParticipant:
                  HostNotApplicable<OnlineLibraryParticipant>(kTestNotWired),
            ),
            build: (LibraryHostDependencies _) =>
                probeLibraryModules(libraryServiceFactory()),
          ),
  ),
  mangaOcrServiceFactory: testSlot<MangaOcrService Function()>(
    mangaOcrServiceFactory,
  ),
  mangaOcrModelServicesFactory:
      testSlot<Map<String, MangaOcrService> Function()>(
        mangaOcrModelServicesFactory,
      ),
  hostJobsFactory: testSlot<Future<HostJobManager> Function()>(hostJobsFactory),
  downloadsFactory: testSlot<InterconnectHostModule Function()>(
    downloadsFactory == null
        ? null
        : () => HostDownloadsInterconnectModule(downloadsFactory()),
  ),
  subscriptionsFactory: testSlot<InterconnectHostModule Function()>(
    subscriptionsFactory == null
        ? null
        : () => HostSubscriptionsInterconnectModule(subscriptionsFactory()),
  ),
  torrentEngineFactory: testSlot<PeerTorrentEngineModuleFactory Function()>(
    torrentEngineFactory == null
        ? null
        : () =>
              (PairedPeerIdsByCredentialFingerprint pairedPeerIds) =>
                  HostTorrentEngineInterconnectModule(
                    torrentEngineFactory(),
                    pairedPeerIdsByCredentialFingerprint: pairedPeerIds,
                  ),
  ),
  assistantFactory: testSlot<HostAssistantProvider Function()>(
    assistantFactory,
  ),
  musicLibraryFactory: testSlot<EngineMusicLibraryHost Function()>(
    musicLibraryFactory,
  ),
  videoSubtitleBackfill: testSlot<VideoSubtitleBackfillRunner>(
    videoSubtitleBackfill,
  ),
  hostSelfUpdater: testSlot<HostSelfUpdater Function()>(hostSelfUpdater),
  leaderboardLinkHost: testSlot<InterconnectLeaderboardLinkHost Function()>(
    leaderboardLinkHost,
  ),
  sourceShareHost: testSlot<InterconnectSourceShareHost Function()>(
    sourceShareHost,
  ),
  pluginRelayHost: testSlot<InterconnectPluginRelayHost? Function()>(
    pluginRelayHost,
  ),
  srsRemoteStore: testSlot<SrsRemoteStoreService? Function()>(srsRemoteStore),
  srsSync2Joined: testSlot<bool Function()>(srsSync2Joined),
  prefsStore: testSlot<PrefStore Function()>(prefsStore),
  aiRelaySettings: testSlot<AiSettingsSource Function()>(aiRelaySettings),
);
