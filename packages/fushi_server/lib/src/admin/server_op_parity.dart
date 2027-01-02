/// app 面的每条操作在无头服务端上是什么状态（`docs/agent/server-parity-gaps.md` 的操作表从这里生成）。
///
/// 钩子有 [HostSlot]：每个槽位装配方都要明说「接了 / 不适用 / 未接」，新钩子两边都编不过。操作以前
/// 没有对应的东西：一条 [OpSpec] 只在 app 里 bind、服务端没接，没有任何东西会红（词典翻阅的两个操作就
/// 这样漏过，只在 spec 里写了一句「记入 parity 文档」）。现在 `kDeclaredOpSpecs` 里每条 app 面的声明
/// （id 不带 `server.` / `interconnect.` 前缀）都必须在这张表里表态，用的是钩子同一套三态：
///
/// - [HostProvided]：服务端操作目录里接了，值是服务端那条操作的 id（不一定是 `server.` + app 的 id：
///   订阅 / 下载的 id 早已各自持久化进操作记录）；
/// - [HostNotApplicable]：服务端上没有这件事（写明原因）；
/// - [HostNotYetWired]：服务端该有而没接，写明服务端现在有什么、跟踪它的文档。
///
/// 守卫 `test/server_op_parity_test.dart`：表的键 = app 面的声明（不多不少）；「接了」的 id 真在服务端
/// 操作目录里；「不适用 / 未接」的 `server.<app id>` 不在目录里（接上了就该改成「接了」）；文档的生成段
/// 与这张表逐字节一致（改表后 `FUSHI_UPDATE_PARITY_DOC=1 dart test test/server_op_parity_test.dart`）。
library;

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_engine/foundation/host_slot.dart';

/// 一条 app 面操作已在服务端接上：值是服务端操作的 id。
HostSlotEntry _bound(OpSpec app, String serverOpId) =>
    HostSlotEntry(app.id, HostProvided<String>(serverOpId));

HostSlotEntry _notApplicable(OpSpec app, String reason) =>
    HostSlotEntry(app.id, HostNotApplicable<String>(reason));

HostSlotEntry _notYetWired(OpSpec app, String tracking) =>
    HostSlotEntry(app.id, HostNotYetWired<String>(tracking));

const String _backupReason =
    '服务端自己的整机备份 / 设备备份走 admin 端点（`server.admin.backup.*` / '
    '`server.admin.device-backup.*`），包里有配置与凭据，按设计不进操作目录（admin_ops.dart 库注释）';
const String _remoteDebugReason =
    '服务端不提供远程调试窗口（`remoteDebug` 槽位不适用，日志走 stderr / 滚动文件与 '
    '`server.admin.logs`）';
const String _remoteDebugClientReason = '这是 app 作为客户端读所连主机的调试信息；服务端不当客户端';
const String _remoteBookReason = '服务端是主机，不连别的互联主机、也不读云备份书库，没有可下载的远端书来源';
const String _archiveTracking = '视频归档与取消归档目前仅绑定应用端，服务端尚未接入原件与归档状态校验。';
const String _musicPlaylistTracking =
    '服务端没有音乐库的 admin 操作；歌单次序照库里存的 `music_playlists.sort_order` 与偏好对外列';
const String _musicPlaylistEditTracking =
    '服务端没有音乐库的 admin 操作；互联客户端可以经音乐库接口改主机上的歌单'
    '（`EngineMusicLibraryHost`）';
const String _musicLyricsTracking =
    '服务端没有音乐库的 admin 操作，也没有在线歌词来源；互联客户端选定的歌词经'
    '音乐库接口写回主机';
const String _musicVisualizerTracking =
    '服务端没有歌词动画界面；素材是显示它的那台设备的本地数据，不进备份 / 同步';
const String _musicLyricsThemeReason = '全屏歌词动画与每首主题的存储只在 app 里（设备本地），服务端没有这个画面';
const String _ankiCardTracking =
    '服务端没有操作已有 Anki 卡片的能力；浏览器扩展与互联设备经制卡接口把卡写进服务端的复习库';
const String _srsLayoutTracking =
    '可视化布局的编译与校验在 app（`fushi/lib/src/srs/srs_visual_template.dart`），还没搬进引擎；'
    '服务端可用 `server.srs.model.templates.*` 读写 HTML 模板';
