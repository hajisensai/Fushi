# fushi_server parity gaps

Developer-facing list of what the headless server (`packages/fushi_server`) still does
not do compared with the app acting as host. Keep it short and current: when a gap closes,
delete its line in the same PR.

Library root kinds the server scans today: `book`, `video`, `manga`, `audiobook`, in the
order of the kind registry (`SourceLibraryKind` in `packages/fushi_core`). `kServerLibraryRootKinds`
(`packages/fushi_server/lib/src/config/server_config.dart`) and the WebUI kind picker
(`webUiLibraryKinds` in `admin/web_ui.dart`) both derive from that registry; yaml loading and the
admin API use the same list (guard: `packages/fushi_server/test/web_ui_library_kinds_test.dart`).

## Host hooks: app vs server

Both sides run the same engine host, `FushiSyncServer`
(`packages/fushi_engine/lib/sync/fushi_sync_server.dart`). The app builds its
`FushiHostAssembly` in `fushi/lib/src/sync/fushi_server_controller.dart` (from the
`AppHostServices` that `AppModel` supplies), the server in
`packages/fushi_server/lib/src/headless_host.dart`. Every hook is a required `HostSlot`: the
assembler has to say "provided", "not applicable" (with the reason) or "not yet wired" (with
what tracks it), so a new hook breaks both builds until each side decides. A slot that isn't
provided turns its endpoints into 404/501 and clears its `/api/capabilities` bit.

The tables below are **generated** from the real assemblies. Don't edit them by hand.
Slots that are not listed are provided.

- Server: `packages/fushi_server/test/host_assembly_parity_doc_test.dart` boots a headless host
  and compares its two tables byte for byte. Regenerate from `packages/fushi_server` with
  `FUSHI_UPDATE_PARITY_DOC=1 dart test test/host_assembly_parity_doc_test.dart`.
