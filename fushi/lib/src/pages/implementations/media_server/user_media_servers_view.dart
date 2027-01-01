import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'package:fushi/src/media/discovery/audiobookshelf_server_config.dart';
import 'package:fushi/src/media/discovery/user_servers/jellyfin_book_discovery_source.dart';
import 'package:fushi/src/media/kavita/kavita_server_config.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/discovery_host.dart';
import 'package:fushi/src/pages/implementations/audiobookshelf/audiobookshelf_library_view.dart';
import 'package:fushi/src/pages/implementations/audiobookshelf/audiobookshelf_ui_helpers.dart';
import 'package:fushi/src/pages/implementations/kavita/kavita_books_view.dart';
import 'package:fushi/src/pages/implementations/kavita/kavita_browse_page.dart'
    show KavitaLibrariesPage, usableKavitaServers;
import 'package:fushi/src/pages/implementations/media_discovery_source_page.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_server_list_view.dart';
import 'package:fushi/src/pages/implementations/media_server/media_server_widgets.dart';
import 'package:fushi/src/utils/components/fushi_floating_chrome.dart'
    show FushiFloatingChromeInset;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/utils/adaptive/adaptive_widgets.dart';
import 'package:fushi/src/utils/components/fushi_material_components.dart';
import 'package:fushi_engine/media/audiobook/audiobookshelf/audiobookshelf_api.dart';
import 'package:fushi/src/sync/jellyfin_video_client.dart'
    show JellyfinServerConfig;
import 'package:fushi/src/utils/state_resource_scope.dart';
import 'package:fushi_engine/media/discovery/discovery_models.dart'
    show DiscoveryMediaKind;

/// 取 Audiobookshelf 服务器的共享协议层实例；未登录返回 null。
typedef AudiobookshelfApiFor =
    AudiobookshelfApi? Function(AudiobookshelfServerConfig server);

/// 「媒体服务器」页签所在的库页域。视频域的 Jellyfin / Emby / Plex 走
/// `MediaServerBrowsePage`，与这里共用同一个列表组件（[MediaServerGroupedList]）。
enum UserMediaServersDomain {
  /// 书：Kavita（书籍库）+ Audiobookshelf + Jellyfin（书籍库里的书与有声书）。
  book,

  /// 漫画：Kavita（图片归档库）+ Jellyfin（书籍库里的图片包）。
  manga,
}

/// [domain] 下用户配置了**可用**服务器（Kavita 有地址与 API key；Audiobookshelf
/// 已启用且已登录；[jellyfin] 由 `JellyfinBookServers` 筛过，只含有书籍库的）才有「媒体服务器」页签：空壳页签只会让人困惑。
bool hasUserMediaServers(
  UserMediaServersDomain domain, {
  required List<KavitaServerConfig> kavita,
  required List<AudiobookshelfServerConfig> audiobookshelf,
  required List<JellyfinServerConfig> jellyfin,
}) =>
    usableKavitaServers(kavita).isNotEmpty ||
    jellyfin.isNotEmpty ||
    (domain == UserMediaServersDomain.book &&
        audiobookshelfTabServers(audiobookshelf).isNotEmpty);

/// 书 / 漫画页在场期间，回到前台就重问各台 Jellyfin 有没有书籍库：库是用户在服务器那边
/// 建的，切回来正是它可能刚出现的时候。页面走了就不再听（两个 provider 都 autoDispose）。
final _jellyfinBookRecheckProvider = Provider.autoDispose<void>((Ref ref) {
  final AppLifecycleListener lifecycle = AppLifecycleListener(
    onResume: () => unawaited(
      ref.read(discoveryHostProvider).jellyfinBookServers.recheckOnResume(),
    ),
  );
  ref.onDispose(lifecycle.dispose);
});

/// 库页壳订阅的「该域有没有媒体服务器」：设置里增删 / 登录登出服务器后
/// （`prefsRepo` / `discoveryHost` 通知经 [AppModel] 转发）页签随之出现 / 消失。
final userMediaServersAvailableProvider = Provider.autoDispose
    .family<bool, UserMediaServersDomain>((
      AutoDisposeRef<bool> ref,
      UserMediaServersDomain domain,
    ) {
      ref.watch(_jellyfinBookRecheckProvider);
      final List<JellyfinServerConfig> jellyfin = ref.watch(
        discoveryHostProvider.select(
          (DiscoveryHost host) => host.jellyfinBookServers.servers,
        ),
      );
      return ref.watch(
        appProvider.select(
          (AppModel app) => hasUserMediaServers(
            domain,
            kavita: app.prefsRepo.kavitaServers,
            audiobookshelf: app.prefsRepo.discoveryAudiobookshelfServers,
            jellyfin: jellyfin,
          ),
        ),
      );
    });