const String _profileComboTracking =
    '引擎有通用的组合结构（`packages/fushi_engine/lib/profile/combo/`），具体设置节点登记只在 app；'
    '服务端没有配置方案组合';
const String _ttsStudioTracking = '服务端没有 TTS 引擎、预设与渲染队列（本文「Audiobook studio」）';
const String _audiobookExportTracking =
    '有声书导出的实现在 app 侧（M4B 封装、片段画面走 app 的离屏网页渲染），服务端没有实现';
const String _audiobookPackageTracking =
    '有声书包的打包 / 导入在 app 侧（选角、系列与头像的存取都在 app），服务端没有实现';
const String _mangaAnnotationTracking =
    '服务端没有漫画有声的演出稿与标注（在 app 侧，与 TTS 制作同属「Audiobook studio」）';
const String _mangaOcrTextTracking =
    '服务端识别漫画并写 `manga.json`，但没有逐块读取 / 修订识别文字的操作';

/// 服务端的发现源只有它自己接的那几类，没有 Jellyfin 书籍库来源，也就没有可在线播放的结果。
const String _discoveryStreamTracking = '服务端没有 Jellyfin 书籍库的发现源';
const String _urlImportTracking = '服务端没有网址导入（下载只收 magnet / .torrent）';
const String _discoveryTracking =
    '服务端有引擎的发现服务（`fushi_server discover search`、`/api/assistant` 的获取会话），'
    '没有操作';
const String _iptvImportTracking = '频道列表导入（建合集、补台标）在 app 侧，服务端没有实现';
const String _coverFrameTracking = '取帧封面走 app 的 ffmpeg 与封面落盘，服务端没有实现';
const String _subtitleChoiceReason = '服务端没有能问用户的窗口，也没有会自行识别字幕的操作要拦';
const String _subtitleCheckTracking = '比对声音的实现在 app 侧，服务端没有核对操作';
const String _subtitleTranscriptTracking =
    '服务端只有 `fushi_server subgen` 命令与互联任务会生成字幕稿（同一条引擎管线），'
    '没有读写字幕稿的操作';
const String _webSearchTracking =
    '服务端有引擎的 WebSearchClient 与 yaml `ai.web_search`，只给 subgen 用，没有操作';
const String _webFeedsReason = '服务端没有内置浏览器与「网站订阅」页；RSS 聚合服务账号存在 app 本机';
const String _relocateTracking =
    '服务端跑同一条引擎下载管线（有 `relocateJob` / `importWhileDownloading`），没有操作绑定';
const String _leaderboardTracking =
    '服务端只有离线 CLI `fushi_server leaderboard status|import`，没有 admin 端点 / 操作';