- App: `fushi/test/sync/app_host_assembly_parity_doc_test.dart` builds an `AppModel` and reads
  `syncServerController.hostSlots` and `appEngineHostBindings().slots`. Regenerate from `fushi`
  with
  `FUSHI_UPDATE_PARITY_DOC=1 flutter test test/sync/app_host_assembly_parity_doc_test.dart --no-pub`.
  The tables are the desktop ones (on Android `platformSystemProxyReader` is provided). The
  app's library service is built per start from the open database and isn't in the table; the
  app provides every one of its optional dependencies (`AppModel`'s `libraryFactory`).

### Server

Interconnect host (`FushiHostAssembly`; `library.*` rows are `LibraryHostModules`):

<!-- BEGIN GENERATED: server-interconnect-host-slots -->
| 槽位 | 状态 | 说明 |
|---|---|---|
| `library.deps.bookDiskCleanup` | 不适用 | 服务端的有声书按引用入库、没有 override 封面与 MediaSource 缓存：删书只删 DB 行 |
| `library.deps.dictionaryDeletedCleanup` | 不适用 | 服务端不跑词典自带脚本（没有弹窗沙箱与 dictStorage 桥），词典没有 DB 行与资源目录以外的附属数据 |
| `library.deps.onlineMangaReader` | 不适用 | 服务端没有在线漫画源运行时：只供已下载的章 |
| `library.deps.onlineLibraryParticipant` | 不适用 | 服务端自己没有在线书架：只当信箱，替各设备转存清单 |
| `gameStreamService` | 不适用 | 游戏串流要 Windows 桌面 app 与正在跑的游戏 |
| `videoRemoteService` | 不适用 | 遥控播放要有一块正在放视频的屏幕 |
| `onPairPinGenerated` | 不适用 | PIN 由引擎逐会话生成，经配对请求交给宿主（宿主不存共享单槽） |
| `pairedPeerTokensProvider` | 不适用 | 走带 peerId 的 pairedPeerCredentialsProvider |
| `srsSync2Joined` | 不适用 | 服务端没有「首次 v2 同步确认」这一步：端点 404，客户端按「不报告」处理 |
| `sourceShareHost` | 未接 | 服务端没有可共享的服务器来源（OPDS / AList / Kavita / Subsonic / 媒体服务器）与插件宿主：docs/specs/2026-11-16-interconnect-source-share.md |
| `pluginRelayHost` | 未接 | 服务端没有音乐插件管理器：docs/specs/2026-11-16-interconnect-source-share.md §5 |
| `aiRelayClientFactory` | 不适用 | 用引擎默认的 AiChatClient |
| `remoteDebug` | 不适用 | 无头服务端的日志走 stderr + 滚动文件与 admin API，不开限时调试窗 |
<!-- END GENERATED: server-interconnect-host-slots -->

Engine bindings (`EngineHostBindings`, installed once per isolate with `installEngine`; the
ffmpeg / ffprobe rows read "not applicable" only while `fushi_server.yaml` doesn't set a path):

<!-- BEGIN GENERATED: server-engine-host-bindings -->
| 槽位 | 状态 | 说明 |
|---|---|---|
| `videoMetadataProviderDisplayName` | 不适用 | 无头服务端不渲染来源 chip：用不翻译的品牌名 |
| `evictImageCacheForFile` | 不适用 | 无头进程没有图片缓存 |
| `releaseImageCacheBeforeDelete` | 不适用 | 无头进程没有图片缓存 |
| `ffmpegPlatformBackend` | 不适用 | 服务端没有进程内 ffmpeg：走系统 CLI |
| `ffmpegPathOverride` | 不适用 | 配置里没写 ffmpeg 路径：按 FUSHI_FFMPEG 与 PATH 解析 |
| `ffprobePathOverride` | 不适用 | 配置里没写 ffprobe 路径：按 FUSHI_FFMPEG 与 PATH 解析 |
| `ffmpegRemoteInputRoute` | 不适用 | 服务端没有在线视频源的本机中继：远端输入直连 |
| `platformSystemProxyReader` | 不适用 | 服务端只跑在桌面三平台，引擎自己有原生的系统代理读取 |
| `mangaAudioVolumeGate` | 不适用 | 服务端没有漫画有声的标注 / 生成 / 导入任务：没有人会占着一卷，就地更新时只按卷排队 |
<!-- END GENERATED: server-engine-host-bindings -->

Download runtime (`DownloadRuntimeAssembly`, the dependencies `ServerDownloadHost` hands to the
engine's `DownloadRuntime`; the app's assembly in `AppModel` provides every slot). The pipeline's
host capabilities are `VideoDownloadPipelineHooks` (also `@hostAssembly`, required by the pipeline
constructor), so a new pipeline hook breaks both assemblies and every test until it is spelled
out. Both hosts build the download pipeline and subscriptions only through `DownloadRuntime.start`
(`download_runtime_assembly_guard_test.dart`), and the backend choice (one placement rule,
`resolveTorrentBackendForPlacement`: an explicitly chosen backend that is unavailable is
unavailable, only `auto` falls back to qBittorrent) and construction come from
`torrent_backend_selection.dart` on both sides. Tracker subscription (auto-add trackers from a
public list) is on by default on both sides; the server switch is `torrent.tracker_subscription`
/ `torrent.tracker_subscription_url` (yaml, admin API, WebUI). The shared IP blocklist (listed peers
get no upload) works the same way: `torrent.upload_blocklist` / `torrent.upload_blocklist_url`. Preference switches the runtime reads
itself from the shared `preferences` table (skip extras, subscription auto-disable) are not
slots: they work the same on the server.

<!-- BEGIN GENERATED: server-download-runtime-slots -->
| 槽位 | 状态 | 说明 |
|---|---|---|
| `downloadOnlyCompleted` | 未接 | 有声书「只下载」完成后的转录后入库队列：服务端没有转录队列（server-parity-gaps.md「Download runtime」） |
| `updateFeed` | 不适用 | 更新提醒是 app 的通知 / 首页卡片；服务端没有界面可投递 |
| `discArtwork` | 未接 | 原盘盘面图写入走 app 的 MediaCoverService（server-parity-gaps.md「Download runtime」）；合集照常入库，回落刮削图 |
| `releaseAudio` | 未接 | 服务端没有音乐库（server-parity-gaps.md「Music libraries: deliberately deferred」） |
| `releaseCompanionsRelocated` | 未接 | 服务端没有音乐库（server-parity-gaps.md「Music libraries: deliberately deferred」） |
<!-- END GENERATED: server-download-runtime-slots -->

### App

Interconnect host (`app.*` rows are `AppHostServices`, the per-start service factories
`AppModel` supplies; `library.pdfBooks` / `library.deps.*` are the library service layer, read
from the same `LibraryHostDependencies` object `AppLibraryHost` hands to the library service, so
they show up here without opening a database; the rest are engine slots the controller itself
declares not applicable).
`pluginRelayHost` is decided at each start from whether this device can run plugins right
now, so it isn't an assembly-time gap and isn't listed:

<!-- BEGIN GENERATED: app-interconnect-host-slots -->
| 槽位 | 状态 | 说明 |
|---|---|---|
| `onPairPinGenerated` | 不适用 | PIN 由引擎逐会话生成，经配对请求交给宿主（宿主不存共享单槽） |
| `trustedProxiesProvider` | 不适用 | app 当主机没有「可信反代」配置项 |
| `pairedPeerTokensProvider` | 不适用 | 走带 peerId 的 pairedPeerCredentialsProvider |
| `aiRelayClientFactory` | 不适用 | 用引擎默认的 AiChatClient |
| `extensionPopupAppearance` | 不适用 | 浏览器扩展连 app 自己的扩展端口（FushiApiServer），主题 / 语言 / 弹窗尺寸在那里下发 |
<!-- END GENERATED: app-interconnect-host-slots -->

Engine bindings (`appEngineHostBindings` in `fushi/lib/src/engine_bindings.dart`):

<!-- BEGIN GENERATED: app-engine-host-bindings -->
| 槽位 | 状态 | 说明 |
|---|---|---|
| `ffmpegPathOverride` | 不适用 | app 没有 ffmpeg 路径配置项：按 FUSHI_FFMPEG、随包与 PATH 解析 |
| `ffprobePathOverride` | 不适用 | app 没有 ffprobe 路径配置项：按 FUSHI_FFMPEG、随包与 PATH 解析 |
| `platformSystemProxyReader` | 不适用 | 桌面三平台引擎自己有原生读取；iOS 没有读取通道 |
<!-- END GENERATED: app-engine-host-bindings -->

### Shape of the assembly classes

`library.deps.*` rows (and `library.pdfBooks`) are `LibraryHostDependencies`, the
assembly-time dependencies of `LocalLibraryHostService` that a host may leave out; the service's
module table lists exactly the same gaps (`local_library_host_assembly_guard_test.dart`). The library service is one module class per domain (dictionaries, books,
PDF import, manga, local audio, audiobooks, videos, video metadata, sync state, profile
transfer, live positions), each holding its own dependencies; a module whose dependency is
missing is not constructed, and `LibraryHostModules` lists which ones exist. Nothing throws
`UnsupportedError` at request time (`local_library_host_assembly_guard_test.dart`).

Every class marked `@hostAssembly` (`FushiSyncServer`, `FushiHostInternals`, `DownloadRuntimeAssembly`, `VideoDownloadPipelineHooks`,
`FushiHostAssembly`, `LibraryHostModules`, `LibraryHostDependencies`, `EngineHostBindings`,
`AppHostServices`, `AppLibraryHost`, `InterconnectHostRuntime`, the library modules) is checked
by shape by the fushi_lints rule `fushi_host_assembly_shape` (AST and resolved elements, so
`this.x` / `super.x` parameters and wrapped function types are seen): every constructor
parameter is required, non-nullable and has no default; no factory constructors, public
nullable fields, public setters or public writable fields. A class whose constructor takes a
`HostSlot` must carry the marker. `host_assembly_shape_guard_test.dart` pins which classes are
marked. "May be left out" is
spelled `HostSlot<T>` and nothing else. The `.partial` entry points that fill unlisted slots
with a marker live only in tests (`packages/fushi_engine/test/support/host_test_assembly.dart`,
`fushi/test/support/app_host_test_assembly.dart`).

The ring around the HTTP server (pairing persistence, credential source, P2P attach / detach,
TLS identity, pre-bind cleanup) is `InterconnectHostRuntime` in the engine, shared by the app
and the server; neither host keeps its own copy (`local_library_host_assembly_guard_test.dart`).
When the app swaps its database (profile switch, backup restore) the server keeps running.
Library generation is a first-class concept (`packages/fushi_engine/lib/sync/library_generation.dart`):
`LibraryHostContext` exposes the connection identity, and every piece of state derived from the
library that outlives a request (collections manifest body cache and its table subscriptions,
paired-credential snapshot, export package cache, disc-share tokens, media stream grants, the
token → device name cache) is built and retired by that identity, without waiting for a
notification. `library_generation_inventory_test.dart` lists every such field on the assembly
classes as connection-bound or library-independent. `databaseGenerationChanged()` now only
tells the host to reload its paired-device list.

Notes on hooks the server does provide:

- `srsRemoteStoreProvider`, `onClientWrite`, `onClientUpload` (remote review, host-side SRS
  sync, AnkiConnect and mining into review): wired in `server_srs.dart` (spec
  `docs/specs/2026-11-05-server-srs-design.md`), off until the admin picks which synced
  profiles to serve. See "SRS follow-ups" below.
- `leaderboardLinkHost`: owner devices are marked by an admin.
- `hostSelfUpdater` (`ServerSelfUpdater`): release bundles with `release.json` on Linux /
  Windows x64; dev builds answer `platform_unsupported`.

Host-side settings that the app keeps in `preferences` live in `fushi_server.yaml` on the
server when nothing on the server can write that preference. Example: the Chinese
Simplified/Traditional lookup toggle. The app reads the `lookup_chinese_script_variants`
preference; the server reads `lookup_chinese_script_variants` in the yaml
(`ServerConfig.lookupChineseScriptVariants`, off by default, editable in the WebUI). It only
applies to requests that don't send `zhScriptVariants` themselves (the browser extension and
older apps).

## Music libraries: deliberately deferred

Music was left out of the server's first library-kinds pass (2026-10-28) because of its
size; see the plan below. The server rejects `kind: music` on
purpose: yaml loading and `POST /api/admin/libraries` fail with a message that points
here, and admin purge (`LibraryScanner.purgeRoot`) throws for kinds the registry does not
host on the server. Do not "quick fix" this by letting music roots through. Without
the host routes below, a client cannot see a scanned music library at all.

Design (pending decisions): `docs/specs/2026-11-23-interconnect-music-library-design.md`. Size: L/XL.

1. Done (2026-12-31, #6013): the scanner stack lives in
   `packages/fushi_engine/lib/media/music/` (`music_library_scanner.dart`,
   `disc/music_disc_import.dart`, `metadata/music_scrape_service.dart` and what they need) and
   `packages/fushi_engine/lib/media/links/theme_song/`. The files left under
   `fushi/lib/src/media/music/` only inject the app parts: the `onMusicSourceScanned`
   callback, paths, the bundled AcoustID key and the UI language. The server must inject its
   own cover directory (`EnginePaths.musicCoversDirectory`) and key when it wires step 2.
2. Server scan: the server and the app share one scanner, the engine
   `packages/fushi_engine/lib/media/library_scan/source_library_scanner.dart` (E1). Music is
   a kind the engine hands to the host (`LibraryScanHost.delegatedScanner`). Once the music
   stack is in the engine, either scan music inside the engine or delegate from
   `ServerLibraryScanHost`. Then flip `SourceLibraryKind.music` to hosted on the server in the
   kind registry (`packages/fushi_core/lib/src/database/source_library_kind.dart`); its
   missing policy there is `softDelete`. `kServerLibraryRootKinds` and admin purge follow the
   registry. The guard `packages/fushi_server/test/library_scan_single_impl_guard_test.dart`
   goes red until the scan path is wired.
3. Native: build and bundle `native/fushi_music` in `.github/workflows/release-server.yml`
   and `build-multiplatform.yml`. Copy how `fushi_fsrs` is done: a Rust cache, a Linux
   x64 build, `bin/../lib/` lookup, and a hard failure when the build fails.
4. The big part is the host surface. This needs new interconnect routes
   `/api/library/music*` (tracks, albums, artists, ranged audio streaming, covers,
   lyrics), `Remote*` DTOs, a capability bit, wiring in `LocalLibraryHostService`, an
   app-side remote client and UI, and op-catalog descriptions for any new ctl routes.

## Interconnect audiobook updates

- The audiobook list carries an optional `contentRevision` (`audiobookContentState` in
  `packages/fushi_engine/lib/sync/audiobook_content_revision.dart`): a hash of the audio
  list, the alignment / subtitle paths and those files' size + mtime. It changes on any
  audio or subtitle change (rescan, app re-import, peer push) and not on a no-op rescan.
  No DB column; old clients ignore it, old hosts don't send it.
- The package endpoint's export cache is keyed on the same revision
  (`ExportPackageCache.obtain(version:)`): a normal download after a change gets the new
  package, without `?fresh=1` and without waiting for the 15-minute TTL. A download that
  is streaming the old package finishes it; its resume (old ETag) gets a clean `200` of
  the new package.
- The package manifest carries the same `contentRevision` (computed just before packing).
  After a full package download the app records that value, read from the package rather
  than from the cached list, in the device-local pref `interconnect_audiobook_revisions`.
  One shared entry point, `recordRemoteAudiobookPackageDownload` in
  `fushi/lib/src/sync/remote_audiobook_revision_store.dart`, is used by shelf downloads,
  the sync sweep's automatic audio pull and the sync compare page. When the list's value
  differs, the shelf card shows "Update on peer" and the dialog offers "Download update
  from peer". A subtitles-only refetch does not touch the record, so the flag stays until
  the user downloads the full package.
- The record is a pair (BUG-6376): the host's revision and this device's own revision
  (`audiobookContentState` on local paths) at the moment the two copies matched. It is
  written after a full package download and after each package the sync sweep pushes. The
  host recomputes the revision on its own paths, so it returns it on the `PUT` reply
  (header `X-Fushi-Content-Revision`); for an old host without the header the sweep reads
  the list once for that book. For an EPUB audiobook both sides have, the interconnect
  sweep ("Upload audiobook files" on) asks `decideRemoteAudiobookUpdate`
  (`fushi/lib/src/sync/remote_audiobook_revision.dart`): only this device changed → push,
  only the host changed → pull, both changed → conflict. Old hosts that send no revision
  are not judged. Standalone subtitle books stay manual (shelf flag), as before. The cloud
  channel still uploads an audiobook package only when the book folder has none.
- The record is kept per host: one book can have one pair for each paired host
  (`RemoteAudiobookRevisionTable`; the value of a key is one record, or a list when there are
  several hosts). Syncing with one host never touches another host's pair.
- The list also carries an optional `contentFingerprint`
  (`packages/fushi_engine/lib/sync/audiobook_content_fingerprint.dart`): per audio file its
  extension and byte size (`lossless` for AIFF / FLAC, which the receiver may convert), its
  cues, and the alignment, subtitle and token file sizes. No paths or mtimes, so two devices
  holding the same content compute the same value. It is used only where the revisions cannot
  decide: with no aligned pair, with a pre-BUG-6376 record, and when both sides changed. Same
  fingerprint → record the pair. Different → conflict; the side with more chapters does not
  win automatically. No fingerprint to compare (old host) → nothing is done or recorded.
- A conflict is stored in the same record (`conflictRevision`, the host revision at the
  time). The sweep reports it once, and the shelf menu offers "Keep this device's
  version" next to "Download update". The first marks the record (`keepLocal`) and runs an
  interconnect sync, which then pushes. A later host change voids the choice.
- An audiobook loaded in the player is never replaced in the background, on either side. The
  check is in the only install point, `SyncAssetPackageService` (`SyncAudiobookPlayback`,
  registered by the app's audiobook session): when the install starts, and again inside the
  database transaction that switches versions. A host refuses such a `PUT` with `423` and marks
  the book `inUse` in its list; the client treats both as "later", not as an error, and the
  next round decides again. A user-started update (shelf, sync compare page) stops playback
  once the new files are ready, just before the switch.
- Updates send only the files the other side does not have (capability
  `liveLibrary.audiobookPartialPackage`, wire types in
  `packages/fushi_engine/lib/sync/audiobook_partial_package.dart`). A partial package is the
  same zip with a `reuse` section naming the missing files by SHA-256 and size. Endpoints under
  `/api/library/audiobooks/<key>/`: `POST resource-check` (before a push), `POST
  partial-package` and `GET partial-package/<id>` (download). A partial push uses the normal
  `PUT`; `424` means the host lost a file it had, and the client sends the full package. The
  server gets this from the shared engine host, with nothing extra to wire. Without the
  capability, full packages are sent as before. Design:
  [spec](../specs/2026-12-29-audiobook-partial-sync-design.md).
- A push or pull says which version it means to replace (`X-Fushi-Expected-Revision`, `none` =
  the book is absent; `AudiobookExpectedContent`). If the copy changed after the decision, the
  install is refused (`412`) and nothing is lost. Old clients send no header and are not
  checked.
- Installing a package is one switch: the files are unpacked into a new
  `<book folder>/rev-*/` folder, checked, and only then one transaction points the rows and
  cues at them. Any failure before that leaves the old version complete. The previous version's
  files inside the book folder, and folders left by a killed install, go to the managed-file
  reclaimer afterwards (`_discardSupersededFiles` in `sync_asset_package_service.dart`).

## App operations: server side

Every app-facing operation declared once as an `OpSpec` (`kDeclaredOpSpecs` in
`packages/fushi_cli/lib/src/ops/declared_op_specs.dart`; ids without a `server.` / `interconnect.`
prefix) has to say what the server does with it, in the same three states as the host hooks:
bound (with the server op id), not applicable (with the reason) or not yet wired (with what the
server has today). The ledger is `serverOpParity` in
`packages/fushi_server/lib/src/admin/server_op_parity.dart`; a new app operation turns
`packages/fushi_server/test/server_op_parity_test.dart` red until it is listed there. The same test
checks that every "bound" id is really in the server's op catalog, that no "not yet wired" one
quietly got a `server.<id>` binding, and compares the table below byte for byte (regenerate from
`packages/fushi_server` with `FUSHI_UPDATE_PARITY_DOC=1 dart test test/server_op_parity_test.dart`).
Bound operations are not listed. Legacy hand-written app routes (`CtlRoute` +
`op_descriptions_<domain>.dart`) are not covered until they move to `OpSpec`.

Dictionary browse (`server.dictionary.headwords.search` / `server.dictionary.article.get`) runs the
same engine code as the app (`packages/fushi_engine/lib/dictionary/dictionary_browse_ops.dart`).
Both hosts apply the active profile’s hidden key prefixes to searches. Exact article reads retain D17 semantics. A missing article index returns 409 (headword_index_not_ready). Server startup
runs the same dictionary backfills as the app (`dictionary_startup_backfill.dart`); building
missing `headwords.index` files follows the shared `kDictBrowseFeatureEnabled` switch (on).

<!-- BEGIN GENERATED: server-app-op-parity -->
| 操作 | 状态 | 说明 |
|---|---|---|
| `downloads.job.targets` | 不适用 | 服务端只往自己那一个托管库下载，没有「执行设备 / 目标」可选（服务端挂载面不声明 targets） |
| `anki.note.find` | 未接 | 服务端没有操作已有 Anki 卡片的能力；浏览器扩展与互联设备经制卡接口把卡写进服务端的复习库 |
| `anki.note.update` | 未接 | 服务端没有操作已有 Anki 卡片的能力；浏览器扩展与互联设备经制卡接口把卡写进服务端的复习库 |
| `anki.note.delete` | 未接 | 服务端没有操作已有 Anki 卡片的能力；浏览器扩展与互联设备经制卡接口把卡写进服务端的复习库 |
| `anki.mine` | 未接 | 服务端没有操作已有 Anki 卡片的能力；浏览器扩展与互联设备经制卡接口把卡写进服务端的复习库 |
| `downloads.job.relocate` | 未接 | 服务端跑同一条引擎下载管线（有 `relocateJob` / `importWhileDownloading`），没有操作绑定 |
| `downloads.job.import-early` | 未接 | 服务端跑同一条引擎下载管线（有 `relocateJob` / `importWhileDownloading`），没有操作绑定 |
| `game.ocr.pause` | 不适用 | 要桌面 app 里正在跑的游戏 OCR 截取会话；服务端的游戏串流不适用 |
| `leaderboard.status` | 未接 | 服务端只有离线 CLI `fushi_server leaderboard status\|import`，没有 admin 端点 / 操作 |
| `leaderboard.recovery-import` | 未接 | 服务端只有离线 CLI `fushi_server leaderboard status\|import`，没有 admin 端点 / 操作 |
| `library.video.archive` | 未接 | 视频归档与取消归档目前仅绑定应用端，服务端尚未接入原件与归档状态校验。 |
| `library.video.unarchive` | 未接 | 视频归档与取消归档目前仅绑定应用端，服务端尚未接入原件与归档状态校验。 |
| `music.lyrics.theme.get` | 不适用 | 全屏歌词动画与每首主题的存储只在 app 里（设备本地），服务端没有这个画面 |
| `music.lyrics.theme.set` | 不适用 | 全屏歌词动画与每首主题的存储只在 app 里（设备本地），服务端没有这个画面 |
| `music.playlist.sort` | 未接 | 服务端没有音乐库的 admin 操作；歌单次序照库里存的 `music_playlists.sort_order` 与偏好对外列 |
| `music.playlist.tracks` | 未接 | 服务端没有音乐库的 admin 操作；互联客户端可以经音乐库接口改主机上的歌单（`EngineMusicLibraryHost`） |
| `music.playlist.create` | 未接 | 服务端没有音乐库的 admin 操作；互联客户端可以经音乐库接口改主机上的歌单（`EngineMusicLibraryHost`） |
| `music.playlist.rename` | 未接 | 服务端没有音乐库的 admin 操作；互联客户端可以经音乐库接口改主机上的歌单（`EngineMusicLibraryHost`） |
| `music.playlist.delete` | 未接 | 服务端没有音乐库的 admin 操作；互联客户端可以经音乐库接口改主机上的歌单（`EngineMusicLibraryHost`） |
| `music.playlist.add-tracks` | 未接 | 服务端没有音乐库的 admin 操作；互联客户端可以经音乐库接口改主机上的歌单（`EngineMusicLibraryHost`） |
| `music.playlist.remove-tracks` | 未接 | 服务端没有音乐库的 admin 操作；互联客户端可以经音乐库接口改主机上的歌单（`EngineMusicLibraryHost`） |
| `music.playlist.order-tracks` | 未接 | 服务端没有音乐库的 admin 操作；互联客户端可以经音乐库接口改主机上的歌单（`EngineMusicLibraryHost`） |
| `music.playlist.import` | 未接 | 服务端没有音乐库的 admin 操作；互联客户端可以经音乐库接口改主机上的歌单（`EngineMusicLibraryHost`） |
| `music.lyrics.search` | 未接 | 服务端没有音乐库的 admin 操作，也没有在线歌词来源；互联客户端选定的歌词经音乐库接口写回主机 |
| `music.lyrics.apply` | 未接 | 服务端没有音乐库的 admin 操作，也没有在线歌词来源；互联客户端选定的歌词经音乐库接口写回主机 |
| `music.visualizer.assets` | 未接 | 服务端没有歌词动画界面；素材是显示它的那台设备的本地数据，不进备份 / 同步 |
| `music.visualizer.import` | 未接 | 服务端没有歌词动画界面；素材是显示它的那台设备的本地数据，不进备份 / 同步 |
| `profile.combo.show` | 未接 | 引擎有通用的组合结构（`packages/fushi_engine/lib/profile/combo/`），具体设置节点登记只在 app；服务端没有配置方案组合 |
| `profile.combo.split` | 未接 | 引擎有通用的组合结构（`packages/fushi_engine/lib/profile/combo/`），具体设置节点登记只在 app；服务端没有配置方案组合 |
| `profile.combo.restore` | 未接 | 引擎有通用的组合结构（`packages/fushi_engine/lib/profile/combo/`），具体设置节点登记只在 app；服务端没有配置方案组合 |
| `profile.work-combo.show` | 未接 | 引擎有通用的组合结构（`packages/fushi_engine/lib/profile/combo/`），具体设置节点登记只在 app；服务端没有配置方案组合 |
| `profile.work-combo.split` | 未接 | 引擎有通用的组合结构（`packages/fushi_engine/lib/profile/combo/`），具体设置节点登记只在 app；服务端没有配置方案组合 |
| `profile.work-combo.restore` | 未接 | 引擎有通用的组合结构（`packages/fushi_engine/lib/profile/combo/`），具体设置节点登记只在 app；服务端没有配置方案组合 |
| `srs.model.layout` | 未接 | 可视化布局的编译与校验在 app（`fushi/lib/src/srs/srs_visual_template.dart`），还没搬进引擎；服务端可用 `server.srs.model.templates.*` 读写 HTML 模板 |
| `srs.model.layout.update` | 未接 | 可视化布局的编译与校验在 app（`fushi/lib/src/srs/srs_visual_template.dart`），还没搬进引擎；服务端可用 `server.srs.model.templates.*` 读写 HTML 模板 |
| `debug.remote.status` | 不适用 | 服务端不提供远程调试窗口（`remoteDebug` 槽位不适用，日志走 stderr / 滚动文件与 `server.admin.logs`） |
| `debug.remote.open` | 不适用 | 服务端不提供远程调试窗口（`remoteDebug` 槽位不适用，日志走 stderr / 滚动文件与 `server.admin.logs`） |
| `debug.remote.close` | 不适用 | 服务端不提供远程调试窗口（`remoteDebug` 槽位不适用，日志走 stderr / 滚动文件与 `server.admin.logs`） |
| `debug.remote.host-status` | 不适用 | 这是 app 作为客户端读所连主机的调试信息；服务端不当客户端 |
| `debug.remote.host-logs` | 不适用 | 这是 app 作为客户端读所连主机的调试信息；服务端不当客户端 |
| `debug.remote.peers` | 不适用 | 服务端不提供远程调试窗口（`remoteDebug` 槽位不适用，日志走 stderr / 滚动文件与 `server.admin.logs`） |
| `debug.remote.peer-logs` | 不适用 | 服务端不提供远程调试窗口（`remoteDebug` 槽位不适用，日志走 stderr / 滚动文件与 `server.admin.logs`） |
| `peer.book.list` | 不适用 | 服务端是主机，不连别的互联主机、也不读云备份书库，没有可下载的远端书来源 |
| `peer.book.download` | 不适用 | 服务端是主机，不连别的互联主机、也不读云备份书库，没有可下载的远端书来源 |
| `tts.studio.voices` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.book` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.status` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.unvoiced` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.render` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cancel` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.retry` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.manga.annotation.input` | 未接 | 服务端没有漫画有声的演出稿与标注（在 app 侧，与 TTS 制作同属「Audiobook studio」） |
| `tts.manga.annotation.submit` | 未接 | 服务端没有漫画有声的演出稿与标注（在 app 侧，与 TTS 制作同属「Audiobook studio」） |
| `library.ocr.blocks.get` | 未接 | 服务端识别漫画并写 `manga.json`，但没有逐块读取 / 修订识别文字的操作 |
| `library.ocr.blocks.set` | 未接 | 服务端识别漫画并写 `manga.json`，但没有逐块读取 / 修订识别文字的操作 |
| `tts.studio.cast` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.lines` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.annotate` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.annotate-cancel` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.voice.set` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.line.set` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.lines.set` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.cues` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.cues.set` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.illustrations` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.avatar.set` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.avatar.remove` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.avatar.mood.set` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.studio.cast.avatar.mood.remove` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.voice-pack.list` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.voice-pack.add` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.voice-pack.update` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `tts.voice-pack.delete` | 未接 | 服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」） |
| `audiobook.export.m4b` | 未接 | 有声书导出的实现在 app 侧（M4B 封装、片段画面走 app 的离屏网页渲染），服务端没有实现 |
| `audiobook.export.srt` | 未接 | 有声书导出的实现在 app 侧（M4B 封装、片段画面走 app 的离屏网页渲染），服务端没有实现 |
| `audiobook.export.transcript` | 未接 | 有声书导出的实现在 app 侧（M4B 封装、片段画面走 app 的离屏网页渲染），服务端没有实现 |
| `audiobook.cues` | 未接 | 有声书导出的实现在 app 侧（M4B 封装、片段画面走 app 的离屏网页渲染），服务端没有实现 |
| `audiobook.export.clip` | 未接 | 有声书导出的实现在 app 侧（M4B 封装、片段画面走 app 的离屏网页渲染），服务端没有实现 |
| `tts.manga.export.clip` | 未接 | 有声书导出的实现在 app 侧（M4B 封装、片段画面走 app 的离屏网页渲染），服务端没有实现 |
| `audiobook.package.export` | 未接 | 有声书包的打包 / 导入在 app 侧（选角、系列与头像的存取都在 app），服务端没有实现 |
| `audiobook.package.plan` | 未接 | 有声书包的打包 / 导入在 app 侧（选角、系列与头像的存取都在 app），服务端没有实现 |
| `audiobook.package.import` | 未接 | 有声书包的打包 / 导入在 app 侧（选角、系列与头像的存取都在 app），服务端没有实现 |
| `audiobook.package.task` | 未接 | 有声书包的打包 / 导入在 app 侧（选角、系列与头像的存取都在 app），服务端没有实现 |
| `audiobook.package.cancel` | 未接 | 有声书包的打包 / 导入在 app 侧（选角、系列与头像的存取都在 app），服务端没有实现 |
| `url.probe` | 未接 | 服务端没有网址导入（下载只收 magnet / .torrent） |
| `url.import` | 未接 | 服务端没有网址导入（下载只收 magnet / .torrent） |
| `online.discovery.stream` | 未接 | 服务端没有 Jellyfin 书籍库的发现源 |
| `video.discovery.search` | 未接 | 服务端有引擎的发现服务（`fushi_server discover search`、`/api/assistant` 的获取会话），没有操作 |
| `video.discovery.resources` | 未接 | 服务端有引擎的发现服务（`fushi_server discover search`、`/api/assistant` 的获取会话），没有操作 |
| `video.discovery.acquire` | 未接 | 服务端有引擎的发现服务（`fushi_server discover search`、`/api/assistant` 的获取会话），没有操作 |
| `video.iptv.import` | 未接 | 频道列表导入（建合集、补台标）在 app 侧，服务端没有实现 |
| `video.cover.frame` | 未接 | 取帧封面走 app 的 ffmpeg 与封面落盘，服务端没有实现 |
| `video.subtitle.choice.get` | 不适用 | 服务端没有能问用户的窗口，也没有会自行识别字幕的操作要拦 |
| `video.subtitle.choice.ask` | 不适用 | 服务端没有能问用户的窗口，也没有会自行识别字幕的操作要拦 |
| `video.subtitle.choice.skip-search` | 不适用 | 服务端没有能问用户的窗口，也没有会自行识别字幕的操作要拦 |
| `video.subtitle.check` | 未接 | 比对声音的实现在 app 侧，服务端没有核对操作 |
| `video.subtitle.transcript.get` | 未接 | 服务端只有 `fushi_server subgen` 命令与互联任务会生成字幕稿（同一条引擎管线），没有读写字幕稿的操作 |
| `video.subtitle.transcript.set` | 未接 | 服务端只有 `fushi_server subgen` 命令与互联任务会生成字幕稿（同一条引擎管线），没有读写字幕稿的操作 |
| `web.feeds.status` | 不适用 | 服务端没有内置浏览器与「网站订阅」页；RSS 聚合服务账号存在 app 本机 |
| `web.feeds.sync` | 不适用 | 服务端没有内置浏览器与「网站订阅」页；RSS 聚合服务账号存在 app 本机 |
| `web.feeds.articles` | 不适用 | 服务端没有内置浏览器与「网站订阅」页；RSS 聚合服务账号存在 app 本机 |
| `web.feeds.mark` | 不适用 | 服务端没有内置浏览器与「网站订阅」页；RSS 聚合服务账号存在 app 本机 |
| `web.feeds.sign-in` | 不适用 | 服务端没有内置浏览器与「网站订阅」页；RSS 聚合服务账号存在 app 本机 |
| `web.feeds.sign-out` | 不适用 | 服务端没有内置浏览器与「网站订阅」页；RSS 聚合服务账号存在 app 本机 |
| `web.search` | 未接 | 服务端有引擎的 WebSearchClient 与 yaml `ai.web_search`，只给 subgen 用，没有操作 |
| `web.read` | 未接 | 服务端有引擎的 WebSearchClient 与 yaml `ai.web_search`，只给 subgen 用，没有操作 |
| `backup.restore-point.list` | 不适用 | 服务端自己的整机备份 / 设备备份走 admin 端点（`server.admin.backup.*` / `server.admin.device-backup.*`），包里有配置与凭据，按设计不进操作目录（admin_ops.dart 库注释） |
| `backup.received.list` | 不适用 | 服务端自己的整机备份 / 设备备份走 admin 端点（`server.admin.backup.*` / `server.admin.device-backup.*`），包里有配置与凭据，按设计不进操作目录（admin_ops.dart 库注释） |
| `backup.received.delete` | 不适用 | 服务端自己的整机备份 / 设备备份走 admin 端点（`server.admin.backup.*` / `server.admin.device-backup.*`），包里有配置与凭据，按设计不进操作目录（admin_ops.dart 库注释） |
| `backup.received.export` | 不适用 | 服务端自己的整机备份 / 设备备份走 admin 端点（`server.admin.backup.*` / `server.admin.device-backup.*`），包里有配置与凭据，按设计不进操作目录（admin_ops.dart 库注释） |
| `backup.auto.status` | 不适用 | 服务端自己的整机备份 / 设备备份走 admin 端点（`server.admin.backup.*` / `server.admin.device-backup.*`），包里有配置与凭据，按设计不进操作目录（admin_ops.dart 库注释） |
| `backup.auto.run` | 不适用 | 服务端自己的整机备份 / 设备备份走 admin 端点（`server.admin.backup.*` / `server.admin.device-backup.*`），包里有配置与凭据，按设计不进操作目录（admin_ops.dart 库注释） |
| `backup.restore-point.restore` | 不适用 | 服务端只能停机后用离线 CLI `fushi_server backup restore <file> --yes` 还原，admin API 按设计没有还原 |
<!-- END GENERATED: server-app-op-parity -->

## Other known gaps

- **Browser extension popup appearance** (BUG-5905): the server fills the
  `extensionPopupAppearance` slot with `PrefExtensionPopupAppearance`
  (`packages/fushi_engine/lib/sync/extension_popup_appearance.dart`): lookup responses carry
  `theme` (popup box size, zoom, columns, card radius, theme identity) and `appLocale`,
  `/api/extension/status` carries `locale`, and `POST /api/extension/popup-size` persists into the
  app's pref keys. The server has no Flutter `ColorScheme`, so `theme` carries only the theme
  identity (seed / variant / pure black) and the extension derives the Material colors with the
  same algorithm as the app (`tools/browser-extension/theme.js` `hostSpecPopupVars`). Still
  different from the app: the theme is always the app's out-of-box one (the server has no theme
  setting), and the popup display prefs (`--fushi-dedup-pitch`, auto-expand rows, per-dictionary
  collapse, swipe-to-close, wheel speed, instant scroll) are not sent, so the extension uses its
  own defaults for them. The same slot also carries `hostKind: "server"` in
  `/api/extension/status` (the app omits it); the extension picks its connection help and error
  texts by it.

- **Browser extension connected straight to the server**: the WebUI (Pairing → Connect browser
  extension) and `fushi_server ctl pairing extensions` issue a named, revocable token per browser.
  - Rows and token derivation: `packages/fushi_engine/lib/sync/interconnect_extension_tokens.dart`
    (the paired-peer row holds a row secret, not the token). Row kinds:
    `interconnect_peer_kind.dart`. Admin endpoints:
    `packages/fushi_server/lib/src/admin/admin_extension_tokens.dart`.
  - Scope: `kBrowserExtensionEndpoints` in
    `packages/fushi_engine/lib/sync/interconnect_credential_scope.dart`, kept equal to the paths in
    the extension source by `browser_extension_endpoints_guard_test.dart`. Everything else answers
    403 `credential_scope`.
  - Endpoints in that set the server does not implement (404 `not_available` with an extension
    token): `/api/anki/open` and `/api/srs/open` (nothing to open on a headless host),
    `/api/extension/favorite`, `/api/extension/video-favorite`, `/api/extension/fonts` (with
    `/dictionary`, `/download`, `/file`), `/api/extension/popup-settings` (the app's own popup
    settings; the panel only opens when the app says so), `/api/extension/profiles`, `/api/extension/site-cookies`,
    `/api/extension/study`, `/api/ocr/image`, `/api/srs/term-status`,
    `/api/srs/term-status-batch`, `/api/subtitle/align|fetch|parse|search`,
    `/api/youtube/captions`.
  - Cards with a screenshot, animation or sentence audio are refused with `errorCode:
    immersion_unsupported` (the media pipeline is app-only).

- **Storage usage**: the server answers `GET /api/admin/storage/usage` (op
  `server.storage.usage`) with the same scanner, usage snapshot service and wire shape as the
  app (`packages/fushi_engine/lib/storage/`, host wiring in
  `packages/fushi_server/lib/src/server_storage_usage.dart`). What the server does not have:
  per-entry listing and deletion (the app's `storage.cli.entries` and the Storage page) — the
  server has no owners with a delete chain, so the route is read-only totals; no
  `fushi_server ctl` subcommand for it yet (use the admin route or the op); entries placed
  directly in the data directory that are not a registered area (the config file, anything an
  admin drops there) are not counted — only registered `hostData` areas are.

- **SRS follow-ups**:
  - Review content (decks, card order settings of a deck, note search, one note, stats, the Conflict Center, duplicate
    merge, batch note edits) is reachable on the server through the same engine routes the
    app's `fushi_cli srs …` uses (`packages/fushi_engine/lib/srs/srs_ctl_routes.dart` /
    `srs_ctl_ops.dart`): admin endpoints under `/api/admin/srs/…` (`admin_srs_ctl.dart`),
    `fushi_server ctl srs decks|notes|note|stats|conflicts|…` (shared declarations in
    `packages/fushi_cli/lib/src/commands/srs_commands.dart`) and
    the op catalog as `server.srs.decks.list` etc. (app id with a `server.` prefix, undo
    included; the held-deletion "keep" is irreversible and needs the user's confirmation).
    Every one takes `profile` (uid of a served profile); it may be left out only while exactly
    one profile is ready, otherwise 409 `profile_required`. A note id that belongs to another
    profile is refused as 404 (the store's by-id access is not profile scoped, BUG-4480; the
    app's single-library host does not have this check yet). Known limits: route error messages
    are the app's Chinese ones in both server languages; writes made through `ctl` are not
    recorded for undo (admin only, use `--dry-run` first).
  - Profiles whose sync location is end-to-end encrypted are not served in v1. Serving them
    would need the passphrase on the server.
  - Profile info file (`profile.json`): after each successful round the server publishes its own
    file under `v4/devices/<its gen4 device>/` (`ServerSrsProfile._publishInfo`, same writer as the
    app's `SrsProfileLinker.publish`), and hands its device name (`device_name` in the yaml) to the
    kernel as the model through `publishDeviceInfo`. The note count comes from the kernel
    (`userNoteCount`). The name is, in order: the admin's name for that profile (yaml
    `srs.profile_names`, `PUT /api/admin/srs {profileNames | profileNamesPatch}`, WebUI Review page, `ctl srs config`),
    else a name another device reports in that directory (if several devices report different
    names: the one whose info file is newest, ties broken by the smallest writer id —
    `serverSrsPickReportedName`; never the directory listing order, which is hash order on
    Linux / macOS), else the name the server itself
    published last (so the name survives after the naming device leaves). Names reported by other
    devices come from the sync location (untrusted) and go through the same check as admin names
    (`serverSrsProfileNameOk`: at most 100 characters, no control characters); a name that fails it
    is skipped. Each round reads only the directory the profile is bound to
    (`srsListRemoteProfiles(onlyDirs:)`), not the whole sync root. The server does not
    publish `mergingInto` (it never merges profiles) and does not write join hints. It also never
    rebinds a profile at run time (it issues no `collection_adopt` / `collection_join` /
    `collection_salts_add` and has no `.fushisrs` / SRS backup import), so it has no old directory
    whose `profile.json` would need removing the way the app's `srsRemoveOwnProfileFolder` does; if a
    rebinding path is ever added to the server, that cleanup has to come with it.
  - AnkiConnect `getProfiles` reports one profile per key.
  - Device trust (srs.db v29, BUG-4306, `native/fushi_fsrs/src/store/sync2/trust.rs`) is
    confirmed on the server itself: a device that first syncs after the server's copy of a
    profile already has data stays "pending" there, its deletions and permanent removals held
    until the admin trusts it. Entries: `GET /api/admin/srs/devices`,
    `POST /api/admin/srs/devices/trust`, the WebUI Review page ("Devices waiting for
    confirmation"), `fushi_server ctl srs devices|trust|reject`. The logic is the engine's
    `srs_devices.dart` (`srsUntrustedDevices` / `srsSetDeviceTrust`), shared with the app's
    Conflict Center. Trusting a device in the app still does not reach the server's srs.db
    (trust is local per replica, by design).
  - RWKV scheduling runs on the server since 2026-11-11 (spec addendum), through the same
    `srsAttachRwkv` as the app. The model size (six-layer Tiny sm130io, the default / Small sm113) is chosen in the WebUI
    ("RWKV model"), `PUT /api/admin/srs {rwkvModel}` or the undoable `server.srs.rwkv-model.set`
    op; it writes the device file `<support>/srs_rwkv/model_size` and swaps the open profiles'
    RWKV services on the spot (every config reconcile re-reads the file, so hand edits apply
    too). The WebUI profile table shows each profile's `rwkv` / `rwkvError`. Still open: no
    setting for the native thread count (it uses all cores, like the app).
  - The FSRS optimizer is not run on the server yet (spec §4.6). `SrsOptimizationScheduler`
    already lives in the engine; the server's collections pick up parameters optimized on
    other devices through the normal sync.
  - Old-version retained copy (D32): the WebUI Review page shows it while the sealed copy is there
    (size, due date or "kept until deleted", the auto-delete error) with a "Delete retained copy"
    button behind a danger confirmation; `fushi_server ctl srs retained [status]` /
    `ctl srs retained delete --yes`. Both use the engine routes `GET /api/admin/srs/retained` and
    `POST …/retained/delete {confirm: true}` (`server.srs.retained.*` in the op catalog). There is no
    op for naming a profile (`profileNames` is admin config only).
  - Mixed versions (plan §6.3): server upgraded first, client upgraded first and server never
    upgraded are covered end to end with the real kernel (`server_srs_generation_e2e_test.dart`,
    `fushi/test/srs/srs_generation_old_server_e2e_test.dart`): the location fence stops the old
    side (and is written back when an old server removes it), remote review is refused with an
    explicit "upgrade" error in both directions, cards made on an old paired client still land in
    the server's new library, and no local card is lost. Mining from a new client to an old server
    is covered for the server without an Anki helper (its only landing, the review profile, is in
    "needs upgrade", so the old server answers `/api/mine/forward` with 404 `Mining off`): the client
    reports "reachable but did not accept the card (it answered 404 / 405)" and says it cannot tell
    why — the client only sees the status, which a host with no writable landing and a host without
    the endpoint both return (`AnkiErrorCode.pairedDeviceMiningUnavailable`) and, with "queue undelivered cards" on, the card
    goes to the pending queue. An old server that has the Anki helper still lands such cards in its
    own Anki (its target resolver falls back from review to Anki); that path does not depend on the
    library generation and is not tested here. "Old server" means the protocol-3 baseline (develop
    `6dd38cb92d`); v3.3.0's server had no review library at all. A whole-server backup (`server_backup`) is refused while a
    generation migration runs (`admin_backups_srs_migration_test.dart`). "One profile of several
    fails its comparison → nothing is committed" is the kernel's (`migrate_tests.rs`,
    `one_failing_profile_of_two_keeps_the_whole_file_uncommitted`); the server runs the same
    migration command.
  - The server op catalog (`admin_ops.dart`) describes `server.srs.status`, `.profiles`,
    `.devices` (read only), `.sync` (irreversible, user confirms), `.mining-target.set`, `.mining-deck.set`,
    `.rollover-hour.set` and `.rwkv-model.set` (undoable). Left out on purpose: the AnkiConnect settings (keys are
    credentials, bind / port are listen settings; the status the AI sees is cut down to
    enabled / listening / last error), and choosing which profiles are served or the default
    one (spec §9: an owner decision, not something a paired device's AI session changes), and
    trusting / rejecting a sync device (a security boundary, like pairing).
- **Jellyfin / Emby / Plex as library sources**: the `MediaServerBrowser` implementations
  live in `fushi/lib/src/sync/`, not in the engine. The server only has read-only Plex
  browsing (`media-server plex`). It cannot register a media server as a library source.
- **Scraping for books, manga and music**: none. Only video scraping runs on the server
  (`video_scrape_host.dart`).
- **PDF**: the PDF engine lives in `packages/fushi_engine/lib/pdf/` (pdfrx_engine); the
  server provides the `pdfium` engine binding (`initServerPdfium` pins the bundled
  `lib/<pdfium>`), so PDF books from downloads / `import auto`, PDF books pushed over
  interconnect (`liveLibrary.pdfBooks`) and PDF audiobook text sections work the same as in the
  app. Manga library roots still skip `.pdf` (the source scanner's own rule).
- **Subtitles (what is still app-only)**: downloads source subtitles and
  `POST /api/library/videos/<id>/subtitle/backfill` works on the server (one provider
  assembly in `packages/fushi_server/lib/src/server_subtitle_providers.dart`; the backfill
  wiring in `packages/fushi_server/lib/src/server_subtitle_backfill.dart`; the backfill
  service lives in `packages/fushi_engine/lib/media/video/subtitle/`). Done on the server
  (2026-11-05, same engine code as the app): backfill after a scrape (`onWorkScraped` on
  the shared coordinator, limited to downloaded files like the app), the periodic retry of
  downloads that finished without a subtitle (`download_subtitle_retry.dart`, now in the
  engine), AI reordering of candidates (the `ai:` provider is also assigned to
  `AiFeature.videoSearch`), and the app's Jimaku provider (search by AniList / TMDB id,
  now `packages/fushi_engine/lib/media/video/jimaku_subtitle_provider.dart`). Provider keys
  and switches are set in the WebUI / `PUT /api/admin/settings` (`subtitleProviders`) /
  `ctl settings subtitle-key|subtitle-source`, and the download pipeline and backfill read
  them (and the subtitle languages) on each use, so no restart is needed. Still missing:
  - AJATT (`fushi/lib/src/media/video/subtitle/ajatt_*`) is app-only.
- **Audiobooks with audio only (no subtitle)**: these are not imported, either from an
  `audiobook` library root (counted as `audiobooksNeedSubtitle` in the scan summary) or
  from a download (`buildServerDiscoveryImporters` in `discovery_import_host.dart` blocks
  `TranscribeAudiobookPlan` with `audiobookMissingSubtitle`). The server does have an ASR
  runner (`AsrHostJobRunner`, `kind=asr`), but it serves client-submitted jobs: it takes
  uploaded or `videoId` input, writes `transcript.srt` into the job dir, and the client
  pulls the result. Using it here is not a small change. It would need all of the
  following:
  - a transcription language (download plans and library roots don't carry one), so a
    new config key;
  - a check that the model is ready (models are pulled explicitly with
    `fushi_server models pull`);
  - a durable queue that survives restarts, because a transcription takes hours and
    can't run inline in the download pipeline or the scan;
  - a completion hook into `importTranscribedAudiobook`;
  - task states that let a download report "waiting for transcription" instead of
    "needs attention".

  Until that exists, run `fushi_server transcribe`, then either use
  `audiobook align --srt …` or drop the `.srt` next to the audio and rescan.
- **Book and audiobook roots pair audiobooks with the shelf rules**: both hosts scan
  through the engine (`source_library_scanner.dart`), so a `kind=book` root pairs a book
  with audio in a same-name subfolder, by volume number, with the only book in a folder,
  or by EPUB `dc:title` (`book_audiobook_pairing.dart`, R2–R5), the same as the app. An
  `audiobook` root runs R2–R4 for an EPUB that is not inside a book folder
  (`planAudiobookFolders`); it skips R5, because an audiobook root does not import EPUBs
  that are not paired. The server still never queues transcription for a book whose
  audio has no subtitle (same reason as the item above).
- **Audiobook roots (limits of the first version)**: audio is imported by reference
  (`copyAudio: false`). It stays in the root and is never copied into the data dir. A book
  is tracked by its folder (or by a loose audio file in the root). When a book title
  already exists in the library, the folder is skipped and not adopted. A rescan updates
  an already-imported folder in place (parts added / removed, subtitle added / replaced)
  but does not convert a book to another form: an EPUB added later to a subtitle-only
  folder is ignored; re-import the book for that. Multi-file books with one
  single-timeline subtitle get their cues split across the files by measured durations
  (ffprobe on the server, BUG-4279); if ffprobe can't read a file the cues stay on file 0
  and a diagnostic is logged. Root folders are
  recorded in `media_sources` with `mediaKind = 'audiobook'`
  (`SourceLibraryKind.audiobook`). The app hosts the same kind as an "audiobook folder"
  source in the books module (decision design-arch-audiobook-kind), local folders only.
- **AI library curator** (`docs/specs/2026-11-18-ai-library-curator-design.md` §14.2): the server
  has no `ai.library_curate`. The curator runs every write through the op catalog, and the
  server catalog (`admin_ops.dart` / `ServerAgentToolbox`) only has `server.*` ops: none of
  `library.organize.run`, the scrape claims or `links.infer`. Link inference also depends on the
  app-only snapshot loader in `fushi/lib/src/media/links/media_link_inference_host.dart`. Needed
  first: an undoable server `library.organize.run` and a host hook for link inference.
- **External AI answers (`aiPending`)**: the server keeps, lists and settles them with the same code
  as the app (`server.ai.pending.list` / `.done`, `serverAiFeatureAgentPathOf` in
  `server_ai_route.dart`), including the "not recognized" outcome of `.done`, and reports an
  undeclared AI use as `ai_route_undeclared` (job and assistant session status carry it as
  `aiRouteError`). What it lacks are operations to write the answers back: it has none for
  subtitle transcripts, recognized manga text, online subtitle choice or library organizing, so
  those questions come with an empty `writeBack` and the reason. `video.subtitle.fill` (library-wide
  fill, where the AI ranks online candidates) and `tts.studio.cast.lines.set` are app-only.
- **Confirming "always use the API"** (`docs/specs/2026-12-30-ai-agent-route-choice-design.md`): the app asks
  the user in its own window before an external AI can store `api` for later calls. The server has no
  window to ask in, so `ctl ai route-set api`, `ai route-set api` and `--ai-route api --ai-route-scope
  feature|all` store it as given (`confirmApi: null` in `server_ai_route.dart`), recorded as not
  confirmed. Whoever holds `admin_token` or a shell on the server can therefore turn it on. Closing the
  gap needs a pending request that a signed-in WebUI session approves.
- **Audiobook studio (novel text-to-speech)**: the `tts.studio.*` ops (chapters, voices, job
  status, unvoiced lines, render / cancel / retry; declarations in
  `packages/fushi_cli/lib/src/ops/specs/tts_studio_ops.dart`, bound in
  `fushi/lib/src/ops/ctl_tts_studio_routes.dart`) are app-only. The server has no TTS engine,
  no voice presets and no render queue, so the server catalog has no `server.tts.*`
  counterpart and `fushi_server ctl` has no `tts-studio` group. Serving them would first need
  a server TTS host (providers, preset store, `TtsRenderQueue` with a durable job dir, ffmpeg
  encode) — not a wiring change. The `audiobook.package.*` ops (`.fushi-audiobook` export / import) are
  app-only too: cast, series profiles and character avatars are stored and merged by the app.
