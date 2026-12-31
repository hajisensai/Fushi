// GENERATED-NOTE: extracted from reader_fushi_page.dart (TODO-589 batch2).
part of '../reader_fushi_page.dart';

/// 在「制卡」被按下时取值。即使刷新音源、等操作单或排队期间又查了别的词，
/// 也不再回读选区、草稿、播放位置或回看目标。
typedef _ReaderMiningInputs = ({
  BaseAnkiRepository repo,
  SourceReviewSession? review,
  String sentence,
  ({String furigana, String reading}) ruby,
  String? coverPath,
  String snapshotCueSentence,
  int? snapshotSentenceOffset,
  int? snapshotCharPosition,
  AudioPlaybackRange? sourceAudioRange,
  CardSourceLink? sourceLink,
  AudiobookPlayerController? player,
  AudioCue? cue,
  double? sentenceAudioTempo,
  double? sentenceAudioGainDb,
});

class _ReaderMiningHandoff extends AdvancedMiningSubmission {
  _ReaderMiningHandoff(super.isCurrent, this.capture);
  final _ReaderMiningInputs Function(MiningRequestOverrides? overrides) capture;
  late final _ReaderMiningInputs inputs;

  @override
  void begin(MiningRequestOverrides overrides) {
    super.begin(overrides);
    inputs = capture(overrides);
  }
}

extension _ReaderMining on _ReaderFushiPageState {
  _ReaderMiningInputs _captureMiningInputs(MiningRequestOverrides? overrides) {
    final PreferencesRepository prefs = appModel.prefsRepo;
    final String currentSentence =
        appModel.currentMediaSource?.currentSentence.text ?? '';
    // TODO-270 F/G「查词窗口多句合一制卡」(乙方案)：把已累积的草稿句 + 当前句合成一段
    // 写入卡片 sentence 字段；草稿为空时等价于原来的单句（joinMinedSentences 单句
    // 直接 trim 返回）。音频区间同理合并（跨章/跨音频文件退化为只合文本）。
    final String sentence = _mining.draft.composeText(currentSentence);
    final ({String furigana, String reading}) ruby = _mining.draft.composeRuby(
      currentSentence,
      _selection.rubyForSentence(currentSentence),
    );

    // TODO-1388 / BUG-703：制卡封面解析必须与书架网格 (_resolveCoverUrl) 对称。
    // 旧逻辑只有裸 File(p.join(_session.extractDir!, coverHref)).existsSync()，对大小写不
    // 敏感。coverHref 在大小写不敏感宿主 (Windows/macOS) 导入时被 p.canonicalize
    // 小写化 (epub_parser _itemRelHref)，解压文件却保留真实大小写 (TODO-739)；书到
    // Android/Linux (大小写敏感 FS) 后裸探测按小写落空 → coverPath=null → 制出的卡
    // 无封面（书架却因 case-insensitive 兜底正常显示）。复用书架同一个兜底
    // (ReaderFushiSource.resolveCoverFilePath) 命中真实文件，让制卡与显示一致。
    // 「高级制卡」选了不要图片：书封就是阅读器卡片唯一的图，整个跳过。
    // BUG-5045：封面与书架字幕书 / 有声书卡同源（[_session.coverFilePath]）——字幕 + 音频
    // 导入的乐曲正文 EPUB 没有 cover-image，封面只在配对 srt_books.cover_path，
    // 以前只看 EPUB，Lapis 的 Picture 一律空。
    final String? coverPath = (overrides?.omitImage ?? false)
        ? null
        : _session.coverFilePath;

    // TODO-644 / BUG-357：在第一个 await（句子音频裁剪，可让出事件循环数百 ms）之前，
    // 把所有「制卡上下文要用」的共享可变成员快照成局部 final。否则在 await 悬挂期间，
    // 第二次查词（`_handleTextSelected` 在其首个 await 前同步改写 currentCueSentence /
    // 选区快照）会把这些成员改成第二个词的值，导致第一张卡的 cue 句 / 加粗
    // 偏移与第二个词错配（或第二次中途清空时丢失）。await 之后一律只读这些局部值，消除
    // 「await 后读可变成员」整类时序漏洞。
    // 扩展上下文后两个句子字段必须对应同一段音频；未扩展时保留原 cue 全文。
    final String snapshotCueSentence = _mining.draft.isEmpty
        ? appModel.currentMediaSource?.currentCueSentence.text ?? ''
        : sentence;
    final int? snapshotSentenceOffset = _selection.sentenceOffset;
    // 同一条快照纪律：制卡位置读的是选区快照的句范围 / 位置机的可信位置，
    // 两个都会被 await 悬挂期间的第二次查词（或一次翻页）改写，必须在这里定格。
    final int? snapshotCharPosition = _miningCharPosition();
    // 来源回看锚点走学习单位口径（与回看的 charAnchor / 落点句标记 / 校验同一把尺子），
    // 不是 [ReaderSelectionController.matchableSpan] 的音频匹配坐标——两套计数不同，混用会让回看高亮整体错位。
    final ({int offset, int length})? sourceRange = _selection.studySpan;
    // 写进卡片的句子音频区间：草稿上下文合并 + 本次起止偏移。CardSourceLink 记的区间
    // 与下面裁音频用的区间必须是**同一个值**（回放跳转与卡上音频对得上），对话框试听
    // 也经同一个 [_miningSentenceAudioClip]（BUG-2196 ②：听到什么就压出什么）。
    final AudioPlaybackRange? sourceAudioRange = _miningSentenceAudioClip(
      startDeltaMs: overrides?.audioStartDeltaMs ?? 0,
      endDeltaMs: overrides?.audioEndDeltaMs ?? 0,
    );
    final String? sourceUid = _session.uid;
    final int sourceOffset =
        sourceRange?.offset ?? _position.state.committed?.charOffset ?? -1;
    final CardSourceLink? sourceLink = sourceUid == null || sourceOffset < 0
        ? null
        : CardSourceLink(
            kind: CardSourceKind.book,
            uid: sourceUid,
            bookKey: widget.bookKey,
            sourceId:
                _mining.review?.link.sourceId ?? CardSourceLink.newSourceId(),
            chapterIndex: _favoriteSectionIndex,
            charOffset: sourceOffset,
            charLength: sourceRange?.length,
            audioFileIndex: sourceAudioRange?.audioFileIndex,
            startMs: sourceAudioRange?.startMs,
            endMs: sourceAudioRange?.endMs,
          );

    // 倍速制卡：开关开着且有声书正以非 1× 播放时，句子音频按同一倍率变速不变调
    // （`-af atempo`），卡片听感与阅读时一致。开关关 / 1× 时 tempo 为 null，走
    // 与现状逐字节相同的参数表（[buildFfmpegAtempoFilter] 对 1.0 返回 null）。
    // 读的是播放器此刻实际的速度而非落库偏好：用户刚拨的倍速、原速重听时的 1× 都照听到的来。
    final double? sentenceAudioTempo = prefs.miningAudioFollowPlaybackSpeed
        ? _audiobook.controller?.actualSpeed
        : null;
    // 句子音频跟随播放音量（d7mXlstcv9）：开关开着时片段整体加上有声书播放器当前
    // 音量滑块的增益（按本平台播放后端的真实音量曲线换算）；关 → null（原始电平）。
    final double? sentenceAudioGainDb = audiobookMiningClipGainDb(
      followPlayback: prefs.miningAudioFollowPlaybackVolume,
      volume: _audiobook.controller?.volume,
      curve: audiobookPlaybackVolumeCurve,
    );
    return (
      repo: ref.read(ankiRepositoryProvider),
      review: _mining.review,
      sentence: sentence,
      ruby: ruby,
      coverPath: coverPath,
      snapshotCueSentence: snapshotCueSentence,
      snapshotSentenceOffset: snapshotSentenceOffset,
      snapshotCharPosition: snapshotCharPosition,
      sourceAudioRange: sourceAudioRange,
      sourceLink: sourceLink,
      player: _audiobook.controller,
      cue: _audiobook.lookupCue,
      sentenceAudioTempo: sentenceAudioTempo,
      sentenceAudioGainDb: sentenceAudioGainDb,
    );
  }

