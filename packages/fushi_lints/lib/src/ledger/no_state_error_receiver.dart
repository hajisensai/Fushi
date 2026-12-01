import 'ledger.dart';

/// `fushi_no_state_error_receiver` 的账。规则说明见
/// `lib/src/rules/no_state_error_receiver.dart`。
///
/// 豁免表是 2026-12-01 盘点 #4680（抛出点改成类型化异常）的接收方时的全部现存实例
/// （BUG-5724），按「文件 × kind」计数：棘轮只减不增，改成接具体异常类型一处就把数字调小，
/// 归零删行。每条写明它接的是谁明写的 StateError——抛出方以后把那一处改成类型化异常时，
/// 这里的接收方要跟着改接新类型（不改就静默漏接，正是 BUG-5724）。
abstract final class StateErrorReceivers {
  static const String ruleName = 'fushi_no_state_error_receiver';

  /// `on StateError` catch 子句。
  static const String onKind = 'on StateError';

  /// 按类型判别 StateError：`x is StateError` / `is!`（`catchError(test:)`、`on Object` 体里分流等），
  /// 以及等价的 Dart 3 模式（`StateError()` / `StateError e` / `StateError _`）、类型字面量
  /// （`runtimeType == StateError`）、过滤类型实参（`whereType<StateError>()`）。
  static const String isKind = 'is StateError';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    Allowance(
      'fushi/lib/src/media/source_library/source_library_scanner.dart',
      StateErrorReceivers.onKind,
      1,
      'MediaCoverService.applyCollectionDiscImage 的 StateError（合集 / 图不在）',
    ),
    Allowance(
      'fushi/lib/src/media/video/iptv_playlist_import.dart',
      StateErrorReceivers.onKind,
      1,
      'deleteVideoBooksAndReclaimAssets：刮削资料清理在跑',
    ),
    Allowance(
      'fushi/lib/src/media/video/subtitle/remote_video_subtitle_sheet.dart',
      StateErrorReceivers.onKind,
      1,
      'RemoteVideoSubtitleService.start：已有任务在跑',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_ai_download_routes.dart',
      StateErrorReceivers.onKind,
      1,
      'resolveCtlVideoChoice：选项与当前状态不符',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_ai_download_session.dart',
      StateErrorReceivers.onKind,
      1,
      '下载会话 act：状态冲突',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_library_manage_routes.dart',
      StateErrorReceivers.onKind,
      2,
      'applyCollectionCover / applyVideoCoverManual：条目不在',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_library_routes.dart',
      StateErrorReceivers.onKind,
      1,
      'deleteVideoBooksWithDecision：刮削资料清理在跑',
    ),
    Allowance(
      'fushi/lib/src/ops/ctl_video_routes.dart',
      StateErrorReceivers.onKind,
      1,
      '刮削任务的状态冲突',
    ),
    Allowance(
      'fushi/lib/src/ops/op_descriptions_book_metadata.dart',
      StateErrorReceivers.onKind,
      2,
      '封面 / 元数据快照还原失败',
    ),
    Allowance(
      'fushi/lib/src/ops/op_descriptions_games.dart',
      StateErrorReceivers.onKind,
      1,
      'captureGalgameScrapeSnapshot：游戏 / 来源不在',
    ),
    Allowance(
      'fushi/lib/src/ops/settings_index.dart',
      StateErrorReceivers.onKind,
      1,
      '设置操作的状态冲突（含 PrefsNotLoadedError 子类）',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/leaderboard/leaderboard_account_page.dart',
      StateErrorReceivers.onKind,
      1,
      'exportRecoveryCode：排行榜没开',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/leaderboard/leaderboard_common.dart',
      StateErrorReceivers.isKind,
      1,
      '排行榜服务没开',
    ),
    Allowance(
      'fushi/lib/src/pages/implementations/music/music_listen_from_video.dart',
      StateErrorReceivers.onKind,
      1,
      '_ensureInMusicLibrary：导入失败',
    ),
    Allowance(
      'fushi/lib/src/sync/interconnect_p2p_path_badge.dart',
      StateErrorReceivers.onKind,
      1,
      'P2P 节点被 restart 关掉的竞态',
    ),
    Allowance(
      'packages/fushi_engine/lib/media/video/bitmap_subtitle/graphic_subtitle_track_extract.dart',
      StateErrorReceivers.onKind,
      1,
      'readMore：文件比已解析位置短',
    ),
    Allowance(
      'packages/fushi_engine/lib/media/video/bluray/aacs_media_session.dart',
      StateErrorReceivers.onKind,
      1,
      'AacsStreamRelay.open：配置不对',
    ),
    Allowance(
      'packages/fushi_engine/lib/media/video/disc/disc_library_import.dart',
      StateErrorReceivers.onKind,
      1,
      'deleteVideoBooksAndReclaimAssets：刮削资料清理在跑',
    ),
    Allowance(
      'packages/fushi_engine/lib/media/video/disc/legacy_disc_stream_rows.dart',
      StateErrorReceivers.onKind,
      1,
      'deleteVideoBooksAndReclaimAssets：刮削资料清理在跑',
    ),
    Allowance(
      'packages/fushi_engine/lib/srs/srs_profile_link.dart',
      StateErrorReceivers.onKind,
      1,
      'collection_adopt 意外结果（编程错误）重抛，不进收拾失败的日志',
    ),
    Allowance(
      'packages/fushi_engine/lib/srs/srs_remote_store.dart',
      StateErrorReceivers.onKind,
      2,
      '线格式解析器的 StateError、主机执行时参数不成立；关库另接 SrsCoreClosedException',
    ),
    Allowance(
      'packages/fushi_engine/lib/srs/srs_rwkv_models.dart',
      StateErrorReceivers.isKind,
      1,
      '强关 HttpClient 后的 `Client is closed`（dart:io 自己抛的）',
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/assistant/host_assistant.dart',
      StateErrorReceivers.onKind,
      1,
      'Stream.firstWhere：会话的变更流关了（dart:async 自己抛的）',
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/fushi_sync_server/library.part.dart',
      StateErrorReceivers.onKind,
      6,
      '导出 / 漫画 / 有声书宿主的「不在」',
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/fushi_sync_server/video.part.dart',
      StateErrorReceivers.onKind,
      2,
      '视频字幕宿主的「视频不在」',
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/game_stream/game_stream_service.dart',
      StateErrorReceivers.onKind,
      2,
      '串流会话不在 / 加入冲突',
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/local_library_host_service/manga.part.dart',
      StateErrorReceivers.onKind,
      1,
      '_requireMangaRow：漫画不在',
    ),
    Allowance(
      'packages/fushi_engine/lib/sync/local_library_host_service/video_metadata.part.dart',
      StateErrorReceivers.onKind,
      1,
      'loadVideoMetadataWork：作品不在',
    ),
    Allowance(
      'packages/fushi_server/lib/src/commands/video_commands.dart',
      StateErrorReceivers.onKind,
      1,
      '刮削：没有规范身份 / 不在本地来源',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    // 挂了本插件的全部包的 lib/（测试不管：测试断言抛出类型用 isA<StateError>() 是对的）。
    // 抛类型化异常的包（fushi_srs 等）也挂上，接收方写在哪个包都管得到。Flutter 插件包（fushi_platform、
    // flutter_inappwebview_* 等）没挂：它们的 lib 现在没有 StateError 接收方，挂载要另过插件包的解析，以后
    // 有了再挂。
    scope: <String>[
      'fushi/lib/',
      'packages/fushi_anki/lib/',
      'packages/fushi_audio/lib/',
      'packages/fushi_cli/lib/',
      'packages/fushi_compute/lib/',
      'packages/fushi_core/lib/',
      'packages/fushi_corpus/lib/',
      'packages/fushi_dictionary/lib/',
      'packages/fushi_engine/lib/',
      'packages/fushi_ffi_view/lib/',
      'packages/fushi_music/lib/',
      'packages/fushi_p2p/lib/',
      'packages/fushi_rwkv/lib/',
      'packages/fushi_server/lib/',
      'packages/fushi_srs/lib/',
      'packages/fushi_torrent/lib/',
      'packages/fushi_web_core/lib/',
    ],
    kinds: <String>{onKind, isKind},
    allowances: exemptions,
  );
}