/// app 面的每条操作（按 `kDeclaredOpSpecs` 的顺序）。
final List<HostSlotEntry> serverOpParity = <HostSlotEntry>[
  // ── 下载任务（DownloadOpMount.server）──
  _bound(AppDownloadOps.list, ServerDownloadOps.list.id),
  _notApplicable(
    AppDownloadOps.targets,
    '服务端只往自己那一个托管库下载，没有「执行设备 / 目标」可选（服务端挂载面不声明 targets）',
  ),
  _bound(AppDownloadOps.details, ServerDownloadOps.details.id),
  _bound(AppDownloadOps.subtitles, ServerDownloadOps.subtitles.id),
  _bound(AppDownloadOps.getOne, ServerDownloadOps.getOne.id),
  _bound(AppDownloadOps.add, ServerDownloadOps.add.id),
  _bound(AppDownloadOps.cancel, ServerDownloadOps.cancel.id),
  _bound(AppDownloadOps.retry, ServerDownloadOps.retry.id),
  _bound(AppDownloadOps.resume, ServerDownloadOps.resume.id),
  _bound(AppDownloadOps.priority, ServerDownloadOps.priority.id),
  _bound(AppDownloadOps.delete, ServerDownloadOps.delete.id),
  // ── 词典翻阅（DictionaryBrowseOpMount.server）──
  _bound(DictionaryOps.headwordsSearch, ServerDictionaryOps.headwordsSearch.id),
  _bound(DictionaryOps.articleGet, ServerDictionaryOps.articleGet.id),
  // ── 已有的 Anki 卡片 ──
  _notYetWired(AnkiCardOps.find, _ankiCardTracking),
  _notYetWired(AnkiCardOps.update, _ankiCardTracking),
  _notYetWired(AnkiCardOps.delete, _ankiCardTracking),
  _notYetWired(AnkiCardOps.mine, _ankiCardTracking),
  // ── 下载任务的搬移 / 提前入库 ──
  _notYetWired(DownloadJobOps.relocate, _relocateTracking),
  _notYetWired(DownloadJobOps.importEarly, _relocateTracking),
  // ── 游戏 OCR ──
  _notApplicable(GameOcrOps.pause, '要桌面 app 里正在跑的游戏 OCR 截取会话；服务端的游戏串流不适用'),
  // ── 排行榜 ──
  _notYetWired(LeaderboardOps.status, _leaderboardTracking),
  _notYetWired(LeaderboardOps.recoveryImport, _leaderboardTracking),
  _notYetWired(LibraryArchiveOps.archive, _archiveTracking),
  _notYetWired(LibraryArchiveOps.unarchive, _archiveTracking),
  _bound(LibraryRemovedOps.list, ServerLibraryRemovedOps.list.id),
  _bound(LibraryRemovedOps.restore, ServerLibraryRemovedOps.restore.id),
  // ── 音乐库 ──
  _notApplicable(MusicLyricsThemeOps.read, _musicLyricsThemeReason),
  _notApplicable(MusicLyricsThemeOps.write, _musicLyricsThemeReason),
  _notYetWired(MusicPlaylistOps.setOrder, _musicPlaylistTracking),
  _notYetWired(MusicPlaylistOps.listTracks, _musicPlaylistEditTracking),
  _notYetWired(MusicPlaylistOps.create, _musicPlaylistEditTracking),
  _notYetWired(MusicPlaylistOps.rename, _musicPlaylistEditTracking),
  _notYetWired(MusicPlaylistOps.delete, _musicPlaylistEditTracking),
  _notYetWired(MusicPlaylistOps.addTracks, _musicPlaylistEditTracking),
  _notYetWired(MusicPlaylistOps.removeTracks, _musicPlaylistEditTracking),
  _notYetWired(MusicPlaylistOps.orderTracks, _musicPlaylistEditTracking),
  _notYetWired(MusicPlaylistOps.importFile, _musicPlaylistEditTracking),
  _notYetWired(MusicLyricsOps.search, _musicLyricsTracking),
  _notYetWired(MusicLyricsOps.apply, _musicLyricsTracking),
  _notYetWired(MusicVisualizerOps.assets, _musicVisualizerTracking),
  _notYetWired(MusicVisualizerOps.importImages, _musicVisualizerTracking),
  // ── 外部 AI 操作时由谁做 ──
  _bound(AiRouteOps.list, ServerAiRouteOps.list.id),
  _bound(AiRouteOps.set, ServerAiRouteOps.set.id),
  _bound(AiRouteOps.clear, ServerAiRouteOps.clear.id),
  _bound(AiRouteOps.pending, ServerAiRouteOps.pending.id),
  _bound(AiRouteOps.pendingDone, ServerAiRouteOps.pendingDone.id),
  // ── 配置方案组合 ──
  _notYetWired(ProfileComboOps.show, _profileComboTracking),
  _notYetWired(ProfileComboOps.split, _profileComboTracking),
  _notYetWired(ProfileComboOps.restore, _profileComboTracking),
  _notYetWired(ProfileComboOps.workShow, _profileComboTracking),
  _notYetWired(ProfileComboOps.workSplit, _profileComboTracking),
  _notYetWired(ProfileComboOps.workRestore, _profileComboTracking),
  // ── 复习库（engine 的 srs_ctl_routes，服务端 id = app id 加 `server.`）──
  _bound(SrsConflictOps.heldDelete, 'server.${SrsConflictOps.heldDelete.id}'),
  _bound(SrsConflictOps.heldKeep, 'server.${SrsConflictOps.heldKeep.id}'),
  _bound(
    SrsConflictOps.fieldResolve,
    'server.${SrsConflictOps.fieldResolve.id}',
  ),
  _bound(SrsDuplicateOps.merge, 'server.${SrsDuplicateOps.merge.id}'),
  _bound(SrsDuplicateOps.dismiss, 'server.${SrsDuplicateOps.dismiss.id}'),
  _bound(SrsPendingOps.resolve, 'server.${SrsPendingOps.resolve.id}'),
  _bound(SrsTrashOps.list, 'server.${SrsTrashOps.list.id}'),
  _bound(SrsTrashOps.restore, 'server.${SrsTrashOps.restore.id}'),
  _bound(SrsTrashOps.purge, 'server.${SrsTrashOps.purge.id}'),
  _bound(SrsLookupOps.exposures, 'server.${SrsLookupOps.exposures.id}'),
  _bound(SrsDeckOps.order, 'server.${SrsDeckOps.order.id}'),
  _bound(SrsDeckOps.updateOrder, 'server.${SrsDeckOps.updateOrder.id}'),
  _bound(SrsRebuildOps.status, 'server.${SrsRebuildOps.status.id}'),
  _bound(SrsRebuildOps.start, 'server.${SrsRebuildOps.start.id}'),
  _bound(SrsRebuildOps.follow, 'server.${SrsRebuildOps.follow.id}'),
  _bound(SrsRebuildOps.cancel, 'server.${SrsRebuildOps.cancel.id}'),
  _bound(SrsRebuildOps.revert, 'server.${SrsRebuildOps.revert.id}'),
  _bound(SrsRebuildOps.clear, 'server.${SrsRebuildOps.clear.id}'),
  _bound(SrsRebuildOps.discard, 'server.${SrsRebuildOps.discard.id}'),
  _bound(SrsModelOps.templates, 'server.${SrsModelOps.templates.id}'),
  _bound(SrsModelOps.styling, 'server.${SrsModelOps.styling.id}'),
  _bound(
    SrsModelOps.updateTemplates,
    'server.${SrsModelOps.updateTemplates.id}',
  ),
  _bound(SrsModelOps.updateStyling, 'server.${SrsModelOps.updateStyling.id}'),
  _notYetWired(SrsModelOps.layout, _srsLayoutTracking),
  _notYetWired(SrsModelOps.updateLayout, _srsLayoutTracking),
  // ── 远程调试 ──
  _notApplicable(AppRemoteDebugOps.status, _remoteDebugReason),
  _notApplicable(AppRemoteDebugOps.open, _remoteDebugReason),
  _notApplicable(AppRemoteDebugOps.close, _remoteDebugReason),
  _notApplicable(AppRemoteDebugOps.hostStatus, _remoteDebugClientReason),
  _notApplicable(AppRemoteDebugOps.hostLogs, _remoteDebugClientReason),
  _notApplicable(AppRemoteDebugOps.peers, _remoteDebugReason),
  _notApplicable(AppRemoteDebugOps.peerLogs, _remoteDebugReason),
  _notApplicable(RemoteBookOps.list, _remoteBookReason),
  _notApplicable(RemoteBookOps.download, _remoteBookReason),
  // ── 订阅（SubscriptionOpMount.server）──
  _bound(AppSubscriptionOps.list, ServerSubscriptionOps.list.id),
  _bound(AppSubscriptionOps.getOne, ServerSubscriptionOps.getOne.id),
  _bound(AppSubscriptionOps.items, ServerSubscriptionOps.items.id),
  _bound(AppSubscriptionOps.create, ServerSubscriptionOps.create.id),
  _bound(AppSubscriptionOps.checkAll, ServerSubscriptionOps.checkAll.id),
  _bound(AppSubscriptionOps.check, ServerSubscriptionOps.check.id),
  _bound(AppSubscriptionOps.setEnabled, ServerSubscriptionOps.setEnabled.id),
  _bound(AppSubscriptionOps.edit, ServerSubscriptionOps.edit.id),
  _bound(AppSubscriptionOps.delete, ServerSubscriptionOps.delete.id),
  // ── 有声书工作室（TTS）──
  _notYetWired(TtsStudioOps.voices, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.overview, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.status, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.unvoiced, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.render, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.cancel, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.retry, _ttsStudioTracking),
  _notYetWired(MangaAnnotationOps.input, _mangaAnnotationTracking),
  _notYetWired(MangaAnnotationOps.submit, _mangaAnnotationTracking),
  _notYetWired(MangaOcrTextOps.get, _mangaOcrTextTracking),
  _notYetWired(MangaOcrTextOps.set, _mangaOcrTextTracking),
  _notYetWired(TtsStudioOps.cast, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.castLines, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.annotate, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.annotateCancel, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.setVoice, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.setLine, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.setLines, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.cueLines, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.setCueLines, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.illustrations, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.setAvatar, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.removeAvatar, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.setMood, _ttsStudioTracking),
  _notYetWired(TtsStudioOps.removeMood, _ttsStudioTracking),
  _notYetWired(VoicePackOps.list, _ttsStudioTracking),
  _notYetWired(VoicePackOps.add, _ttsStudioTracking),
  _notYetWired(VoicePackOps.update, _ttsStudioTracking),
  _notYetWired(VoicePackOps.delete, _ttsStudioTracking),
  _notYetWired(AudiobookExportOps.m4b, _audiobookExportTracking),
  _notYetWired(AudiobookExportOps.srt, _audiobookExportTracking),
  _notYetWired(AudiobookExportOps.transcript, _audiobookExportTracking),
  _notYetWired(AudiobookExportOps.cues, _audiobookExportTracking),
  _notYetWired(AudiobookExportOps.clip, _audiobookExportTracking),
  _notYetWired(AudiobookExportOps.mangaClip, _audiobookExportTracking),
  _notYetWired(AudiobookPackageOps.export, _audiobookPackageTracking),
  _notYetWired(AudiobookPackageOps.plan, _audiobookPackageTracking),
  _notYetWired(AudiobookPackageOps.importPackage, _audiobookPackageTracking),
  _notYetWired(AudiobookPackageOps.task, _audiobookPackageTracking),
  _notYetWired(AudiobookPackageOps.cancel, _audiobookPackageTracking),
  // ── 网址导入 ──
  _notYetWired(UrlImportOps.probe, _urlImportTracking),
  _notYetWired(UrlImportOps.importVideo, _urlImportTracking),
  // ── 服务器有声书在线播放 ──
  _notYetWired(DiscoveryStreamOps.stream, _discoveryStreamTracking),
  // ── 视频发现 ──
  _notYetWired(VideoDiscoveryOps.search, _discoveryTracking),
  _notYetWired(VideoDiscoveryOps.resources, _discoveryTracking),
  _notYetWired(VideoDiscoveryOps.acquire, _discoveryTracking),
  // ── 频道列表导入 / 取帧封面 ──
  _notYetWired(VideoIptvOps.importList, _iptvImportTracking),
  _notYetWired(VideoCoverOps.frame, _coverFrameTracking),
  // ── 配字幕的固定选项与核对 ──
  _notApplicable(VideoSubtitleChoiceOps.read, _subtitleChoiceReason),
  _notApplicable(VideoSubtitleChoiceOps.ask, _subtitleChoiceReason),
  _notApplicable(VideoSubtitleChoiceOps.skipSearch, _subtitleChoiceReason),
  _notYetWired(VideoSubtitleChoiceOps.check, _subtitleCheckTracking),
  // ── 字幕稿 / 转录稿读写 ──
  _notYetWired(VideoSubtitleTranscriptOps.read, _subtitleTranscriptTracking),
  _notYetWired(VideoSubtitleTranscriptOps.write, _subtitleTranscriptTracking),
  // ── RSS 聚合服务（内置浏览器）──
  _notApplicable(WebFeedsOps.status, _webFeedsReason),
  _notApplicable(WebFeedsOps.sync, _webFeedsReason),
  _notApplicable(WebFeedsOps.articles, _webFeedsReason),
  _notApplicable(WebFeedsOps.mark, _webFeedsReason),
  _notApplicable(WebFeedsOps.signIn, _webFeedsReason),
  _notApplicable(WebFeedsOps.signOut, _webFeedsReason),
  // ── 网页检索 ──
  _notYetWired(WebSearchOps.search, _webSearchTracking),
  _notYetWired(WebSearchOps.read, _webSearchTracking),
  // ── 恢复点 / 收到的设备备份 ──
  _notApplicable(RestorePointOps.list, _backupReason),
  _notApplicable(RestorePointOps.receivedList, _backupReason),
  _notApplicable(RestorePointOps.receivedDelete, _backupReason),
  _notApplicable(RestorePointOps.receivedExport, _backupReason),
  _notApplicable(RestorePointOps.autoStatus, _backupReason),
  _notApplicable(RestorePointOps.autoRun, _backupReason),
  _notApplicable(
    RestorePointOps.restore,
    '服务端只能停机后用离线 CLI `fushi_server backup restore <file> --yes` 还原，admin API 按设计没有还原',
  ),
];