  _ReaderMiningInputs _inputsFor(
    Map<String, String> fields,
    MiningRequestOverrides? overrides,
  ) {
    if (fields is AdvancedMineFields) {
      final AdvancedMiningSubmission handoff = fields.handoff;
      if (handoff is _ReaderMiningHandoff) return handoff.inputs;
    }
    return _captureMiningInputs(overrides);
  }

  /// 只有队首开始抽取媒体和写卡。新建与覆写使用同一份快照。
  Future<({AnkiMiningContext? context, void Function() cleanup})>
  _prepareMiningContext({
    required BaseAnkiRepository repo,
    MiningRequestOverrides? overrides,
    required _ReaderMiningInputs inputs,
    ExistingNoteTarget? into,
  }) async {
    final PreferencesRepository prefs = appModel.prefsRepo;
    final (
      :sentence,
      :ruby,
      :coverPath,
      :snapshotCueSentence,
      :snapshotSentenceOffset,
      :snapshotCharPosition,
      :sourceAudioRange,
      :sourceLink,
      :player,
      :cue,
      :sentenceAudioTempo,
      :sentenceAudioGainDb,
      :review,
      repo: _,
    ) = inputs;
    final Future<bool> wantsSentenceAudioFuture = review != null
        ? review.wantsSentenceAudio(overrides: overrides)
        : repo.wantsSentenceAudio(overrides: overrides, into: into);
    String? sentenceAudioPath;
    Directory? sentenceAudioTempDir;
    bool requestedSentenceAudioClip = false;
    String? sentenceAudioFailure;
    void cleanupSentenceAudioTempDir() {
      if (sentenceAudioTempDir != null && sentenceAudioTempDir.existsSync()) {
        try {
          sentenceAudioTempDir.deleteSync(recursive: true);
        } catch (e, stack) {
          ErrorLogService.instance.log(
            'ReaderFushi.mineEntry.cleanupAudio',
            e,
            stack,
          );
        }
      }
    }

    final List<File>? audioFiles = player?.audioFiles;
    // BUG-172 / TODO-104a: do not gate on `cue != null`. Audiobook cue alignment
    // leaves gaps (titles, captions, alignment misses, chapter edges); a word can
    // land in covered-but-uncued text so `_audiobook.lookupCue` is null, yet the sentence
    // is still spanned by surrounding cues. As long as audio files exist, resolve
    // the range by the sentence span (cue-by-range) instead of silently dropping
    // sentence audio. `miningSentenceAudioRange` returns null when nothing can be
    // derived (no cue and no usable sentence span), so the gate stays honest.
    //
    // TODO-270 F/G：把当前句区间与草稿累积的句子区间合并成「首句起→末句止」。
    // 跨章/跨音频文件时 MiningSentenceDraft.composeAudioRange 返回 null →退化为只
    // 合文本（不静默拼坏音频），并诚实记日志。
    //
    // 「高级制卡」选了不要音频：整块跳过（连「没有句子音频」的提示也不弹——是用户
    // 自己不要的）。
    // 落点没有字段引用 {sentence-audio}（用户没映射、或挖到复习而复习笔记类型不要）：
    // 不抽——抽取要重编码，抽出来也无处可放（反馈 fvCxyVxE9l）。
    final bool wantsSentenceAudio = await wantsSentenceAudioFuture;
    if (audioFiles != null && wantsSentenceAudio) {
      final AudioPlaybackRange? clip = sourceAudioRange;
      if (clip != null &&
          clip.audioFileIndex >= 0 &&
          clip.audioFileIndex < audioFiles.length) {
        requestedSentenceAudioClip = true;
        // 本机书 = 文件路径；流式书 = 服务器文件地址 + 现取的鉴权头（占位文件不存在，
        // 绝不能直接读 `audioFiles[i].path`）。流式书现取鉴权头可能失败（离线 / 令牌
        // 刷新被拒）：句子音频是可选的，失败走下面「句子音频导出失败」的同一条提示，
        // 卡片照常做出来，而不是整张卡一起抛掉。
        AudiobookTrackInput? audioInput;
        try {
          audioInput = await player!.trackInputFor(clip.audioFileIndex);
        } catch (e, stack) {
          ErrorLogService.instance.log(
            'ReaderFushi.mineEntry.trackInput',
            e,
            stack,
          );
          sentenceAudioFailure = e.runtimeType.toString();
        }
        if (audioInput != null) {
          sentenceAudioTempDir = createScratchTempSync(
            'fushi_mine_sentence_audio_',
          );
          // TODO-1650 音频质量档：默认档 0（单声道 64k=现状），更高档立体声 128k/192k。
          // TODO-970：句子音频已全平台统一走 ffmpeg（extractAudioSegment 不再有 Android
          // 原生 Transformer + AacAdtsCueAudioRewriter 特例），两端都吃这个档。
          final MiningMediaCompression mediaCompression =
              MiningMediaCompression.resolve(
                imageTier: prefs.miningImageQuality,
                audioTier: prefs.miningAudioQuality,
                audioFormat: prefs.miningAudioFormat,
              );
          // 句子音频容器与其他制卡链同一规则（[SentenceAudioFormat]）：默认 AAC——iOS 用
          // `.m4a`（AnkiMobile 只自动下载认得的媒体 URL，BUG-644），桌面/Android 用 `.aac`
          // （adts，BUG-460）；用户选了 MP3 且本机 ffmpeg 有 LAME 时 `.mp3`（KVaud-OVEf）。
          final String outputPath = p.join(
            sentenceAudioTempDir.path,
            'sentence.${mediaCompression.audioFormat.extension}',
          );
          sentenceAudioPath = await TtsChannel.instance.extractAudioSegment(
            inputPath: audioInput.input,
            httpHeaders: audioInput.headers,
            startMs: clip.startMs,
            endMs: clip.endMs,
            outputPath: outputPath,
            audioChannels: mediaCompression.audioChannels,
            audioBitrate: mediaCompression.audioBitrate,
            tempo: sentenceAudioTempo,
            gainDb: sentenceAudioGainDb,
            onFailure: (String summary) {
              sentenceAudioFailure = summary;
            },
          );
        }
      } else if (cue == null) {
        // TODO-811 visibility: audio files exist but neither a lookup cue /
        // sentence span nor a mergeable draft range resolved to a cue range (or
        // the draft spans multiple audio files → text-only). The card is still
        // created (sentence audio is optional), but the user must SEE that no
        // sentence audio was attached instead of silently getting an audio-less
        // card. Previously this was a debugPrint-only silent drop — the exact
        // symptom users reported for local audiobooks ("card has no sentence
        // audio"). Surface a toast like the export-failure path, then continue.
        debugPrint(
          '[ReaderFushi] mine: audio present but no sentence-audio range '
          '(lookupCue=null, sentenceRange=${_selection.sentenceRange != null}, '
          'draftSentences=${_mining.draft.length}).',
        );
        FushiToast.showMine(
          msg: t.card_mined_without_sentence_audio,
          status: MineToastStatus.addedWithWarning,
        );
      }
    }

    if (requestedSentenceAudioClip && sentenceAudioPath == null) {
      cleanupSentenceAudioTempDir();
      ErrorLogService.instance.log(
        'ReaderFushi.mineEntry.sentenceAudio',
        sentenceAudioFailure == null
            ? 'sentence audio export failed'
            : 'sentence audio export failed: $sentenceAudioFailure',
        StackTrace.current,
      );
      FushiToast.showMine(
        msg: t.card_export_failed_detail(
          reason: sentenceAudioFailure == null
              ? 'sentence audio export failed'
              : 'sentence audio export failed: $sentenceAudioFailure',
        ),
        status: MineToastStatus.failed,
      );
      return (context: null, cleanup: cleanupSentenceAudioTempDir);
    }

    // 合集名标签（同「自动添加书名到标签」开关）：反查当前书/有声书所属合集名，作独立 tag。
    // 开关关闭或不属任何合集时 null 不追加。DB 反查放此处（_prepareMiningContext 本就 async）。
    final String? collectionTag = prefs.autoAddBookNameToTags
        ? BaseAnkiRepository.sanitizeTitleTag(await _resolveCollectionName())
        : null;

    // TODO-644 / BUG-357：用 await 前的快照值构造上下文（cue 句 / 加粗偏移），不再
    // 读 currentCueSentence / 选区快照句偏移这两个会被并发查词改写的可变成员。
    //
    // P4 身份/显示二分：[AnkiMiningContext.documentTitle] 只喂 `{document-title}`
    // 卡片字段（经 base_anki_repository 的 renderMediaPayload → buildMinedFields，
    // 含互联转发端），是**写到卡片上给人看的显示语境**——过 display-title 门面；
    // Anki 查重身份用 expression，不经此值。统计聚合键（[_recordMined] 的
    // addMineCountPerBook.title）与制卡历史快照（[_recordMinedSentence] 的
    // documentTitle 落库列）是身份语境，**各自直取 raw `_session.book?.title`**，刻意不
    // 复用本变量——两个用途两个变量，见下方两处注释。
    final String? displayDocumentTitle = _session.book == null
        ? null
        : displayTitleForBook(
            bookKey: widget.bookKey,
            rawTitle: _session.book!.title,
          );
    // NSFW 书 +「制卡图片也模糊」：书封照存原图，打 NSFW 标签让卡面遮住。
    final bool nsfwCover = await shouldMaskNsfwCardImage(
      db: appModel.database,
      path: coverPath,
      maskCardImages: prefs.blurNsfwCardImages,
      kind: TagHostKind.epub,
      entryKey: widget.bookKey,
    );
    final AnkiMiningContext miningContext = AnkiMiningContext(
      sourceLink: sourceLink,
      sentence: sentence,
      cueSentence: snapshotCueSentence.isNotEmpty ? snapshotCueSentence : null,
      documentTitle: displayDocumentTitle,
      coverPath: coverPath,
      nsfwCover: nsfwCover,
      sentenceAudioPath: sentenceAudioPath,
      originalSentenceAudioMissed:
          sentenceAudioPath == null && (audioFiles?.isNotEmpty ?? false),
      sentenceOffset: snapshotSentenceOffset,
      sentenceFurigana: ruby.furigana,
      sentenceReading: ruby.reading,
      // TODO-115: 书籍来源 → 卡片追加 `book` 分类标签（reader 不走 DictionaryPageMixin）。
      source: AnkiMiningSource.book,
      // TODO-681 / BUG-393：「自动添加书名到标签」开启时追加书名标签。reader 弹窗制卡
      // 此前不走卡片创建器 TagsField，故标题没被加进 tag；与视频同走共享 buildNoteTags
      // 注入（经创建器再走 fields 已带同一标签时由 buildNoteTags 去重，不重复）。
      // P4 判断：Anki 标签是卡片上的组织性显示标注（与 {document-title} 同为
      // 给人看），与 documentTitle 同源过门面——两者不同名会破坏 buildNoteTags
      // 与创建器 TagsField 的去重口径。
      bookTitleTag: prefs.autoAddBookNameToTags
          ? BaseAnkiRepository.sanitizeTitleTag(displayDocumentTitle)
          : null,
      collectionTag: collectionTag,
      // 制卡位置（反馈 MhQHXQI-sB：写进 MiscInfo，不再打 `chars_12345` 标签）：这张卡
      // 是在全书第几个学习字处制的。真值源（章内锚 + 每章累计前缀）在本页 state 里、
      // 文案要跟界面语言，fushi_anki 都拿不到，故在这里格式化好注入；落哪个字段由
      // AnkiNoteComposer.charPositionTargetField 判。开关关闭或锚点取不到时为 null。
      charPositionText:
          prefs.autoAddCharPositionToTags && snapshotCharPosition != null
          ? t.anki_char_position_misc_info_value(position: snapshotCharPosition)
          : null,
    );

    return (context: miningContext, cleanup: cleanupSentenceAudioTempDir);
  }

