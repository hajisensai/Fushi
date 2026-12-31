part of '../reader_fushi_page.dart';

/// The reader page as the dual-screen companion sees it
/// ([ReaderCompanionHook]). Every getter reads in-memory page state; commands
/// reuse the page's own executors (the desktop remote's page turn / percent
/// jump, the TOC jump, the bookmark panel's add / jump, the audiobook
/// controller). Works the same in paginated, continuous and vn view modes:
/// none of it depends on how the chapter is laid out.
class _ReaderCompanionPageAdapter implements ReaderCompanionPage {
  _ReaderCompanionPageAdapter(this._state);

  final _ReaderFushiPageState _state;

  @override
  bool get mounted => _state.mounted;

  @override
  String? get bookTitle => _state.mounted ? _state._session.book?.title : null;

  @override
  bool get audiobookView => _state._lyrics.mode && _state._hasActiveAudiobook;

  @override
  Map<String, Object?> readerState() {
    final _ReaderFushiPageState s = _state;
    final EpubBook book = s._session.book!;
    final ReaderSessionSnapshot? snap = s._sessionRemote.snapshot();
    final List<TtuTocEntry> toc = s._buildTtuToc();
    // 章号 / 目录当前项与章名同源（[_readingChapter]：歌词模式 = 当前句所在章，
    // 正文停在进歌词那一刻的章）。
    final int? current = resolveCurrentTocEntry(
      toc,
      s._readingChapter,
      s._readingTocCharOffset,
    );
    final AudiobookPlayerController? audio = s._audiobook.controller;
    return <String, Object?>{
      ReaderCompanionKeys.chapterTitle: s._currentChapterLabel(),
      ReaderCompanionKeys.chapterIndex: s._readingChapter,
      ReaderCompanionKeys.chapterCount: book.chapters.length,
      ReaderCompanionKeys.percent: snap?.bookPercent,
      ReaderCompanionKeys.toc: <Map<String, Object?>>[
        for (final TtuTocEntry e in toc.take(ReaderCompanionKeys.maxToc))
          <String, Object?>{
            ReaderCompanionKeys.tocLabel: e.label,
            ReaderCompanionKeys.tocDepth: e.depth,
          },
      ],
      ReaderCompanionKeys.tocCurrent: current ?? -1,
      ReaderCompanionKeys.hasAudio: s._hasActiveAudiobook,
      ReaderCompanionKeys.playing: audio?.isPlaying ?? false,
    };
  }

  @override
  Map<String, Object?> audiobookState() {
    final _ReaderFushiPageState s = _state;
    final AudiobookPlayerController? audio = s._audiobook.controller;
    final List<AudioCue> cues =
        audio?.chapterCuesSnapshot ?? const <AudioCue>[];
    final int current = audio?.currentCueIdx ?? -1;
    final int center = current < 0 ? 0 : current;
    const int radius = AudiobookCompanionKeys.lineRadius;
    final int from = math.max(0, center - radius);
    final int to = math.min(cues.length, center + radius + 1);
    return <String, Object?>{
      AudiobookCompanionKeys.chapterTitle: s._currentChapterLabel(),
      AudiobookCompanionKeys.chapterIndex: s._readingChapter,
      AudiobookCompanionKeys.chapterCount:
          s._session.book?.chapters.length ?? 0,
      AudiobookCompanionKeys.playing: audio?.isPlaying ?? false,
      AudiobookCompanionKeys.speed: audio?.selectedSpeed ?? 1.0,
      if (audio?.relistenSpeed case final double relisten)
        AudiobookCompanionKeys.relistenSpeed: relisten,
      // 汇点：伴屏快照（wire）。
      AudiobookCompanionKeys.positionMs: audio?.globalPosition.sinkMs ?? 0,
      AudiobookCompanionKeys.durationMs:
          audio?.totalDuration.inMilliseconds ?? 0,
      AudiobookCompanionKeys.current: current,
      AudiobookCompanionKeys.lines: <Map<String, Object?>>[
        for (int i = from; i < to; i++)
          <String, Object?>{
            AudiobookCompanionKeys.lineIndex: i,
            AudiobookCompanionKeys.lineText: cues[i].text,
          },
      ],
    };
  }

