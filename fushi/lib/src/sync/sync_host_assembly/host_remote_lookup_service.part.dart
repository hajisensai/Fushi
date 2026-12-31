part of '../sync_host_assembly.dart';

class _HostRemoteLookupService
    implements
        FushiRemoteLookupService,
        FushiRemoteAudioListService,
        FushiRemoteLemmaService,
        FushiRemoteMiningService,
        ExtensionMiningButtons,
        FushiRemoteMiningTargetService,
        FushiRemoteDuplicatePolicyService,
        FushiRemoteExistingCardService,
        FushiRemoteSourceNoteService,
        FushiRemoteHistoryService {
  const _HostRemoteLookupService(this._assembly, [this._view]);

  final SyncHostAssembly _assembly;

  SyncHostContext get _host => _assembly._context;

  /// 反馈 biLEesNqWb：浏览器扩展所选的非激活配置的只读设置视图；null = 按 App 当前
  /// 生效的设置（互联对端 / 未选配置的扩展请求，行为与引入前一致）。
  final ProfileSettingsView? _view;

  /// 替浏览器扩展等无本地制卡链的对端制卡、查重、读写出处笔记、在 Anki 中打开用的仓库。
  BaseAnkiRepository get _miningRepository {
    final ProfileSettingsView? view = _view;
    return view == null
        ? _host.hostMiningAnkiRepository
        : _assembly.hostMiningRepositoryForView(view);
  }

  /// 替已配对设备落转发卡（`/api/mine/forward`）用的仓库：来源设备已完成例句 TTS 与响度统一，
  /// 主机跳过媒体制备，避免重复合成与二次重编码。
  BaseAnkiRepository get _forwardedMiningRepository {
    final ProfileSettingsView? view = _view;
    return view == null
        ? _host.forwardedMiningAnkiRepository
        : _assembly.forwardedMiningRepositoryForView(view);
  }

  @override
  PopupHeaderButtonsConfig get headerButtons =>
      (_view?.prefs ?? _assembly._prefs).popupHeaderButtons;

  @override
  Future<bool> isDuplicateForButton(
    String expression,
    String reading,
    MiningRequestOverrides overrides,
  ) => _miningRepository.isDuplicateFor(expression, reading, overrides);

  /// 浏览器扩展弹窗的变形匹配：本机词典引擎代算（与 app 内弹窗同一份 [lemmaTokensFor]）。
  @override
  Future<List<List<LemmaToken>>?> lemmaTokens(List<String> texts) =>
      lemmaTokensFor(texts);

  @override
  Future<RemoteMineResult> mineEntry({
    required Map<String, String> fields,
    required String sentence,
    bool originalSentenceAudioMissed = false,
  }) async {
    // BUG-2190：扩展弹窗与 app 内同一份 popup.js、同样把外字登记进 fields.dictionaryMedia
    // 并渲染成 <img src="fushi_dict_N.ext">；app 内制卡入口（dictionary_popup_webview /
    // overlay_bridge_handlers）制卡前都先把字节落进 Anki 媒体缓存，远程这条路此前漏了
    // 这一步 → repo 读不到缓存 → 外字永远退化成 alt 文本。与本地入口同一步骤。
    await writeDictionaryMediaCache(fields['dictionaryMedia'] ?? '');
    // 替对端制卡：遵守本机挖词目标（目标 = Fushi 复习时落复习，不写 Anki）。
    final BaseAnkiRepository repo = _miningRepository;
    final MineOutcome outcome = await repo.mineEntry(
      rawPayloadJson: jsonEncode(fields),
      context: AnkiMiningContext(
        sentence: sentence,
        originalSentenceAudioMissed: originalSentenceAudioMissed,
      ),
    );
    // TODO-1303：回带诊断 + 失败写错误日志（单一真相：remoteMineResultFromOutcome）。
    return remoteMineResultFromOutcome(outcome);
  }

  @override
  Future<RemoteMineResult> mineForwarded(ForwardedMinePayload payload) async {
    try {
      return await _withForwardedMiningContext<RemoteMineResult>(
        payload,
        (
          BaseAnkiRepository repo,
          String raw,
          AnkiMiningContext context,
        ) async => remoteMineResultFromOutcome(
          await repo.mineEntry(rawPayloadJson: raw, context: context),
        ),
      );
    } on Exception catch (e, st) {
      return remoteMineError(
        'Anki.mineForwarded',
        t.mining_immersion_server_failed,
        detail: '$e',
        error: e,
        stackTrace: st,
      );
    }
  }

  // ── §4.8「保存到」：手机挑本机的落点（[HostRemoteMiningTargets]）。只对互联对端生效：按浏览器扩展所选
  // 配置处理的请求（[_view] 非 null）不认 `target`，照旧落那份配置的挖词目标。

  @override
  Future<Map<String, Object?>> miningTargets() =>
      _assembly.hostRemoteMiningTargets.targets();

  @override
  Future<RemoteMineLanding> mineEntryTo({
    required Map<String, String> fields,
    required String sentence,
    RemoteMiningTarget? target,
    bool originalSentenceAudioMissed = false,
  }) async {
    if (_view != null) {
      return RemoteMineLanding(
        await mineEntry(
          fields: fields,
          sentence: sentence,
          originalSentenceAudioMissed: originalSentenceAudioMissed,
        ),
      );
    }
    // BUG-2190：外字字节先落缓存（同 [mineEntry]）。
    await writeDictionaryMediaCache(fields['dictionaryMedia'] ?? '');
    return _assembly.hostRemoteMiningTargets.mine(
      target,
      rawPayloadJson: jsonEncode(fields),
      context: AnkiMiningContext(
        sentence: sentence,
        originalSentenceAudioMissed: originalSentenceAudioMissed,
      ),
      prepared: false,
    );
  }

  @override
  Future<RemoteMineLanding> mineForwardedTo(
    ForwardedMinePayload payload, {
    RemoteMiningTarget? target,
  }) async {
    if (_view != null) return RemoteMineLanding(await mineForwarded(payload));
    try {
      return await withMaterializedMiningContext<RemoteMineLanding>(
        payload,
        (String raw, AnkiMiningContext context) =>
            _assembly.hostRemoteMiningTargets.mine(
              target,
              rawPayloadJson: raw,
              context: context,
              prepared: true,
            ),
        // 同 [_withForwardedMiningContext]：客户端搬不来字节的插图由本机词典补齐。
        writeHostDictionaryMedia: writeDictionaryMediaCache,
      );
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, st) {
      return RemoteMineLanding(
        remoteMineError(
          'Anki.mineForwarded',
          t.mining_immersion_server_failed,
          detail: '$e',
          error: e,
          stackTrace: st,
        ),
      );
    }
  }

  @override
  Future<bool> isDuplicateIn({
    required String expression,
    required String reading,
    RemoteMiningTarget? target,
  }) {
    if (_view != null) {
      return isDuplicate(expression: expression, reading: reading);
    }
    return _assembly.hostRemoteMiningTargets.isDuplicate(
      target,
      expression: expression,
      reading: reading,
    );
  }

  @override
  Future<AnkiSourceNote?> readSourceNote(String sourceId) =>
      _miningRepository.readSourceNote(sourceId);

  @override
  Future<void> patchSourceNote({
    required AnkiSourceNote original,
    required Map<String, String> fields,
    bool nsfwCover = false,
  }) => _miningRepository.patchSourceNote(
    original: original,
    fields: fields,
    nsfwCover: nsfwCover,
  );

  @override
  Future<Map<String, String>> prepareForwardedSourceNote(
    ForwardedMinePayload payload, {
    required AnkiSourceNote original,
  }) => _withForwardedMiningContext<Map<String, String>>(
    payload,
    (BaseAnkiRepository repo, String raw, AnkiMiningContext context) =>
        repo.prepareSourceNoteFields(
          original: original,
          rawPayloadJson: raw,
          context: context,
        ),
  );

  /// 互联「制卡到服务端」：客户端已把未渲染的 rawPayloadJson + context 文本 + 全部本地
  /// 媒体字节发来。还原成本机文件后走与 app 内本地制卡**完全同一**的 repo.mineEntry
  /// 渲染链路（服务端用自己的字段映射/牌组）。
  Future<T> _withForwardedMiningContext<T>(
    ForwardedMinePayload payload,
    Future<T> Function(
      BaseAnkiRepository repo,
      String raw,
      AnkiMiningContext context,
    )
    action,
  ) {
    final BaseAnkiRepository repo = _forwardedMiningRepository;
    return withMaterializedMiningContext<T>(
      payload,
      (String raw, AnkiMiningContext context) => action(repo, raw, context),
      // 瘦客户端经本机查词时词典只在本机：客户端搬不来字节的插图由本机词典补齐，
      // 与 /api/mine（[mineEntry]）同一步骤（反馈 PDgaHL5qmj）。
      writeHostDictionaryMedia: writeDictionaryMediaCache,
    );
  }

  // ── 互联 Lapis 客制化：客户端（手机等）经互联读写本机 Anki 的 note type。
  // 有意用**裸**本机平台仓库（主机自己的 AnkiConnect），不跟挖词目标走：这是对端在
  // 配置主机的 Anki 本身，挖词目标是 Fushi 复习时 SRS 层会把它们一律降级成不支持。
  // 后端不支持时按 BaseAnkiRepository 的降级契约回 null/false（不抛）。

  @override
  Future<AnkiNoteTypeDefinition?> readNoteTypeDefinition(
    String modelName,
  ) async {
    final BaseAnkiRepository repo = _host.platformServices
        .createAnkiRepository();
    if (!repo.supportsNoteTypeEditing) return null;
    return repo.readNoteTypeDefinition(modelName);
  }

  @override
  Future<bool> updateNoteTypeStyling(String modelName, String css) async {
    final BaseAnkiRepository repo = _host.platformServices
        .createAnkiRepository();
    if (!repo.supportsNoteTypeEditing) return false;
    return repo.updateNoteTypeStyling(modelName, css);
  }

  @override
  Future<bool> updateNoteTypeTemplates(
    String modelName,
    List<AnkiCardTemplate> templates,
  ) async {
    final BaseAnkiRepository repo = _host.platformServices
        .createAnkiRepository();
    if (!repo.supportsNoteTypeEditing) return false;
    return repo.updateNoteTypeTemplates(modelName, templates);
  }

  // ── 互联媒体存储优化：客户端（手机）经互联对本机 collection.media 去重。
  // 与上面同语义地用**本机**平台仓库；后端不支持时按 BaseAnkiRepository 的
  // 降级契约回 false/null（不抛）。

  @override
  Future<bool> probeMediaMaintenance() async {
    final BaseAnkiRepository repo = _host.platformServices
        .createAnkiRepository();
    return repo.probeMediaMaintenance();
  }

  @override
  Future<AnkiMediaDedupReport?> runMediaDedup({bool dryRun = true}) async {
    final BaseAnkiRepository repo = _host.platformServices
        .createAnkiRepository();
    if (!repo.supportsMediaMaintenance) return null;
    // 走本机 runner 而不是裸 repo：改写与删除真实发生在**这台机器**上，
    // 审计 journal 与「上次去重时刻」就该落在这里。客户端只发起、只看结果。
    return AnkiMediaDedupRunner(repo).runNow(dryRun: dryRun);
  }

  @override
  Future<bool> isDuplicate({
    required String expression,
    required String reading,
  }) async {
    // TODO-1176：与 app 内 dictionary_page_mixin.checkDuplicate 走同一 repo.isDuplicate
    // 路径（AnkiConnect findNotes / AnkiDroid findDuplicateNotes），repo 内部已 fail-soft。
    // 按视图处理、挖词目标 = Fushi 复习时查的是那份配置的复习（[SyncHostAssembly.hostMiningRepositoryForView]）。
    final BaseAnkiRepository repo = _miningRepository;
    return repo.isDuplicate(expression, reading);
  }

  /// 反馈 E0sdqm4h-F：与 app 内点 ✓ 同一判据（[ankiMinedTapMinesNewDirectly]），按视图读
  /// 那份配置的设置。读不到时回 false（扩展照旧弹「新增为重复卡 / 取消」）。
  @override
  Future<bool> allowsDuplicates() async {
    try {
      return await ankiMinedTapMinesNewDirectly(_miningRepository);
    } on Exception catch (e, st) {
      ErrorLogService.instance.log('RemoteMining.allowsDuplicates', e, st);
      return false;
    }
  }

  @override
  Future<AnkiOpenWordOutcome> openWordInAnki({
    required String expression,
    required String reading,
  }) async {
    // Issue #1409：与 app 内 openInAnki 桥（_handleOpenInAnkiBridge）同一
    // repo.openWordInAnki；抛出一律按 failed（弹窗提示打不开，绝不静默）。
    try {
      final BaseAnkiRepository repo = _miningRepository;
      return await repo.openWordInAnki(expression, reading);
    } on Exception catch (e, st) {
      ErrorLogService.instance.log('Anki.openWordInAnki.extension', e, st);
      return AnkiOpenWordOutcome.failed;
    }
  }

  // ── 反馈 NRFGJuBBVY：浏览器扩展对已有卡片的查看 / 覆写 / 撤销，与 app 内已制卡对话框同一组
  // 仓库方法。

  @override
  Future<bool> canManageExistingCards() async {
    final BaseAnkiRepository repo = _miningRepository;
    return repo.canVerifyExistingCards && repo.canUndoOverwrite;
  }

  @override
  Future<List<RemoteExistingCard>> findExistingCards({
    required String expression,
    required String reading,
    MiningRequestOverrides? overrides,
  }) async => <RemoteExistingCard>[
    for (final MinedNoteRef ref in await _miningRepository.findMatchingNotesFor(
      expression,
      reading,
      overrides,
    ))
      RemoteExistingCard(ref, canUndoOverwrite: canUndoOverwrite(ref.note)),
  ];

  @override
  Future<bool> openExistingCard(AnkiNoteHandle note) async {
    try {
      return await _miningRepository.openNoteInAnki(note);
    } on Exception catch (e, st) {
      ErrorLogService.instance.log('Anki.openExistingCard.extension', e, st);
      return false;
    }
  }

  @override
  Future<RemoteMineResult> overwriteExistingCard(
    AnkiNoteHandle note,
    ImmersionMinePayload payload,
  ) async {
    final BaseAnkiRepository repo = MinedNoteOverwriteUndo.instance.recording(
      _miningRepository,
    );
    if (payload.isImmersion) {
      return _withViewMiningZone(
        () => _mineImmersion(payload, repo: repo, updateNote: note),
      );
    }
    // 外字字节先落缓存（同 [mineEntry]）。
    await writeDictionaryMediaCache(payload.fields['dictionaryMedia'] ?? '');
    return remoteMineResultFromOutcome(
      await repo.updateMinedNote(
        note: note,
        rawPayloadJson: jsonEncode(payload.fields),
        context: AnkiMiningContext(
          sentence: payload.sentence,
          documentTitle: payload.documentTitle,
          sourceUrl: payload.sourceUrl,
        ),
      ),
    );
  }

  @override
  bool canUndoOverwrite(AnkiNoteHandle note) =>
      MinedNoteOverwriteUndo.instance.canUndo(note);

  @override
  Future<RemoteOverwriteUndo> undoOverwrite(AnkiNoteHandle note) async {
    final MinedNoteUndoReply reply = await MinedNoteOverwriteUndo.instance.undo(
      repo: _miningRepository,
      note: note,
    );
    return RemoteOverwriteUndo(
      ok: reply.ok,
      message: reply.message,
      canUndo: canUndoOverwrite(note),
    );
  }

  @override
  Future<RemoteMineResult> mineImmersion(ImmersionMinePayload payload) =>
      _withViewMiningZone(
        () => _mineImmersion(payload, repo: _miningRepository),
      );

  /// 动图「只播一次」由引擎 IO 层经进程级读取器取偏好；按视图制卡时用 zone 值把视图里的
  /// 那一项带下去（[kMiningAnimatedPlayOnceZoneKey]），不改进程级读取器。
  Future<T> _withViewMiningZone<T>(Future<T> Function() body) {
    final ProfileSettingsView? view = _view;
    return view == null
        ? body()
        : runZoned(
            body,
            zoneValues: <Object, Object>{
              kMiningAnimatedPlayOnceZoneKey: view.prefs.miningAnimatedPlayOnce,
            },
          );
  }

  Future<RemoteMineResult> _mineImmersion(
    ImmersionMinePayload payload, {
    required BaseAnkiRepository repo,
    AnkiNoteHandle? updateNote,
  }) async {
    final ImmersionMineAttempt attempt = await mineImmersionPayload(
      payload,
      repo: repo,
      updateNote: updateNote,
      settings: immersionMiningMediaSettingsOf(
        _view?.prefs ?? _assembly._prefs,
      ),
    );
    return switch (attempt) {
      ImmersionMineLanded(:final MineOutcome outcome) =>
        remoteMineResultFromOutcome(outcome),
      ImmersionMineAborted() => remoteMineError(
        attempt.logSource,
        attempt.reason,
        detail: attempt.detail,
        error: attempt.error,
        stackTrace: attempt.stackTrace,
        errorKind: attempt.errorKind,
        mediaUnavailable: attempt.mediaUnavailable,
      ),
    };
  }

  @override
  void recordHistory(DictionarySearchResult result) {
    // spec 2026-12-11「实现契约 B」：对端（浏览器扩展）请求记历史 = 那边的用户查了这个词。对端弹窗开了多久这边
    // 不知道，停留记 0；对端是网页阅读，来源记「别的入口」。
    unawaited(
      LookupEventRecorder.instance.recordInstant(
        source: SrsLookupSource.other,
        result: result,
      ),
    );
    _assembly._mediaHistory.addToSearchHistory(
      historyKey: DictionaryMediaType.instance.uniqueKey,
      searchTerm: result.searchTerm,
    );
    _assembly._dictRepo.addHistoryResult(
      result,
      _assembly._prefs.maximumDictionaryHistoryItems,
    );
  }

  @override
  Future<LookupOutcome> lookup(LookupQuery query) async {
    // App 当 host 时请求方的词典选择一定生效（[_requesterFilters]），回执据此报告。
    final bool configApplied = query.dictionaryConfig != null;
    if (query.popupOnly) {
      return LookupOutcome(
        popup: await _searchDictionaryPopup(query),
        dictionaryConfigApplied: configApplied,
      );
    }
    return LookupOutcome(
      result: await _searchDictionary(query),
      dictionaryConfigApplied: configApplied,
    );
  }

  /// 请求方的词典选择 [config] 套在本机（或请求方所选配置视图）的过滤上；null = 请求
  /// 没带选择，按原过滤。
  DictionarySelection? _requesterFilters(
    RemoteLookupDictionaryConfig? config,
  ) => config == null
      ? null
      : (_view?.lookupFilters ?? _assembly._dictRepo.lookupFilters)
            .forRequester(excluded: config.excluded, order: config.order);

  /// 完整结果。[LookupQuery.language] / `chineseScriptVariants` / `rubySpans` /
  /// `dictionaryConfig` 为缺省值时按本机当前设置；清洗、对齐与缓存键由
  /// [DictionaryLookupService.lookupForRequester] 负责。
  Future<DictionarySearchResult?> _searchDictionary(LookupQuery query) async {
    // 浏览器 Shift 与 Side Panel 都会在同一词上反复落点。禁用结果缓存会在 FFI
    // 原始结果已命中时仍重复构造 DictionaryEntry 和 popupJson（冷后每次仍需数十
    // 毫秒）；词典/排序/隐藏项设置的所有写路径都会统一清该缓存，因此这里安全复用。
    // 一律走 [DictionaryLookupService.lookupForRequester]，不走 [DictionaryLookupService.lookup]：后者
    // 是本机查词入口，会叠上本机打开作品的作品级配置（[WorkProfileScope.lookupView]，
    // 反馈 kEFPY4cuKZ）。替对端查词只按请求方所选配置的视图（反馈 biLEesNqWb）查，
    // 没选配置（[_view] 为 null）就按 App 的 live 设置——带不带 language 都是同一套词典。
    final DictionarySearchResult source = await _assembly._dictionaryLookup
        .lookupForRequester(
          query,
          profileView: _view,
          filtersOverride: _requesterFilters(query.dictionaryConfig),
        );
    if (source.entries.isEmpty) return null;
    // scrollPosition 是 DictionarySearchResult 唯一的可变字段。远端传输复用缓存内容，
    // 但不能把本地历史/页面滚动位置的对象别名暴露给远端 record/full-result 调用方。
    return DictionarySearchResult.ofDocument(
      searchTerm: source.searchTerm,
      document: source.document,
      scrollPosition: 0,
    );
  }

  /// 只要弹窗投影的窄结果（浏览器扩展 `popupOnly`，BUG-1525）：与 [_searchDictionary]
  /// 同一套清洗、缓存键与词典选择，后台只投影弹窗 JSON、不物化词条。
  Future<RemoteDictionaryPopupLookup?> _searchDictionaryPopup(
    LookupQuery query,
  ) async {
    final RemoteDictionaryPopupTiming? timing = query.timing;
    final int maximumTerms = query.maxTerms;
    timing?.reset();
    final Stopwatch? serviceWatch = timing == null
        ? null
        : (Stopwatch()..start());
    Stopwatch? startPhase() => timing == null ? null : (Stopwatch()..start());
    int finishPhase(Stopwatch? watch) {
      watch?.stop();
      return watch?.elapsedMicroseconds ?? 0;
    }

    try {
      // 与 DictionaryLookupService.lookup 完全相同的规范化与缓存键；wildcards 当前在本地 FFI
      // 路径没有不同语义，未来若实现本地通配符，须将它纳入两种缓存键。
      final Stopwatch? normalizeWatch = startPhase();
      final PreparedLookupText text = prepareLookupText(
        query.rawTerm,
        rubySpans: query.rubySpans,
      );
      final String searchTerm = text.term;
      if (timing != null) {
        timing.normalizeMicros = finishPhase(normalizeWatch);
      }
      if (text.isBlank) return null;

      final ProfileSettingsView? view = _view;
      final DictionarySelection? requesterFilters = _requesterFilters(
        query.dictionaryConfig,
      );
      final bool simpToTrad = _host.lookupChineseSimpToTradFor(
        query.language,
        prefs: view?.prefs,
        filters: requesterFilters ?? view?.lookupFilters,
        requestedScriptVariants: query.chineseScriptVariants,
      );
      // 与 _searchLocalDictionary 同键：带 ruby 的查询单独成键（无 ruby 后缀为空）；
      // 按配置视图查时带它的命名空间（App 自己的键不变），按请求方词典选择查时再加
      // 它的指纹命名空间。扫描窗口只取一次，键与交给引擎的是同一个值。
      // 按请求方声明的查词语言取出厂窗口（英语 32、其余 16）。
      final int scanLength = _host.lookupScanLengthFor(
        query.language,
        prefs: view?.prefs,
      );
      final String searchCacheKey =
          (view?.lookupCacheNamespace ?? '') +
          DictionaryLookupService.requesterFiltersNamespace(requesterFilters) +
          buildSearchCacheKey(
            term: searchTerm,
            maxTerms: maximumTerms,
            maxResults: maximumTerms,
            scanLength: scanLength,
            chineseSimpToTrad: simpToTrad,
          ) +
          rubySpansCacheSuffix(text.rubySpans);
      final Stopwatch? popupCacheWatch = startPhase();
      final DictionaryPopupCacheEntry? cachedPopup = _assembly._dictRepo
          .getCachedPopupSearch(searchCacheKey);
      if (timing != null) {
        timing.popupCacheMicros = finishPhase(popupCacheWatch);
      }
      if (cachedPopup != null) {
        if (timing != null) timing.cache = 'popup';
        return RemoteDictionaryPopupLookup(
          popupJson: cachedPopup.popupJson,
          bestLength: cachedPopup.bestLength,
        );
      }

      // App 内刚查过同一个词时直接复用完整结果；这里不复制 entries，也不触碰唯一可变的
      // scrollPosition。把紧凑快照写入专用 LRU，后续扩展请求不再依赖完整结果常驻。
      final Stopwatch? fullCacheWatch = startPhase();
      final DictionarySearchResult? cachedFull = _assembly._dictRepo
          .getCachedSearch(searchCacheKey);
      if (timing != null) {
        timing.fullCacheMicros = finishPhase(fullCacheWatch);
      }
      if (cachedFull != null && cachedFull.entries.isNotEmpty) {
        if (timing != null) timing.cache = 'full';
        final DictionaryPopupCacheEntry entry = (
          popupJson: cachedFull.document.toPopupJson(),
          bestLength: cachedFull.bestLength,
        );
        _assembly._dictRepo.cachePopupSearch(searchCacheKey, entry);
        return RemoteDictionaryPopupLookup(
          popupJson: entry.popupJson,
          bestLength: entry.bestLength,
        );
      }

      // 词典引擎 isolate 只做 popupOnly：原始结果（后台缓存键带上限 maximumTerms，
      // BUG-1307）→ 结果文档的弹窗投影，不物化 DictionaryEntry（BUG-1525）。
      final DictionarySelection filters =
          requesterFilters ??
          view?.lookupFilters ??
          _assembly._dictRepo.lookupFilters;
      final int cacheEpoch = _assembly._dictRepo.resultsCacheEpoch;
      final FushiLookupOutcome? outcome = await runLocalLookup(
        text: text,
        maxTerms: maximumTerms,
        selection: filters,
        chineseSimpToTrad: simpToTrad,
        popupOnly: true,
        scanLength: scanLength,
        ffiCacheMaxBytes: _assembly._dictRepo.ffiLookupCacheBudgetBytes,
      );
      if (timing != null && outcome != null) {
        if (outcome.ffiCacheHit) timing.cache = 'ffi';
        timing.ffiCacheMicros = outcome.ffiCacheMicros;
        timing.ffiLookupMicros = outcome.ffiLookupMicros;
        timing.popupJsonMicros = outcome.buildMicros;
      }
      final String? popupJson = outcome?.popupJson;
      if (popupJson == null) return null;
      final int bestLength = outcome!.bestLength;
      final DictionaryPopupCacheEntry entry = (
        popupJson: popupJson,
        bestLength: bestLength,
      );
      if (_assembly._dictRepo.resultsCacheEpoch == cacheEpoch) {
        _assembly._dictRepo.cachePopupSearch(searchCacheKey, entry);
      }
      return RemoteDictionaryPopupLookup(
        popupJson: entry.popupJson,
        bestLength: entry.bestLength,
      );
    } finally {
      if (timing != null) {
        timing.serviceTotalMicros = finishPhase(serviceWatch);
      }
    }
  }

  @override
  Future<RemoteAudioLookup?> lookupAudio(WordAudioRequest request) async {
    // TODO-1335 ②：与 app 内查词弹窗同一条 resolveLookupAudioUrl 全源解析（本地库 +
    // fushiRemote + 远程 URL 模板），而非只查本地库——否则仅配了远程发音源（jpod/forvo）
    // 的用户在扩展/远端查词弹窗里恒无单词音频。解析结果可能是本地文件路径或远程 http(s)
    // URL，remoteAudioLookupFromResolvedUrl 统一归一成字节（远程下载、本地读文件），仍经
    // 本地短命 token 播放。
    // 词条上下文（含词典名）原样交给解析：扩展所选配置的词典决定 TTS 兜底的语言
    // （BUG-5946）。
    final String? resolved = await resolveLookupAudioUrl(
      _host,
      request,
      profileView: _view,
    );
    return remoteAudioLookupFromResolvedUrl(
      resolved,
      downloadRemote: _downloadRemoteAudioBytes,
      loadLocalFile: _readLocalAudioBytes,
    );
  }

  /// 「选择音频源」菜单（浏览器扩展 / 远端弹窗经 `/api/lookup/audio/list`）：与
  /// app 内弹窗同一份 [listLookupAudioCandidates]，每项再按 [lookupAudio] 的同一
  /// 归一化取回字节（本机短命 token 播放）。并发下载、上限 12 项——远端列表型源
  /// 一个词可能给出几十条录音，菜单只需要够挑。取不回字节的候选直接略过。
  @override
  Future<List<RemoteAudioChoice>> listAudio(WordAudioRequest request) async {
    final List<WordAudioCandidate> candidates =
        (await listLookupAudioCandidates(
          _host,
          request,
          profileView: _view,
        )).take(12).toList(growable: false);
    final List<RemoteAudioLookup?> audios =
        await Future.wait(<Future<RemoteAudioLookup?>>[
          for (final WordAudioCandidate c in candidates)
            remoteAudioLookupFromResolvedUrl(
              c.ref,
              downloadRemote: _downloadRemoteAudioBytes,
              loadLocalFile: _readLocalAudioBytes,
            ),
        ]);
    final List<RemoteAudioChoice> choices = <RemoteAudioChoice>[
      for (int i = 0; i < candidates.length; i++)
        if (audios[i] != null)
          RemoteAudioChoice(
            name: lookupAudioSourceDisplayName(candidates[i].source),
            variant: candidates[i].variant,
            audio: audios[i]!,
            choice: candidates[i].choiceRef,
          ),
    ];
    if (choices.isNotEmpty) return choices;
    // 与单击 ♪（[lookupAudio] → resolveLookupAudioUrl）同一兜底：已配置源一条都没
    // 给出时补上 TTS 兜底声音，与 app 内弹窗菜单（listWordAudioWebViewChoices）一致
    // （BUG-5944）。
    final RemoteAudioLookup? tts = await remoteAudioLookupFromResolvedUrl(
      await synthesizeLookupTtsFallback(_host, request, profileView: _view),
      downloadRemote: _downloadRemoteAudioBytes,
      loadLocalFile: _readLocalAudioBytes,
    );
    return <RemoteAudioChoice>[
      if (tts != null)
        RemoteAudioChoice(
          name: t.models_tts_fallback_voice,
          variant: '',
          audio: tts,
        ),
    ];
  }

  /// 解析结果是本机文件路径时读出字节（文件已不在 → null，候选略过）。
  static Future<Uint8List?> _readLocalAudioBytes(String filePath) async {
    final File audioFile = File(filePath);
    if (!audioFile.existsSync()) return null;
    return audioFile.readAsBytes();
  }

  /// TODO-1335 ②：服务端下载远程发音源字节（Forvo/jpod/fushiRemote 解析出的 http(s)
  /// URL）。复用 AppModel 的 keep-alive http client；失败写错误日志并回 null（弹窗降级为
  /// 无音频，绝不抛断查词）。
  Future<RemoteAudioLookup?> _downloadRemoteAudioBytes(Uri uri) async {
    try {
      final http.Response resp = await _assembly._remoteAudioClient
          .get(uri)
          .timeout(kRemoteAudioReceiveTimeout);
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return null;
      return RemoteAudioLookup(
        bytes: resp.bodyBytes,
        contentType: remoteAudioContentTypeFromResponse(
          uri,
          resp.headers['content-type'],
        ),
      );
    } catch (e, st) {
      ErrorLogService.instance.log('lookupAudio.downloadRemote', e, st);
      return null;
    }
  }
}