  /// 制卡所在的**全书绝对学习字数位置**（`countStudyChars` 口径，与状态行「已读字数」
  /// 和 `study_segments.chars` 同一根数轴，所以卡片上的数字和用户看到的进度对得上）；
  /// 取不到锚点时返回 `null`。
  ///
  /// 两级锚，第一级与 [_recordMinedSentence] 落库的制卡历史**同源**（同一个 section +
  /// 同一个句内偏移），所以卡片上的数字和「制卡历史」里那条能跳到同一处：
  /// ① 句锚（[ReaderSelectionController.studySpan]：句级 span，无句级时退到选区）——
  ///    制卡的那句话在本章的偏移，精确到句；
  /// ② 视口锚（位置机的可信位置 [ReadingPositionState.committed]，当前页首字符）——纯图片页 / caret 探测失败
  ///    时句锚为空，退到「读到这一页」的粒度。
  ///
  /// 两级都不可用（JS 拿不到 caret、章字数还没算完、章号越界）→ [absoluteCharOffsetOf]
  /// 返回 -1 → 这里返回 `null`，MiscInfo 里不写位置。
  /// **绝不退化成 0**：那会把一整批卡片假标成「书首第 0 字」，比不写更坏——用户看不出
  /// 这些数字是编的。
  int? _miningCharPosition() {
    final ({int offset, int length})? sentenceRange = _selection.studySpan;
    final int absolute = absoluteCharOffsetOf(
      chapterCumulativeChars: _chapterCumulativeChars,
      chapterCharCounts: _chapterCharCounts,
      chapter: _favoriteSectionIndex,
      charOffset:
          sentenceRange?.offset ?? _position.state.committed?.charOffset ?? -1,
    );
    return absolute < 0 ? null : absolute;
  }

