part of '../sync_host_assembly.dart';

/// 批量 YouTube 制卡的流解析器（进程级：TTL 缓存跨 mineImmersion 调用共享，一场「生成全部」
/// 同一视频只解析一次流）。放 top-level 而非实例字段，是因 [_HostRemoteLookupService]
/// 是 const 构造，无法挂非 const 的可变缓存字段。
final YoutubeClipMiner _youtubeClipMiner = YoutubeClipMiner();

/// 同上，bilibili 那条的流解析器（同样是进程级 TTL 缓存）。
final BilibiliClipMiner _bilibiliClipMiner = BilibiliClipMiner();

class _HostRemoteLookupService
    implements
        FushiRemoteLookupService,
        FushiRemoteAudioListService,
        FushiRemoteMiningService,
        FushiRemoteMiningTargetService,
        FushiRemoteDuplicatePolicyService,
        FushiRemoteSourceNoteService,
        FushiRemoteHistoryService {
  const _HostRemoteLookupService(this._assembly, [this._view]);

  final SyncHostAssembly _assembly;

  SyncHostContext get _host => _assembly._context;

  /// 反馈 biLEesNqWb：浏览器扩展所选的非激活配置的只读设置视图；null = 按 App 当前
  /// 生效的设置（互联对端 / 未选配置的扩展请求，行为与引入前一致）。
  final ProfileSettingsView? _view;

  /// 替对端 / 扩展制卡、查重、读写出处笔记、在 Anki 中打开用的仓库。
  BaseAnkiRepository get _miningRepository {
    final ProfileSettingsView? view = _view;
    return view == null
        ? _host.hostMiningAnkiRepository
        : _assembly.hostMiningRepositoryForView(view);
  }

  // 制卡媒体偏好：有视图读视图，否则走 AppModel 的公开 getter（测试替身覆写的面）。
  MiningAnimatedFormat get _videoMiningAnimatedFormat =>
      _view?.prefs.videoMiningAnimatedFormat ??
      _assembly._prefs.videoMiningAnimatedFormat;
  int get _miningImageQuality =>
      _view?.prefs.miningImageQuality ?? _assembly._prefs.miningImageQuality;
  int get _miningAudioQuality =>
      _view?.prefs.miningAudioQuality ?? _assembly._prefs.miningAudioQuality;
  // 句子音频格式：选择跟随远端视图的偏好，可用性按本机（真正编码的这一端）的 ffmpeg 判。
  SentenceAudioFormat get _miningAudioFormat =>
      _view?.prefs.miningAudioFormat ?? _assembly._prefs.miningAudioFormat;
  VideoMiningImageMode get _videoMiningImageMode =>
      _view?.prefs.videoMiningImageMode ??
      _assembly._prefs.videoMiningImageMode;
  MiningStillFormat get _videoMiningStillFormat =>
      _view?.prefs.videoMiningStillFormat ??
      _assembly._prefs.videoMiningStillFormat;
  MiningClipFormat get _videoMiningClipFormat =>
      _view?.prefs.videoMiningClipFormat ??
      _assembly._prefs.videoMiningClipFormat;

  @override
  Future<RemoteMineResult> mineEntry({
    required Map<String, String> fields,
    required String sentence,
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
      context: AnkiMiningContext(sentence: sentence),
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
        '服务端制卡失败',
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
  }) async {
    if (_view != null) {
      return RemoteMineLanding(
        await mineEntry(fields: fields, sentence: sentence),
      );
    }
    // BUG-2190：外字字节先落缓存（同 [mineEntry]）。
    await writeDictionaryMediaCache(fields['dictionaryMedia'] ?? '');
    return _assembly.hostRemoteMiningTargets.mine(
      target,
      rawPayloadJson: jsonEncode(fields),
      context: AnkiMiningContext(sentence: sentence),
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
        (String raw, AnkiMiningContext context) => _assembly
            .hostRemoteMiningTargets
            .mine(target, rawPayloadJson: raw, context: context),
        // 同 [_withForwardedMiningContext]：客户端搬不来字节的插图由本机词典补齐。
        writeHostDictionaryMedia: writeDictionaryMediaCache,
      );
    } on NativeLibraryUnavailableError {
      rethrow;
    } catch (e, st) {
      return RemoteMineLanding(
        remoteMineError(
          'Anki.mineForwarded',
          '服务端制卡失败',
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
  }) => _miningRepository.patchSourceNote(original: original, fields: fields);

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
    final BaseAnkiRepository repo = _miningRepository;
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

  @override
  Future<RemoteMineResult> mineImmersion(ImmersionMinePayload payload) async {
    final ProfileSettingsView? view = _view;
    if (view == null) return _mineImmersion(payload);
    // 动图「只播一次」由引擎 IO 层经进程级读取器取偏好；按视图制卡时用 zone 值把视图里的
    // 那一项带下去（[kMiningAnimatedPlayOnceZoneKey]），不改进程级读取器。
    return runZoned(
      () => _mineImmersion(payload),
      zoneValues: <Object, Object>{
        kMiningAnimatedPlayOnceZoneKey: view.prefs.miningAnimatedPlayOnce,
      },
    );
  }

  Future<RemoteMineResult> _mineImmersion(ImmersionMinePayload payload) async {
    // BUG-2190：同 [mineEntry]——外字字节先落缓存，三条沉浸分支最终都走 repo 渲染。
    await writeDictionaryMediaCache(payload.fields['dictionaryMedia'] ?? '');
    final BaseAnkiRepository repo = _miningRepository;
    // 远端制卡（浏览器扩展的 YouTube / Netflix）语义上就是视频制卡，读同一条动图格式
    // 偏好。BUG-1330：这里过去既不传 format 给 resolve、也不传 animatedFormat 给引擎，
    // 用户拍板的 AVIF 默认在扩展这条链路上完全没落地（恒出 GIF）。
    final MiningAnimatedFormat animatedFormat = _videoMiningAnimatedFormat;
    final MiningMediaCompression compression = MiningMediaCompression.resolve(
      imageTier: _miningImageQuality,
      audioTier: _miningAudioQuality,
      audioFormat: _miningAudioFormat,
      // 顶格档的动图参数随格式变（AVIF 24fps/1440px、GIF/WebP 12fps/960px）。format 与
      // 下面透传给编码侧的格式**必须是同一个值**：只传其一就是「格式与参数不成对」——
      // 把 AVIF 的顶格档参数喂给 GIF 编码器正是 BUG-1039。
      format: animatedFormat,
    );
    // 本次覆盖项（「高级制卡」/ 制卡按钮方案：不要音频、不要图片、打码、图片方式），三条
    // 分支都按它出卡。与本机视频页同一个解析口；此前这里从不读，「不要图片 / 不要音频」
    // 在扩展、手机遥控、网页视频、app 内浏览器上一律不生效。
    final VideoMiningMediaChoice media = resolveVideoMiningMediaChoice(
      preferred: _videoMiningImageMode,
      overrides: MiningRequestOverrides.readFrom(payload.fields),
    );
    // 优先级 0（YouTube，非 DRM）：有 videoId + 视频时间窗 → 从真实视频流精确裁，不录屏/不回放。
    // 复用应用内播放器已验证的引擎（mediaSource=挖矿流，audioSource=分离音频流或 null）。
    if (payload.youtubeVideoId != null &&
        payload.clipStartMs != null &&
        payload.clipEndMs != null) {
      // 零/负长度窗（字幕时间异常）→ 直接失败，不出无声/无 GIF 的静帧卡：服务端 YouTube 路径无
      // stillFallback，且 requireAudio 在 hasRange=false 时不会中止 → 否则静默降级成坏卡。
      if (payload.clipEndMs! <= payload.clipStartMs!) {
        return remoteMineError(
          'Anki.mineImmersion.youtube',
          'YouTube 字幕时间窗无效（零/负长度），未制卡',
          detail:
              'clip window <= 0 '
              '(${payload.clipStartMs}..${payload.clipEndMs})',
          // 同一请求重发仍是同一个无效时间窗。
          errorKind: RemoteMineErrorKind.permanent,
        );
      }
      final YoutubeClipRequest yt;
      try {
        yt = await _youtubeClipMiner.buildRequest(
          videoId: payload.youtubeVideoId!,
          startMs: payload.clipStartMs!,
          endMs: payload.clipEndMs!,
          fields: payload.fields,
          sentence: payload.sentence,
          cueSentence: payload.cueSentence,
          documentTitle: payload.documentTitle,
        );
      } catch (e, st) {
        // resolveYoutubeSource 会抛 TimeoutException / 视频不可用等；两个 server 的 /api/mine
        // 只 catch FormatException，这里不兜住会 500 整张卡。收敛成干净的 MineResult.error。
        // TODO-1303：不再只 debugPrint 进黑洞——写进错误日志并回带诊断。
        return remoteMineError(
          'Anki.mineImmersion.youtube',
          'YouTube 视频流解析失败，未制卡',
          detail: 'resolve failed: $e',
          error: e,
          stackTrace: st,
          errorKind: youtubeMineResolveErrorKind(e),
          mediaUnavailable: true,
        );
      }
      final ImmersionMiningResult ytRes = await ImmersionMiningEngine().mine(
        ImmersionMiningRequest(
          fields: yt.fields,
          mediaSource: yt.mediaSource,
          audioSource: yt.audioSource,
          clipStartMs: yt.clipStartMs,
          clipEndMs: yt.clipEndMs,
          sentence: yt.sentence,
          cueSentence: yt.cueSentence,
          subtitleTracks: payload.subtitleTracks,
          documentTitle: yt.documentTitle ?? 'YouTube',
          sourceUrl: payload.sourceUrl,
          source: AnkiMiningSource.video,
          // YouTube 有音频源 → 缺音频即失败（与应用内一致），不出无声卡。
          requireAudio: true,
          // 与上面 resolve 的 format 同值：引擎按它选编码器 + 输出扩展名 + 降级链。
          animatedFormat: animatedFormat,
          // TODO-2519(2a)：动图 vs 静态帧偏好与格式偏好同源同链路，过去只透传了格式，
          // 用户选「字幕开头截图 / 制卡时截图」在 YouTube 这条路上恒被吞成动图。
          // 服务端路径无 stillFallback（拿不到当前解码帧），两种静态模式都落到引擎的
          // tryStartFrame（immersion_mining_engine.dart:311-318 的排列本就互为兜底）
          // → 静态模式根本不进 extractAnimatedClipWithFallback，不存在 BUG-1039 那种
          // 「格式与编码参数不成对」的风险：静态帧压根不吃 gifFps/gifWidth。
          imageMode: media.imageMode,
          omitAudio: media.omitAudio,
          omitCover: media.omitCover,
          coverMosaic: media.coverMosaic,
          // 静图编码格式（默认 JPG）：服务端路径的两种静态档都落到引擎
          // tryStartFrame，抽帧按它选编码器与扩展名，失败退回 JPG。
          stillFormat: _videoMiningStillFormat,
          // 音画同步片段格式：远端画面流 + 本地裁好的句子音频合成一个片段。
          clipFormat: _videoMiningClipFormat,
        ),
        compression: compression,
        tempDir: scratchSessionDirectory().path,
        repo: repo,
        // GIF/音频抽取失败摘要写日志，便于排查「没 gif / 只有图片」。
        // TODO-1303：GIF/音频抽取摘要进诊断日志（可导出、不计入用户错误计数）。
        onFailure: (String s) => ErrorLogService.instance.logDiagnostic(
          'Anki.mineImmersion.youtube.extract',
          s,
        ),
      );
      if (ytRes.aborted) {
        return remoteMineError(
          'Anki.mineImmersion.youtube',
          youtubeMineAbortMessage(ytRes.abortReason),
          detail: ytRes.abortReason,
          mediaUnavailable: true,
        );
      }
      return remoteMineResultFromOutcome(ytRes.outcome! as MineOutcome);
    }
    // 优先级 0'（通用可裁流，目前 bilibili）：非 DRM 站点，句子音频从**原始音轨**按时间窗裁，
    // 不录屏、不录音、不回放。与上面 YouTube 那条同一范式，两点不同都已实测：
    //   · 封面不从流里抽——扩展已经在页面里取到了**当前解码帧**（原始分辨率、无弹幕/UI/字幕层，
    //     见 `frame-capture.js`），比服务端再解析一路视频轨更准（那还会撞上「未登录只拿得到
    //     480P 视频轨」），所以这里 mediaSource 留空，只解析音轨。
    //   · 不需要 range 物化（那是 googlevideo 限速的专属绕行），见
    //     `audioSourceNeedsRangeMaterialization`。
    //
    // 番剧（PGC，`/bangumi/play/ep<id>`）与稿件同一范式，只是**音轨直链由扩展在页面主世界里
    // 解析**后随请求回传：番剧的 `pgc/player/web/playurl` 大会员内容必须带 SESSDATA，服务端是
    // 匿名请求拿不到（扩展侧 `fushiResolveBilibiliPgcPlayurl` 有 CORS 实测）。解析不到时扩展连
    // kind 都不发 → 根本进不到这个分支，行为与改动前逐字一致（照常出卡，无句子音频）。
    final bool isBilibiliPgc =
        payload.clipSourceKind == 'bilibili-pgc' &&
        payload.clipSourcePlayurlBody != null;
    // 反馈 Atbl_kOuZK：稿件的 playurl 也由扩展在页面主世界里取回（带用户自己的会话，
    // 服务端匿名请求会被 B 站风控 HTTP 412）。带了响应体就只挑流、不发网络请求；没带
    // （旧扩展 / 页面里没取到）才由服务端自己解析。
    final bool usePagePlayurl =
        isBilibiliPgc ||
        (payload.clipSourceKind == 'bilibili' &&
            payload.clipSourcePlayurlBody != null);
    if ((payload.clipSourceKind == 'bilibili' || isBilibiliPgc) &&
        payload.clipSourceId != null &&
        payload.clipStartMs != null &&
        payload.clipEndMs != null) {
      // 片段模式（videoClip，默认）在这里拿不到视频轨：浏览器解析器只给音轨、画面是扩展
      // 截的帧。照常出「截图 + 句子音频」卡，不声称同步——videoClip 成了默认值之后，
      // 这里若还像过去那样直接报错，bilibili 网页制卡会对所有没改过设置的人全挂。
      // 零/负长度窗（字幕时间异常）→ 直接失败，不出无声卡：这条路 requireAudio=true，
      // 而 requireAudio 在 hasRange=false 时不会中止 → 否则静默降级成一张只有图的卡。
      if (payload.clipEndMs! <= payload.clipStartMs!) {
        return remoteMineError(
          'Anki.mineImmersion.bilibili',
          'bilibili 字幕时间窗无效（零/负长度），未制卡',
          detail:
              'clip window <= 0 '
              '(${payload.clipStartMs}..${payload.clipEndMs})',
          // 同一请求重发仍是同一个无效时间窗（与 YouTube 那条同一分型）。
          errorKind: RemoteMineErrorKind.permanent,
        );
      }
      final BilibiliClipRequest bi;
      try {
        // 番剧：音轨是扩展在页面里解析好回传的，这里不发任何网络请求（见 buildPgcRequest）。
        // 稿件：服务端自己用 bvid 查 cid 再取 playurl（未登录也拿得到最高档音轨）。
        bi = usePagePlayurl
            ? _bilibiliClipMiner.buildPgcRequest(
                playurlBody: payload.clipSourcePlayurlBody!,
                startMs: payload.clipStartMs!,
                endMs: payload.clipEndMs!,
                fields: payload.fields,
                sentence: payload.sentence,
                cueSentence: payload.cueSentence,
                documentTitle: payload.documentTitle,
              )
            : await _bilibiliClipMiner.buildRequest(
                bvid: payload.clipSourceId!,
                page: payload.clipSourcePart ?? 1,
                startMs: payload.clipStartMs!,
                endMs: payload.clipEndMs!,
                fields: payload.fields,
                sentence: payload.sentence,
                cueSentence: payload.cueSentence,
                documentTitle: payload.documentTitle,
              );
      } catch (e, st) {
        // 视频不可用 / 无 DASH 音轨 / 网络失败都抛 StateError 或 IO 异常；两个 server 的
        // /api/mine 只 catch FormatException，这里不兜住会 500 整张卡。
        return remoteMineError(
          'Anki.mineImmersion.bilibili',
          // 反馈 Atbl_kOuZK：412 = B 站风控拦了服务端的匿名请求。走到这里说明扩展没在页面
          // 里取到 playurl（旧扩展 / 页面注入失败），单独说清楚，别和「视频不可用」混在一起。
          e is BilibiliApiHttpException && e.statusCode == 412
              ? 'bilibili 拒绝了匿名请求（HTTP 412 风控），未制卡。请把浏览器扩展更新到最新版本后重试'
              : 'bilibili 视频流解析失败，未制卡',
          detail: 'resolve failed: $e',
          error: e,
          stackTrace: st,
          mediaUnavailable: true,
        );
      }
      final ImmersionMiningResult biRes = await ImmersionMiningEngine().mine(
        ImmersionMiningRequest(
          fields: bi.fields,
          // 只解析音轨：封面走 providedCoverBytes（扩展的解码帧）。
          mediaSource: null,
          audioSource: bi.audioSource,
          // B 站 CDN 防盗链：流解析层声明的 Referer 随请求下发给 ffmpeg，不靠按 host 猜
          // （PCDN 域名会轮换，白名单漏一个就 403 → required audio missing）。
          mediaSourceHttpHeaders: bi.httpHeaders,
          clipStartMs: bi.clipStartMs,
          clipEndMs: bi.clipEndMs,
          sentence: bi.sentence,
          cueSentence: bi.cueSentence,
          subtitleTracks: payload.subtitleTracks,
          documentTitle: bi.documentTitle,
          sourceUrl: payload.sourceUrl,
          source: AnkiMiningSource.video,
          providedCoverBytes: payload.screenshotBytes,
          // 与 buildImmersionRequest 的非 Netflix 来源同名：媒体库里一眼看得出这张图
          // 是网页解码帧那条路来的。字节由扩展直接给、不经我们编码，恒 JPEG。
          providedCoverName: payload.screenshotBytes == null
              ? null
              : 'web_shot.jpg',
          // 有真实音频源 → 缺音频即失败（与 YouTube、app 内一致），不出无声卡。
          requireAudio: true,
          omitAudio: media.omitAudio,
          omitCover: media.omitCover,
          coverMosaic: media.coverMosaic,
          // 这里**不**下发动图格式与「动图 vs 静态帧」偏好，不是漏了：这条路
          // mediaSource 恒为 null（封面走扩展的解码帧字节），于是引擎里那三个封面来源
          // 闭包全部前置守卫失败——抽动图与抽起点帧都要求有 src，抽当前帧要求
          // stillFallback（服务端路径没有前台播放器）。加上 providedCoverBytes 非空时
          // 引擎在 `if (coverPath == null)` 之前就已把封面写好，那段阶梯整段不被求值。
          // 两个参数无论传什么都到不了任何求值点，传了只会稀释按段切片的源码守卫
          // （守卫用「YouTube 段 → Netflix 锚点」切窗，本段夹在中间，多一份同名字面量
          // 会让「删掉 YouTube 那份真正生效的」照样绿）。
          //
          // stillFormat 相反，**必须**留着：providedCoverBytes 那条短路会按它
          // 归一化编码（immersion_mining_engine.dart 的 cardScreenshotEncodingFor），
          // 用户选的静图格式在这条路上是真生效的。
          stillFormat: _videoMiningStillFormat,
        ),
        compression: compression,
        tempDir: scratchSessionDirectory().path,
        repo: repo,
        onFailure: (String s) => ErrorLogService.instance.logDiagnostic(
          'Anki.mineImmersion.bilibili.extract',
          s,
        ),
      );
      if (biRes.aborted) {
        return remoteMineError(
          'Anki.mineImmersion.bilibili',
          'bilibili 制卡失败：${biRes.abortReason ?? '媒体抽取失败'}',
          detail: biRes.abortReason,
          mediaUnavailable: true,
        );
      }
      return remoteMineResultFromOutcome(biRes.outcome! as MineOutcome);
    }
    // 捕获来源优先级（Netflix GIF）：① 扩展在播放中录到的字幕片段 webm → ffmpeg 转 GIF+音频
    // （唯一不回放的 Netflix GIF 路径，需用户关硬件加速才非黑）；② 后台软解 native 实例（未建
    // 时返 error）；③ 都没有 → 用 2A 截图字节组卡（buildImmersionRequest 内降级）。
    // 录片段还是录动图由**目标模板**决定（[resolveTargetMiningImageMode]）：模板不原样
    // 渲染图片字段时同步片段卡什么都显示不出来。必须在下面的转码之前求值；没录到
    // 片段的来源出不了同步片段，不必问模板。
    final VideoMiningImageMode imageMode = payload.clipBytes == null
        ? media.imageMode
        : await resolveTargetMiningImageMode(media.imageMode, repo: repo);
    ImmersionCaptureResult cap = const ImmersionCaptureResult(error: 'skip');
    if (payload.clipBytes != null) {
      // Netflix 批量录制的片段边界即句子边界（seek 到句首 → 录到字幕变化停），整段转码 [0,时长]。
      // 扩展 mineClip 不发段内窗/gifEnd（批量回放全自动、无查词交互、无鼠标/弹窗）→ 无从也无须裁段内窗（V16#4）。
      final int clipDurationMs = payload.clipDurationMs ?? 6000;
      // BUG-1416：动图 vs 静态帧偏好在 Netflix 这条路上过去被结构性吞掉——buildImmersionRequest
      // 恒给 providedCoverBytes，引擎的 imageMode 阶梯（immersion_mining_engine.dart 的
      // `if (coverPath == null)`）根本不会被求值。故必须在**产字节这一层**就按偏好分流。
      final ClipStillTarget? stillTarget = resolveClipStillTarget(
        imageMode: imageMode,
        clipAnchorMs: payload.clipAnchorMs,
        cueStartMs: payload.cueStartMs,
        mineAtMs: payload.mineAtMs,
        durationMs: clipDurationMs,
      );
      if (stillTarget != null) {
        // 偏移误差在真机上可观测，而不是靠猜：锚点不确定度由扩展在 beginClip 前后实测下发。
        ErrorLogService.instance.logDiagnostic(
          'Anki.mineImmersion.netflix.still',
          'imageMode=${imageMode.wireName} '
              'offsetMs=${stillTarget.offsetMs} exact=${stillTarget.exact} '
              'anchorMs=${payload.clipAnchorMs} '
              'anchorUncertaintyMs=${payload.clipAnchorUncertaintyMs} '
              'mineAtMs=${payload.mineAtMs} cueStartMs=${payload.cueStartMs}',
        );
      }
      cap = await transcodeClipToCapture(
        payload.clipBytes!,
        imageMode: imageMode,
        durationMs: clipDurationMs,
        compression: compression,
        tempDir: scratchSessionDirectory().path,
        // 与上面 resolve 的 format 同值：转码按它选编码器 + 输出扩展名 + 降级链，
        // 实际产出格式经 ImmersionCaptureResult.animatedFormat 回传给封面文件名。
        format: animatedFormat,
        // 静帧档的编码格式（默认 JPG）：同样选编码器 + 输出扩展名 + 降级链，
        // 实际产出格式经 ImmersionCaptureResult.stillFormat 回传给封面文件名。
        stillFormat: _videoMiningStillFormat,
        // 音画同步片段格式（片段模式时）：实际产出格式经 ImmersionCaptureResult.clipFormat
        // 回传给封面文件名，扩展名决定卡片上内嵌还是原生播放。
        clipFormat: _videoMiningClipFormat,
        stillTarget: stillTarget,
        // BUG-2192：裁掉录屏片段四周的播放器黑底（扩展按 <video> 几何给的比例矩形）。
        crop: payload.clipCrop,
      );
    } else if (payload.netflixVideoId != null &&
        payload.clipStartMs != null &&
        payload.clipEndMs != null) {
      cap = await ImmersionCaptureChannel.capture(
        netflixVideoId: payload.netflixVideoId!,
        clipStartMs: payload.clipStartMs!,
        clipEndMs: payload.clipEndMs!,
      );
    }
    // 片段模式下**录到了**片段却没导出同步视频，才是真失败（录制有声、导出坏了），
    // 报错而不是悄悄降级成动图。没录到片段的来源（后台软解动图 / 2A 截图）没有视频可
    // 同步，由 buildImmersionRequest 照常用手上的封面出卡——片段模式是默认值，不能让
    // 这些来源整体报错。
    if (imageMode == VideoMiningImageMode.videoClip &&
        payload.clipBytes != null &&
        (!cap.ok || !cap.coverIsVideo || cap.gifBytes == null)) {
      return remoteMineError(
        'Anki.mineImmersion.video',
        '同步视频制卡失败：录制片段未能导出为音画同步视频；请重新录制，或在应用内打开视频后制卡',
        detail: cap.error ?? 'capture did not provide synchronized video',
      );
    }
    // TODO-1303：录制片段（clipBytes）来源本应带音频（Netflix 播放必有音轨）→ audioExpected，
    // 引擎在最终无音频（转码丢音轨）时中止而非静默出无声卡；2A 截图 / 后台软解不可用 → 不强求
    // （截图卡本就无音频不算失败）。
    final bool audioExpected = payload.clipBytes != null;
    final ImmersionMiningResult res = await ImmersionMiningEngine().mine(
      buildImmersionRequest(
        payload,
        cap,
        audioExpected: audioExpected,
        imageMode: imageMode,
        omitAudio: media.omitAudio,
        omitCover: media.omitCover,
        coverMosaic: media.coverMosaic,
      ),
      compression: compression,
      tempDir: scratchSessionDirectory().path,
      repo: repo,
    );
    if (res.aborted) {
      // 来源标签取与封面命名同一个判据（[immersionPayloadFromNetflix]），不再硬编码
      // Netflix：这条兜底路同时服务 primevideo / hulu.jp / tver.jp / bilibili.tv 等
      // （manifest 已纳入、无 clipSource → 立即出卡），它们失败时看到「Netflix 制卡失败」
      // 是错的事实。
      final bool fromNetflix = immersionPayloadFromNetflix(payload);
      return remoteMineError(
        fromNetflix ? 'Anki.mineImmersion.netflix' : 'Anki.mineImmersion.web',
        '${fromNetflix ? 'Netflix' : '网页视频'} 制卡失败：'
        '${res.abortReason ?? '媒体抽取失败'}',
        detail: res.abortReason,
      );
    }
    return remoteMineResultFromOutcome(res.outcome! as MineOutcome);
  }

  @override
  void recordHistory(DictionarySearchResult result) {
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
      final int scanLength = FushiDicts.scanLength;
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
