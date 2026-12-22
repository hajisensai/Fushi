import 'ledger.dart';

/// `fushi_sync_stage_error_boundary` 的账。规则说明见
/// `lib/src/rules/sync_stage_error_boundary.dart`。
///
/// kind 带着方法名（`method_catch:<方法>` / `swallowed:<方法>`），所以豁免是「文件 ×
/// 方法 × 个数」：登记过的方法里多写一处、或在没登记的方法里写一处，都红。豁免表是
/// 2026-11-29 迁入 lint 时的全部现存实例，每条写明为什么这里接住失败是对的。
abstract final class SyncStageErrorBoundary {
  static const String ruleName = 'fushi_sync_stage_error_boundary';

  static const String _orchestrator =
      'fushi/lib/src/sync/sync_orchestrator.dart';
  static const String _parts = 'fushi/lib/src/sync/sync_orchestrator/';

  /// 作用域是同步目录；规则只在「声明了编排器类的那个库」（[orchestratorClass]，
  /// 含它的全部 part）里认 catch，其余同步文件没有阶段体。
  static const String scopeDir = 'fushi/lib/src/sync/';

  /// 编排器类名：声明它的库就是阶段体所在的库。
  static const String orchestratorClass = 'SyncOrchestrator';

  static const List<Allowance> exemptions = <Allowance>[
    // ALLOWANCES-BEGIN
    // ── 一个条目的处理方法：失败 = 这一条失败，其余条目照常 ──
    Allowance(
      '${_parts}books.part.dart',
      'method_catch:_syncOneBookProgressLive',
      1,
      '一本书的 live 进度：失败经 _noteDimensionError 记这一本，其余书照常',
    ),
    Allowance(
      '${_parts}books.part.dart',
      'method_catch:_syncOnePositionLive',
      1,
      '一条有声书 / 视频断点：失败经 _noteDimensionError 记这一条，其余照常',
    ),
    Allowance(
      _orchestrator,
      'method_catch:_writeLocalAudioIdentityMarker',
      1,
      '一个本地音频库的身份标记：失败经 _noteDimensionError 记这一个，其余库照常',
    ),
    // ── 尽力而为的子步骤：失败后阶段主体照常继续 ──
    Allowance(
      _orchestrator,
      'method_catch:runSingleDictionaryTransfer',
      1,
      '词典目录缓存刷新失败只是下次查词多一次往返，经 _noteDimensionError 记一条，不影响词典传输本身',
    ),
    Allowance(
      '${_parts}dictionaries.part.dart',
      'method_catch:_syncDictionariesLive',
      1,
      '同上：服务端词典目录刷新是词典同步之后的尽力而为子步骤',
    ),
    Allowance(
      '${_parts}book_change.part.dart',
      'method_catch:_prepareBookChangeGate',
      2,
      '书级清单读不到 = 这一轮不筛、逐本照常判（一处经 _noteDimensionError 记错；认不出远端那处由书阶段自己整段报，这里只是不筛）',
    ),
    Allowance(
      '${_parts}book_change.part.dart',
      'method_catch:_finishBookChangeGate',
      1,
      '书级清单发布失败下一轮自动重发，经 _noteDimensionError 记一条',
    ),
    Allowance(
      '${_parts}peer_gaps.part.dart',
      'method_catch:_notePeerGapLive',
      1,
      '对端能力表读不到只影响「这个维度对端不支持」的提示，经 _noteDimensionError 如实记一条',
    ),
    Allowance(
      '${_parts}stream_videos.part.dart',
      'method_catch:_reconcileStreamVideosLive',
      2,
      '流媒体条目的推与拉互相独立：一边失败经 _noteDimensionError 记下，另一边照做',
    ),
    Allowance(
      '${_parts}tombstones.part.dart',
      'method_catch:_loadHostPushVetoTombstones',
      1,
      '读不到 host 墓碑就跳过这一类的推送（不推是安全侧），经 _noteDimensionError 记一条，其余类照常',
    ),
    Allowance(
      _orchestrator,
      'method_catch:_scanCloudDeletionTombstones',
      1,
      '本机墓碑清单写回失败只记错（_noteDimensionError），不影响本轮消费已读到的墓碑',
    ),
    Allowance(
      '${_parts}stage_runner.part.dart',
      'method_catch:_runFileBoxBooks',
      1,
      'SyncBooksIncompleteError 是书阶段「能判的书已跑完、认不出账号」的结果载体：结果照收，记一条 books 错误',
    ),
    Allowance(
      '${_parts}stream_videos.part.dart',
      'method_catch:_pullStreamVideosLive',
      1,
      '流媒体封面整批尽力而为（YouTube 缩略图），失败只是占位图，不进报告',
    ),
    Allowance(
      '${_parts}audiobooks.part.dart',
      'swallowed:_syncAudiobooksLive',
      2,
      '「这本正在播 / 刚被改过，那一份没动」（推被 host 拒收、拉被本机拒装）是推迟不是失败：下一轮按新清单重判，其余异常照走 _noteDimensionError',
    ),
    Allowance(
      '${_parts}audiobooks.part.dart',
      'method_catch:_hostAudiobookRevisionAfterPush',
      1,
      '推送已成功，只是读不回旧 host 的内容版本：经 _noteDimensionError 记一条，下一轮按没有对齐记录重新对齐',
    ),
    // ── 不是阶段体的本地辅助：接住的是本地 IO / 解析的预期失败 ──
    Allowance(
      _orchestrator,
      'method_catch:_safeDelete',
      1,
      '临时文件清理，删不掉不影响任何结果',
    ),
    Allowance(
      _orchestrator,
      'method_catch:_readManifestJson',
      1,
      '本地清单镜像解不开（坏文件）= 未命中，照常下载覆盖',
    ),
    Allowance(
      '${_parts}videos.part.dart',
      'method_catch:_localSidecarSubtitles',
      1,
      '本地视频目录列不出（FileSystemException）= 没有外挂字幕',
    ),
    // ── 文件箱书文件夹导入（顶层函数）：书已导入成功后的附带步骤 ──
    Allowance(
      _orchestrator,
      'method_catch:importRemoteBookFolder',
      1,
      'finally 里的临时文件清理，删不掉不影响导入结果',
    ),
    Allowance(
      _orchestrator,
      'method_catch:_pullRemoteFolderAudiobook',
      2,
      '有声书音频补下失败不影响 EPUB 已成功导入（鉴权 / 取消经 _rethrowIfAbortsRound 照常中止）；另一处是 finally 里的临时文件清理',
    ),
    // ── 逐条目里不进报告的尽力而为 ──
    Allowance(
      '${_parts}audiobooks.part.dart',
      'swallowed:_syncAudiobookProgressLive',
      1,
      '调轴推送失败（含老 host 无 /delay 端点的 404）静默跳过：本地戳仍较新，下一轮重推；鉴权 / 取消经 _rethrowIfAbortsRound 照常中止',
    ),
    Allowance(
      '${_parts}videos.part.dart',
      'swallowed:_syncVideoProgressLive',
      1,
      '视频播放状态推送失败静默跳过：本地字段仍严格较新，下一轮重推；鉴权 / 取消经 _rethrowIfAbortsRound 照常中止',
    ),
    Allowance(
      '${_parts}stream_videos.part.dart',
      'swallowed:_pullStreamVideosLive',
      1,
      '单条流媒体封面回填失败只是占位图',
    ),
    Allowance(
      _orchestrator,
      'swallowed:_applyRemoteBookFolderCss',
      1,
      '单个 CSS 文件写盘失败不影响其余',
    ),
    // ALLOWANCES-END
  ];

  static const RuleLedger ledger = RuleLedger(
    name: ruleName,
    scope: <String>[scopeDir],
    kinds: null,
    allowances: exemptions,
  );
}