  /// 反查当前书/有声书所属合集名（供制卡「合集名标签」用）。折叠归属跟随
  /// [FushiDatabase.getPrimaryCollectionIdByEntry] 的「最小 collectionId」语义，与书架
  /// 折叠归行一致。键构造（见 collection_grouping / shelf_ordering）：
  /// - EPUB / 普通 EPUB-有声书 → `'epub|<uid>'`（v83：成员表 epub entryKey =
  ///   `epub_books.uid`；页面手里的 [bookKey] 经 resolveEpubBookUid 换算，换算
  ///   不上——书行已删的边缘竞态——沿用 bookKey，与旧行为同样查不中即 null）。
  /// - 纯 SRT 有声书（[_audioCues.srtBookUid] 非空）→ `'srt|<uid>'`；srt-backed 有声书两身份都试
  ///   （BUG-812：可能存成 `srt|uid`，先 epub 键 miss 再回退，与 host service 同策略）。
  /// 不属任何合集 / 合集已删（孤儿）→ `null`，[buildNoteTags] 不追加。
  Future<String?> _resolveCollectionName() async {
    final FushiDatabase db = appModel.database;
    final Map<String, int> primaryByEntry = await db
        .getPrimaryCollectionIdByEntry();
    if (primaryByEntry.isEmpty) return null;
    final String epubEntryKey =
        await db.resolveEpubBookUid(widget.bookKey) ?? widget.bookKey;
    final String? srtUid = _audioCues.srtBookUid;
    final int? collectionId = srtUid != null
        ? (primaryByEntry[MediaKind.srt.compositeKey(srtUid)] ??
              primaryByEntry[MediaKind.epub.compositeKey(epubEntryKey)])
        : primaryByEntry[MediaKind.epub.compositeKey(epubEntryKey)];
    if (collectionId == null) return null;
    return (await db.getMediaCollectionById(collectionId))?.name;
  }