  @override
  Future<ReaderCompanionBookInfo> loadBookInfo() async {
    final EpubBook? book = _state._session.book;
    final String? author = book?.author?.trim();
    final String? series = book?.series?.name.trim();
    return ReaderCompanionBookInfo(
      author: author == null || author.isEmpty ? null : author,
      series: series == null || series.isEmpty ? null : series,
      seriesIndex: series == null || series.isEmpty
          ? null
          : book?.series?.index,
      cover: _state._session.coverFilePath,
    );
  }

  @override
  bool get bookmarksEnabled => _state._session.uid != null;

  @override
  Future<List<ReaderCompanionBookmark>> loadBookmarks() async {
    final List<Bookmark> rows = await _state._bookmarksForBook();
    return <ReaderCompanionBookmark>[
      for (final Bookmark b in rows)
        if (b.id != null)
          (id: b.id!, label: b.displayTitle, chapter: b.sectionIndex + 1),
    ];
  }

  @override
  Stream<void>? bookmarkChanges() {
    final FushiDatabase db = _state.appModel.database;
    return db
        .tableUpdates(TableUpdateQuery.onTable(db.bookmarks))
        .map((Set<TableUpdate> _) {});
  }

  @override
  Future<ReaderCompanionStats?> loadStats() async {
    final ReaderBookStatTotals totals = await _state
        ._loadReaderBookStatTotals();
    return (
      todayMs: totals.todayMs,
      todayChars: totals.todayChars,
      todayLookups: totals.todayLookups,
      todayCards: totals.todayCards,
      allMs: totals.allMs,
      allChars: totals.allChars,
    );
  }

  @override
  Future<void> runReaderCommand(
    String action,
    Map<String, Object?> args,
  ) async {
    final _ReaderFushiPageState s = _state;
    if (s._session.book == null) return;
    switch (action) {
      case ReaderCompanionActions.turnPage:
        await s._sessionRemote.turnPage(
          forward: args[ReaderCompanionActions.forward] != false,
        );
      case ReaderCompanionActions.seekPercent:
        final double? percent = args.doubleOrNull(
          ReaderCompanionActions.percent,
        );
        if (percent != null) await s._sessionRemote.goToBookPercent(percent);
      case ReaderCompanionActions.goToToc:
        final int? i = args.intOrNull(ReaderCompanionActions.index);
        final List<TtuTocEntry> toc = s._buildTtuToc();
        if (i != null && i >= 0 && i < toc.length) {
          await s._jumpToChapterAnchor(
            toc[i].index,
            toc[i].fragment,
            source: JumpSource.tableOfContents,
          );
        }
      case ReaderCompanionActions.playPause:
        await s._audiobook.controller?.togglePlayPause();
      case ReaderCompanionActions.addBookmark:
        if (s._session.uid == null) return;
        final Bookmark? added = await s._addBookmarkAtCurrentPosition();
        if (added != null) {
          FushiToast.show(msg: t.second_screen_reader_bookmark_added);
        }
      case ReaderCompanionActions.jumpToBookmark:
        final int? id = args.intOrNull(ReaderCompanionActions.id);
        if (id == null) return;
        final List<Bookmark> rows = await s._bookmarksForBook();
        for (final Bookmark b in rows) {
          if (b.id == id) {
            await s._jumpToBookmark(b);
            return;
          }
        }
    }
  }

  @override
  Future<void> runAudiobookCommand(
    String action,
    Map<String, Object?> args,
  ) async {
    final _ReaderFushiPageState s = _state;
    final AudiobookPlayerController? audio = s._audiobook.controller;
    if (audio == null) return;
    await runAudiobookCompanionCommand(
      audio,
      action,
      args,
      boundarySkip: s._handleBoundarySkip,
    );
  }

  /// The page's own counter ([BaseSourcePageState.recordCompanionLookup]:
  /// per-book identity, skips source review), so companion lookups count for
  /// this book.
  @override
  void countLookup() {
    if (_state.mounted) _state.recordCompanionLookup();
  }

  /// The same "pause on lookup" as the in-page popup.
  @override
  void lookupOpened() {
    if (_state.mounted) {
      _state._audiobook.pauseForLookup(
        PlaybackHoldReason.companionLookup,
        pause: ReaderFushiSource.instance.pauseOnLookup,
      );
    }
  }

  /// The companion's lookup for this page closed ([resume]: the user closed
  /// it) or went away with it ([resume] false). An in-page popup still open
  /// keeps the pause: its close resumes.
  @override
  void lookupClosed({required bool resume}) {
    if (!_state.mounted) return;
    _state._audiobook.releaseLookupPause(
      PlaybackHoldReason.companionLookup,
      resume: resume,
    );
  }
}