/// [domain] 的服务器行。点行压入这台服务器的浏览页。
List<MediaServerListRowData> userMediaServerRows(
  BuildContext context,
  UserMediaServersDomain domain, {
  required List<KavitaServerConfig> kavita,
  required List<AudiobookshelfServerConfig> audiobookshelf,
  required List<JellyfinServerConfig> jellyfin,
  required AudiobookshelfApiFor apiFor,
}) => <MediaServerListRowData>[
  for (final KavitaServerConfig s in usableKavitaServers(kavita))
    MediaServerListRowData(
      id: 'kavita-${s.id}',
      name: s.displayName,
      url: s.serverUrl.toString(),
      kindLabel: t.kavita_source_name,
      icon: domain == UserMediaServersDomain.book
          ? FushiIcons.books
          : FushiIcons.manga,
      onTap: () => _push(
        context,
        domain == UserMediaServersDomain.book
            ? _ServerPage(
                title: s.displayName,
                body: KavitaBooksView(servers: <KavitaServerConfig>[s]),
              )
            : KavitaLibrariesPage(server: s),
      ),
    ),
  if (domain == UserMediaServersDomain.book)
    for (final AudiobookshelfServerConfig s in audiobookshelfTabServers(
      audiobookshelf,
    ))
      MediaServerListRowData(
        id: 'abs-${s.id}',
        name: s.displayName,
        url: s.serverUrl.toString(),
        kindLabel: t.library_view_audiobookshelf,
        icon: FushiIcons.server,
        onTap: () => _push(
          context,
          _ServerPage(
            title: s.displayName,
            body: AudiobookshelfLibraryView(
              servers: <AudiobookshelfServerConfig>[s],
              apiFor: apiFor,
            ),
          ),
        ),
      ),
  for (final JellyfinServerConfig s in jellyfin)
    MediaServerListRowData(
      id: jellyfinBookSourceIdFor(s),
      name: s.serverName ?? s.serverUrl,
      url: s.serverUrl,
      kindLabel: 'Jellyfin',
      icon: domain == UserMediaServersDomain.book
          ? FushiIcons.books
          : FushiIcons.manga,
      onTap: () => _push(
        context,
        MediaDiscoverySourcePage(
          title: s.serverName ?? s.serverUrl,
          kinds: domain == UserMediaServersDomain.book
              ? const <DiscoveryMediaKind>[
                  DiscoveryMediaKind.novel,
                  DiscoveryMediaKind.audiobook,
                ]
              : const <DiscoveryMediaKind>[DiscoveryMediaKind.manga],
          sourceId: jellyfinBookSourceIdFor(s),
        ),
      ),
    ),
];

void _push(BuildContext context, Widget page) {
  Navigator.of(
    context,
  ).push<void>(adaptivePageRoute<void>(context: context, builder: (_) => page));
}

/// 从「媒体服务器」页签点进的一台服务器：设计系统自适应的页面脚手架（返回键
/// 由脚手架按设计系统给），正文铺到页头底下、按页头让位加顶部内边距——与它在
/// 库页壳里时读同一个让位口 [FushiFloatingChromeInset]。
class _ServerPage extends StatelessWidget {
  const _ServerPage({required this.title, required this.body});

  final String title;
  final Widget body;

  @override
  Widget build(BuildContext context) => FushiPageScaffold(
    masthead: true,
    title: title,
    headerCompact: true,
    body: Builder(
      builder: (BuildContext context) => FushiFloatingChromeInset(
        top: MediaQuery.paddingOf(context).top,
        child: body,
      ),
    ),
  );
}

/// 书 / 漫画「媒体服务器」页签正文：与视频域同一个服务器列表组件。监听
/// `prefsRepo` 与 `discoveryHost`，设置里增删服务器回来即刷新。
class UserMediaServersView extends ConsumerStatefulWidget {
  const UserMediaServersView({required this.domain, super.key});

  final UserMediaServersDomain domain;

  @override
  ConsumerState<UserMediaServersView> createState() =>
      _UserMediaServersViewState();
}

class _UserMediaServersViewState extends ConsumerState<UserMediaServersView>
    with StateResourceScope<UserMediaServersView> {
  late final AppModel _appModel = ref.read(appProvider);
  late final DiscoveryHost _discovery = ref.read(discoveryHostProvider);

  @override
  void initState() {
    super.initState();
    listenTo(_appModel.prefsRepo, _onChanged);
    listenTo(_discovery, _onChanged);
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _openSettings() => openMediaServerSettings(context);

  @override
  Widget build(BuildContext context) {
    final List<MediaServerListRowData> rows = userMediaServerRows(
      context,
      widget.domain,
      kavita: _appModel.prefsRepo.kavitaServers,
      audiobookshelf: _appModel.prefsRepo.discoveryAudiobookshelfServers,
      jellyfin: _discovery.jellyfinBookServers.servers,
      apiFor: (AudiobookshelfServerConfig server) =>
          _appModel.discoveryHost.audiobookshelfApis.apiFor(server),
    );
    return MediaServerBodyInset(
      builder: (BuildContext context, double top) => rows.isEmpty
          // 页签只在有服务器时出现；最后一台刚被删、页签还没随之消失的那一帧
          // 也给出去设置的入口，不画空白。
          ? MediaServerListEmpty(top: top, onOpenSettings: _openSettings)
          : MediaServerGroupedList(
              rows: rows,
              top: top,
              onOpenSettings: _openSettings,
            ),
    );
  }
}