  /// 「高级制卡」：这次制卡会写进卡片的句子音频区间——草稿上下文合并（
  /// [MiningSentenceDraft.composeAudioRange]）+ 本次起止偏移
  /// （[applyMiningAudioEdgeAdjust]）。写卡（[_prepareMiningContext]）与对话框
  /// 试听 / 区间显示（`buildAdvancedMiningSections`）都只经这一个函数，保证试听与
  /// 写卡同源（BUG-2196 ②）。null = 这句没有可用音频（没对齐 / 跨音频文件）。
  AudioPlaybackRange? _miningSentenceAudioClip({
    int startDeltaMs = 0,
    int endDeltaMs = 0,
  }) {
    final AudioPlaybackRange? composed = _mining.draft.composeAudioRange(
      _currentSentenceAudioRange(),
    );
    if (composed == null) return null;
    return applyMiningAudioEdgeAdjust(
      composed,
      startDeltaMs: startDeltaMs,
      endDeltaMs: endDeltaMs,
    );
  }

  Future<MinePopupResult> _onMineFromPopupInner(
    Map<String, String> fields,
  ) async {
    // 「高级制卡」覆盖项随本次请求的 fields 一起冻结在入队闭包里（不挂页面状态：
    // 制卡串行队列是异步启动的，挂在页面上会被前面排队的普通「+」读走）。
    final MiningRequestOverrides? overrides = MiningRequestOverrides.readFrom(
      fields,
    );
    final _ReaderMiningInputs inputs = _inputsFor(fields, overrides);
    final BaseAnkiRepository repo = inputs.repo;
    final SourceReviewSession? review = inputs.review;
    final prepared = await _prepareMiningContext(
      repo: repo,
      overrides: overrides,
      inputs: inputs,
    );
    final AnkiMiningContext? miningContext = prepared.context;
    if (miningContext == null) {
      prepared.cleanup();
      return const MinePopupResult();
    }

    // TODO-948/952 诊断可见性：制卡链路自身字节稳定，但用户报「卡片没有句子/句子
    // 音频」。真因是运行时二选一——句子真空（抽句回空）或 Anki 卡片模板没有字段
    // 映射到 {sentence}/{sentence-audio}（字段恒空）。这里在制卡前把『为什么会空』
    // 摊到用户面前（toast + 日志），不改任何制卡行为（卡照常创建）。
    await _emitSentenceDiagnostics(repo, miningContext, overrides);

    final MineOutcome outcome;
    try {
      outcome = review == null
          ? await repo.mineEntry(
              rawPayloadJson: jsonEncode(fields),
              context: miningContext,
            )
          : await runWithLookupPopupHidden<MineOutcome>(
              () => review.mine(
                rawPayloadJson: jsonEncode(fields),
                context: miningContext,
              ),
            );
    } finally {
      prepared.cleanup();
    }

    // 牌组名由后端随成功结果带回（outcome.deckName，BUG-1549）。
    final described = describeMineOutcome(outcome, overwrite: review != null);
    // 制卡成功计入书籍统计（reader 走 BaseSourcePageState.onMineFromPopup，不
    // mixin DictionaryPageMixin，故自调 recordMiningEvent，来源固定 book）。失败吞掉记日志。
    if (described.record) unawaited(_recordMined());
    // TODO-633: success also lands one mined-sentence history row (sentence +
    // locator anchors to jump back), complementing the per-day count above.
    if (described.record) {
      unawaited(_recordMinedSentence(fields, miningContext, outcome.note));
    }
    if (described.success) {
      // 制卡结果一律走 showMine：它过「制卡提示」开关（反馈 iH6RY1kqQn——此前这里
      // 直接 FushiToast.show，关掉「制卡成功提示」后阅读时照样弹）。
      FushiToast.showMine(
        msg: described.message,
        status: described.status,
        detail: described.detail,
        term: fields['expression'],
        reading: fields['reading'],
        // 反馈 JNyykxvuY9：成功带「撤销」；进待发队列带「查看队列」；复习库要升级带「打开复习」。
        action: review != null
            ? null
            : mineResultToastAction(
                repo,
                outcome,
                expression: fields['expression'],
              ),
      );
      // TODO-270 F/G：合并卡已落地 → 清空多句草稿（popup.js 同事件把角标清零，
      // 两端在同一事件归零、不漂移）。下一次查词从空草稿重新累积。
      if (fields is! AdvancedMineFields || fields.handoff.isCurrent()) {
        _mining.draft.clear();
      }
      // TODO-270 D：成功制卡带回笔记句柄（note 非空），让弹窗把这张
      // 标记为「最新可改」第三态；拿不到句柄的后端优雅降级，进不了
      // 第三态。ankiConnect 沿用旧的「成功即可同步刷新 ✓」语义。
      return MinePopupResult.mined(outcome);
    }
    // BUG-1908/1915：同 DictionaryPageMixin.onMineEntry —— 重复要能与「真的没制成」
    // 区分；判据只住在 .failed(outcome) 一处。失败原因交给弹窗就地说，不另弹 toast
    // （见 MinePopupResult.message）。
    return MinePopupResult.failed(outcome, message: described.message);
  }

