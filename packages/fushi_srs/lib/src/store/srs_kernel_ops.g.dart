// GENERATED CODE - DO NOT MODIFY BY HAND.
//
// 源：native/fushi_fsrs/src/store/gen4/op_catalog.rs 的 OP_CATALOG。
// 重新生成：bash tool/gen_srs_kernel_ops.sh
// 一致性守卫：该文件的测试 dart_enum_is_current（生成物与目录逐字节相同）。
//
// dart format off

/// 内核命令分派到的常驻会话。
enum SrsKernelOpSession { none, browse, stats }

/// `ffsrs_store_sync2` 的一条命令与它在内核里的事实。宿主策略（写锁 / worker 道 / 远程白名单）
/// 不在这里，见 fushi_engine 的 srs_kernel_op_policy.dart。
enum SrsKernelOp {
  readLib('read_lib'),
  walCheckpoint('wal_checkpoint'),
  bulkCache('bulk_cache'),
  read('read'),
  cardColumns('card_columns'),
  ankiResolve('anki_resolve'),
  ankiNotesInfo('anki_notes_info'),
  lineages('lineages'),
  history('history'),
  conflicts('conflicts'),
  checkpoints('checkpoints'),
  undoCheck('undo_check'),
  planRestore('plan_restore'),
  bindingGet('binding_get'),
  profileFootprint('profile_footprint'),
  status('status'),
  study('study'),
  localState('local_state'),
  preview('preview'),
  statsReport('stats_report', session: SrsKernelOpSession.stats),
  statsRecall('stats_recall', session: SrsKernelOpSession.stats),
  statsRows('stats_rows', session: SrsKernelOpSession.stats),
  statsRelease('stats_release', session: SrsKernelOpSession.stats),
  entityViews('entity_views'),
  refreshKeys('refresh_keys'),
  browseQuery('browse_query', session: SrsKernelOpSession.browse),
  browseRows('browse_rows', session: SrsKernelOpSession.browse),
  browseIds('browse_ids', session: SrsKernelOpSession.browse),
  browseTargets('browse_targets', session: SrsKernelOpSession.browse),
  browseClose('browse_close', session: SrsKernelOpSession.browse),
  browseStats('browse_stats', session: SrsKernelOpSession.browse),
  browseCounts('browse_counts', session: SrsKernelOpSession.browse),
  browseSources('browse_sources', session: SrsKernelOpSession.browse),
  ankiFind('anki_find', session: SrsKernelOpSession.browse),
  ankiDupes('anki_dupes', session: SrsKernelOpSession.browse),
  ankiTags('anki_tags', session: SrsKernelOpSession.browse),
  apply('apply', projecting: true),
  importDrafts('import_drafts', projecting: true),
  change('change', projecting: true),
  noteFieldsIf('note_fields_if', projecting: true),
  revertEdits('revert_edits', projecting: true),
  mergeNotes('merge_notes', projecting: true),
  sched('sched', projecting: true),
  deckDelete('deck_delete', projecting: true),
  resolve('resolve', projecting: true),
  purge('purge', projecting: true),
  checkpoint('checkpoint', projecting: true),
  restore('restore', projecting: true),
  trust('trust', projecting: true),
  dedup('dedup', projecting: true, pulls: true),
  digestHeal('digest_heal', projecting: true, pulls: true),
  lookupRecord('lookup_record', projecting: true),
  lookupRead('lookup_read'),
  deviceInfo('device_info'),
  deviceHint('device_hint'),
  localStateEnsure('local_state_ensure'),
  localAnchor('local_anchor'),
  cacheConfigSet('cache_config_set'),
  refreshCaches('refresh_caches'),
  rebuildCaches('rebuild_caches'),
  rwkvLastFill('rwkv_last_fill'),
  seal('seal'),
  open('open'),
  sealFile('seal_file'),
  openFile('open_file'),
  deriveKey('derive_key'),
  mediaGcQueue('media_gc_queue'),
  mediaGcCollect('media_gc_collect'),
  mediaLiveRefs('media_live_refs'),
  mediaMentions('media_mentions'),
  identity('identity', bindingRead: true),
  bindingSet('binding_set'),
  collectionInfo('collection_info', bindingRead: true),
  collectionJoin('collection_join'),
  collectionSaltsAdd('collection_salts_add'),
  collectionAdopt('collection_adopt'),
  canonicalIds('canonical_ids', bindingRead: true),
  keyEvidence('key_evidence'),
  divergence('divergence'),
  scrubState('scrub_state'),
  profileOfDir('profile_of_dir'),
  profileUids('profile_uids'),
  orphanSweepDone('orphan_sweep_done'),
  metaSetEdit('meta_set_edit'),
  profilePurge('profile_purge'),
  profileMergeCommit('profile_merge_commit'),
  collectionMergePreview('collection_merge_preview'),
  collectionMerge('collection_merge'),
  collectionMerges('collection_merges'),
  collectionMergeDone('collection_merge_done'),
  collectionRebuildBegin('collection_rebuild_begin'),
  collectionRebuildSign('collection_rebuild_sign', bindingRead: true),
  collectionRebuildOffer('collection_rebuild_offer', bindingRead: true),
  collectionRebuildReceive('collection_rebuild_receive'),
  collectionRebuildProbe('collection_rebuild_probe'),
  collectionRebuildState('collection_rebuild_state', bindingRead: true),
  collectionRebuildCheck('collection_rebuild_check'),
  collectionContent('collection_content'),
  collectionRebuildSwitch('collection_rebuild_switch'),
  collectionRebuildAbort('collection_rebuild_abort'),
  collectionRebuildRevert('collection_rebuild_revert'),
  collectionRebuildClear('collection_rebuild_clear'),
  collectionRebuildDiscard('collection_rebuild_discard'),
  collectionRebuildSweep('collection_rebuild_sweep'),
  locationRoot('location_root'),
  plan('plan'),
  ingest('ingest', projecting: true, pulls: true),
  ingestFinish('ingest_finish', projecting: true, pulls: true),
  outbox('outbox'),
  outboxAck('outbox_ack'),
  head('head'),
  obsolete('obsolete'),
  retire('retire', projecting: true, pulls: true),
  rotate('rotate'),
  locationSealed('location_sealed'),
  locationSeal('location_seal'),
  locationRename('location_rename'),
  digest('digest'),
  locationForget('location_forget'),
  ingestBegin('ingest_begin'),
  ingestEnd('ingest_end', pulls: true),
  obsoleteFormer('obsolete_former'),
  mediaKnown('media_known'),
  mediaRecord('media_record'),
  mediaHash('media_hash'),
  mediaScan('media_scan'),
  mediaLanded('media_landed'),
  mediaDoomed('media_doomed'),
  mediaManifests('media_manifests'),
  mediaManifestIngest('media_manifest_ingest'),
  mediaManifestBuild('media_manifest_build'),
  mediaManifestPublished('media_manifest_published'),
  oldrootScan('oldroot_scan'),
  oldrootIngest('oldroot_ingest'),
  heritagePlan('heritage_plan'),
  heritageOutbox('heritage_outbox'),
  heritageAck('heritage_ack'),
  relayOutbox('relay_outbox'),
  relayAck('relay_ack'),
  importOp('import', projecting: true),
  exportOp('export'),
  legacyBackupImport('legacy_backup_import');

  const SrsKernelOp(
    this.wire, {
    this.projecting = false,
    this.session = SrsKernelOpSession.none,
    this.bindingRead = false,
    this.pulls = false,
  });

  /// 线上的命令名（请求的 `op`）。
  final String wire;

  /// 改投影：只能在本副本的独占区里发，回包按顺序吸收。
  final bool projecting;

  /// 分派到的常驻会话。
  final SrsKernelOpSession session;

  /// 读绑定本身的命令：发之前不查「绑定过期」，回包的 `bindingChanged` 不触发再一次重读。
  final bool bindingRead;

  /// 同步一轮自己落的变化（收段、收尾、退役、去重 / 自愈）：报成「拉入」，不为它再触发一轮推送。
  final bool pulls;

  static final Map<String, SrsKernelOp> _byWire = <String, SrsKernelOp>{
    for (final SrsKernelOp op in values) op.wire: op,
  };

  /// 线上的命令名 → 命令；不认识（或内核已不接）的为 null。
  static SrsKernelOp? tryParse(Object? wire) => _byWire[wire];
}