  Future<MinePopupResult> _onUpdateFromPopupInner(
    AnkiNoteHandle note,
    Map<String, String> fields,
  ) async {
    final MiningRequestOverrides? overrides = MiningRequestOverrides.readFrom(
      fields,
    );
    final _ReaderMiningInputs inputs = _inputsFor(fields, overrides);
    if (inputs.review != null) return _onMineFromPopupInner(fields);
    final BaseAnkiRepository repo = inputs.repo;
    // 覆写同样认「高级制卡」的媒体类覆盖项（卡组覆盖对覆写无效，卡留在原卡组）。
    // 句子音频要不要抽按被覆写那条笔记自己的类型判，不按当前落点的类型。
    final prepared = await _prepareMiningContext(
      repo: repo,
      overrides: overrides,
      inputs: inputs,
      into: ExistingNoteTarget.note(note),
    );
    final AnkiMiningContext? miningContext = prepared.context;
    if (miningContext == null) {
      prepared.cleanup();
      return const MinePopupResult();
    }

    final MineOutcome outcome;
    try {
      outcome = await repo.updateMinedNote(
        note: note,
        rawPayloadJson: jsonEncode(fields),
        context: miningContext,
      );
    } finally {
      prepared.cleanup();
    }

    // 覆盖路径走收口的单一真相（overwrite=true → card_overwritten + 不记账）。覆盖已有
    // 卡片不计入统计（不是新制一张），成功仍保留「最新可改」第三态、带回同一句柄。
    final described = describeMineOutcome(outcome, overwrite: true);
    if (described.success) {
      FushiToast.showMine(
        msg: described.message,
        status: described.status,
        detail: described.detail,
        term: fields['expression'],
        reading: fields['reading'],
      );
      return MinePopupResult.mined(outcome);
    }
    return MinePopupResult.failed(outcome, message: described.message);
  }

  /// TODO-948/952：制卡『句子为空 / 字段未映射』诊断（加性、零行为改动）。
  ///
  /// 制卡链路（getSentenceContext → setCurrentSentence → currentSentence → 卡片
  /// {sentence} 字段）自字节稳定，但用户报「卡片没有句子和句子音频」。空的来源只有
  /// 两条运行时路径，这里把它们摊给用户而**不改任何捕获/制卡逻辑**：
  ///
  /// - [context].sentence 为空 → 运行时根本没捕获到句子（无标点/无 <p> 等内容让
  ///   JS 抽句回空，或没选词）。
  /// - 句子非空、但卡落点的字段映射 **没有任何字段消费** `{sentence}`/`{cue-sentence}`
  ///   → 字段渲染恒空，卡片上自然「没有句子」。句子音频不在这里提示：没字段要就不抽
  ///   （[BaseAnkiRepository.wantsSentenceAudio]），用户没映射是有意的。判据与文案在
  ///   [unmappedSentenceFieldNotice]（复用 fushi_anki 的
  ///   [AnkiHandlebarOptions.anyFieldConsumesSentence]，与 [AnkiHandlebarRenderer] 同一套
  ///   token 语义，不自己重造解析）。
  ///
  /// 两条提示互斥（空句子优先），都是 toast + 日志，不阻断、不改变制卡结果。
  Future<void> _emitSentenceDiagnostics(
    BaseAnkiRepository repo,
    AnkiMiningContext context,
    MiningRequestOverrides? overrides,
  ) async {
    if (context.sentence.trim().isEmpty) {
      debugPrint(
        '[mine-diag] empty sentence: no sentence captured for this '
        'selection (JS sentence extraction returned empty or no selection).',
      );
      FushiToast.showMine(
        msg: t.card_mined_no_sentence_captured,
        status: MineToastStatus.addedWithWarning,
      );
      return;
    }

    // 句子非空 → 检查卡这一次真正落进的那一处有没有字段接它：落 Anki 读 Anki 的映射，
    // 落复习读复习笔记类型自己的映射，回到出处改卡读出处笔记自己类型的映射
    // （[BaseAnkiRepository.effectiveFieldMappings]，与渲染同一来源）。读不到设置（未配置
    // Anki 等）时静默跳过——制卡本会在 mineEntry 走 notConfigured 分支提示，这里不重复报噪。
    final MiningFieldMappings? fieldMappings;
    try {
      final SourceReviewSession? review = _mining.review;
      fieldMappings = review != null
          ? await review.effectiveFieldMappings(overrides: overrides)
          : await repo.effectiveFieldMappings(overrides: overrides);
    } catch (e, st) {
      debugPrint(
        '[mine-diag] effectiveFieldMappings failed, skip mapping check: '
        '$e | $st',
      );
      return;
    }
    // 文案按映射出自哪一处选（落复习的不提 Anki、不指「创建 Lapis 卡组」）。
    final String? notice = unmappedSentenceFieldNotice(fieldMappings);
    if (notice != null) {
      debugPrint(
        '[mine-diag] sentence non-empty but no field maps {sentence}/'
        '{cue-sentence}; card will have an empty sentence field.',
      );
      FushiToast.showMine(
        msg: notice,
        status: MineToastStatus.addedWithWarning,
      );
    }
  }

  /// 把一次成功制卡计入书籍统计。reader 走 [BaseSourcePageState.onMineFromPopup]，
  /// 不 mixin [DictionaryPageMixin]，故自带本记账（来源固定 [kStatSourceBook]，与
  /// mixin 的 `recordMined` 同契约：[FushiDatabase.recordMiningEvent]）。失败吞掉并记日志。
  Future<void> _recordMined() async {
    // P4 写侧收敛：全局汇总 + per-book 计数走 DB 复合入口
    // [FushiDatabase.recordMiningEvent]（同事务，dateKey 由 DB 层从 at 派生）。
    // P4 身份红线：这里的 title 是统计聚合键，**恒 raw**（`_session.book?.title`）——
    // 过 override 门面会让改名前后的计数分叉成两个桶。
    try {
      await appModel.database.recordMiningEvent(
        bookKey: widget.bookKey,
        title: _session.book?.title ?? '',
        sourceType: kStatSourceBook,
        at: DateTime.now(),
      );
    } catch (e, st) {
      debugPrint('[fushi-stats] reader recordMiningEvent failed: $e\n$st');
    }
  }

  /// TODO-633: record mined sentence history (book source); locator anchors
  /// match favorite-sentence so collections page reuses _openBook to jump.
  Future<void> _recordMinedSentence(
    Map<String, String> fields,
    AnkiMiningContext context,
    AnkiNoteHandle? note,
  ) async {
    try {
      final int section =
          context.sourceLink?.chapterIndex ?? _favoriteSectionIndex;
      final ({int offset, int length})? sentenceRange = _selection.studySpan;
      final FushiDatabase db = appModel.database;
      await db.addMinedSentence(
        source: kStatSourceBook,
        dateKey: await db.resolveActiveStatDateKey(DateTime.now()),
        expression: fields['expression'] ?? '',
        reading: fields['reading'] ?? '',
        glossary: fields['glossary'] ?? '',
        sentence: context.sentence,
        // P4 身份红线：`mined_sentences.document_title` 是落库快照（与收藏句
        // chrome.part.dart 的 `bookTitle: _session.book!.title` 同款 raw 身份快照）——
        // context.documentTitle 已过显示门面，这里**必须直取 raw**；收藏页
        // 渲染端按 bookKey 再过门面显示新名。
        documentTitle: _session.book?.title,
        chapterLabel: _currentChapterLabelFor(
          section,
          charOffset: context.sourceLink?.charOffset ?? sentenceRange?.offset,
        ),
        bookKey: widget.bookKey,
        sectionIndex: section,
        normCharOffset: context.sourceLink?.charOffset ?? sentenceRange?.offset,
        normCharLength: context.sourceLink?.charLength ?? sentenceRange?.length,
        note: note?.stored,
      );
    } catch (e, st) {
      debugPrint('[fushi-stats] reader addMinedSentence failed: $e\n$st');
    }
  }

  Future<String?> _prepareSentenceAudioCuesJson() async {
    // BUG-395：逐句高亮策略判据归一到「cue 是否 sasayaki 编码」（与 playback 端
    // SasayakiMatchCodec.tryDecode 同一判据），不再用 _audioCues.srtBookUid（音频格式=srt）
    // 当代理。旧代码在 _audioCues.srtBookUid!=null 时**无条件 return null**：但「普通 EPUB +
    // SRT 音频」被 matcher 匹配进真 EPUB 后 cue 是 sasayaki://，playback 走 sasayaki
    // 高亮却取不到 range（setup 早退 → applySasayakiCues 永不调用 → cueRangesMap
    // 恒空）→ 每次 highlightSasayakiCue 都 RETURN_NULL_no_segments，正文无任何跟随
    // 高亮（章节级跟随仍正常，因其走 cue 解码的 sectionIndex，不依赖 DOM range）。
    // SRT 与普通有声书两源在 ReaderAudioCueSet.loadAll 之后判据完全一致。
    //
    // 性能（首帧路径）：全书 cue 在 _resolveAudioSlot → _primeAudioCuesForCurrentBook
    // 已查过并缓存进 _audioCues.allCues；本方法此前每次章节加载都先清缓存再重查一遍
    // 全书 cue（纯重复 DB 往返，串行挡在引擎注入之前），且清缓存后若加载失败会让
    // _prepareAudiobookBridge 静默拿到 null 跳过 cue 装载。缓存生命周期 = 音频槽绑定
    // （_resolveAudioSlot 的 detach 块清、prime 重灌），这里直接复用，仅缓存缺失时
    // 兜底加载。
    List<AudioCue>? allCues = _audioCues.allCues;
    if (allCues == null) {
      allCues = await _audioCues.loadAll(appModel.database);
      if (allCues == null) {
        debugPrint(
          '[sentence-audio-hl] prepareCues path=NONE '
          '(srtUid=null, audiobookKey=null) -> return null',
        );
        return null;
      }
      _audioCues.adoptAllCues(allCues);
    }

    final String pathTag = _audioCues.srtBookUid != null ? 'SRT' : 'AUDIOBOOK';
    if (!_audioCues.sentenceAudio) {
      // 真正非 sasayaki 的书：纯 [data-cue-id] 字幕（合成书走 __fushiHighlight 选择器）
      // 或 matcher 全失败（无锚点）。逐句高亮不走 sasayaki range，保持早退。
      debugPrint(
        '[sentence-audio-hl] prepareCues path=$pathTag '
        'srtUid=${_audioCues.srtBookUid} audiobookKey=${_audioCues.audiobookBookKey} '
        'allCues=${allCues.length} cachedSentenceAudio=false '
        '-> SKIPPED (no sentenceAudioHighlight cues)',
      );
      return null;
    }

    // BUG-405：与 playback 桥接路径（AudiobookBridge.buildSentenceAudioPayload）共用
    // 同一份必含 cue 原文 text 的 payload 契约 —— JS collectSasayakiCueRanges 靠
    // cue.text 在实时 DOM 就近重定位高亮（BUG-060/300），缺 text 会落空。
    // 取本章 payload 走挂在整书 cue 列表上的派生索引：整书只解码一次，不再每装一章
    // 把全书 cue 逐条解码再按章过滤；索引随 _audioCues.allCues 那个列表对象一起失效。
    final List<Map<String, dynamic>> payload =
        AudiobookBridge.sentenceAudioCueIndexFor(
          allCues,
        ).payloadFor(_currentChapter);
    // BUG-366/TODO-630 诊断：sasayaki 书最终送进 WebView 的 payload 条数。
    // payloadLen=0 表示当前章无命中 cue（applySasayakiCues 不会被调用）。
    debugPrint(
      '[sentence-audio-hl] prepareCues path=$pathTag-SENTENCE-AUDIO '
      'srtUid=${_audioCues.srtBookUid} chapter=$_currentChapter '
      'allCues=${allCues.length} payloadLen=${payload.length}',
    );
    if (payload.isEmpty) return null;
    return jsonEncode(payload);
  }

  /// 装章时有声书桥的两半：要注入的脚本（样式 + 桥函数，本章无 cue 时再加 annotate），
  /// 与注入之后 Dart 侧的 cue 装载。脚本由 `_onChapterLoadComplete` 并进引擎注入的同一次
  /// `evaluateJavascript`；[commit] 在那次注入落地、代次核对通过之后调用。
  ///
  /// 要查库的部分（按章 cue）在这里先查完，注入与提交之间不再有异步空档。
  Future<({String script, void Function() commit})?>
  _prepareAudiobookBridge() async {
    final AudiobookPlayerController? controller = _audiobook.controller;
    if (_controller == null || controller == null) return null;
    final String bridgeScript = AudiobookBridge.buildInjectScript(
      _themeSentenceAudioHighlightColor(),
    );

    final List<AudioCue>? allCues = _audioCues.allCues;
    if (allCues == null) {
      return (script: bridgeScript, commit: () {});
    }

    if (_audioCues.srtBookUid != null) {
      return (
        script: bridgeScript,
        commit: () {
          controller.setChapterCues(allCues);
          controller.setAllBookCues(allCues);
          if (_audioCues.hasSrtChapterMap) {
            _onCueChanged();
            return;
          }
          // cue → 章映射从正文读回（后台 isolate），读完再跟一次当前句；只调一次
          // [_onCueChanged]，跳句 reveal 的一次性决策不被重复消费。
          unawaited(
            _ensureSrtChapterMap().then((_) {
              if (mounted) _onCueChanged();
            }),
          );
        },
      );
    }
    if (_audioCues.audiobookBookKey == null) {
      return (script: bridgeScript, commit: _onCueChanged);
    }
    if (_audioCues.sentenceAudio ||
        audiobookCuesUseWholeBookForChapter(allCues)) {
      return (
        script: bridgeScript,
        commit: () {
          controller.setChapterCues(allCues);
          controller.setAllBookCues(allCues);
          _onCueChanged();
        },
      );
    }
    final String chapterHref = _session.book!.chapters[_currentChapter].href;
    final AudiobookRepository repo = AudiobookRepository(appModel.database);
    final List<AudioCue> cues = await repo.cuesForChapter(
      bookKey: _audioCues.audiobookBookKey!,
      chapterHref: chapterHref,
    );
    return (
      script: cues.isEmpty
          ? '$bridgeScript\n${AudiobookBridge.annotateInvocation(chapterHref)}'
          : bridgeScript,
      commit: () {
        // 歌词模式下正文停着（它重排 / 重载时也会走到这里）：控制器的章 cue 保持
        // 整书 cue，不被正文这一章的顶掉。
        controller.setChapterCues(_lyrics.mode ? allCues : cues);
        controller.setAllBookCues(allCues);
        // 歌词模式：_onCueChanged 里的 _syncLyricsOverlayCue 按 cue 数据源决定歌词层
        // 怎么跟——整书窗口仍是当前整书 cue 的同一段就只换高亮 / 滑窗口，元素换了才重载；
        // 无整书 cue 的书按章 cue 列表身份重载。这里不另行整页重载歌词文档（BUG-4202，
        // 反馈 NSP86pcPHI）。歌词模式下正文不跟随音频，走到这里只会是正文自己重排。
        _onCueChanged();
      },
    );
  }
}
