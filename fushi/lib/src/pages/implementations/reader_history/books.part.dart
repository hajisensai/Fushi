// GENERATED-NOTE: extracted from reader_fushi_history_page.dart (TODO-587).
part of '../reader_fushi_history_page.dart';

/// TODO-919 / BUG-441：判定一条 [SrtBook] 是否为「EPUB 有声书配对行」。
///
/// TODO-894 起，EPUB 有声书导入会额外落一条 `srt_books` 行（stable uid
/// `srtbook_epub_<bookKey>`）以打通同步导出。该行 [SrtBook.bookKey] 非空
/// 且携带音频（[SrtBook.audioPaths] 非空或 [SrtBook.audioRoot] 非空）。书架对
/// 这种行渲染时副行按有声书写（「🎧 有声书 · 46%」，与 EPUB 有声书卡一致），而不是
/// 纯字幕书的「字幕书」。纯字幕书（无 EPUB 关联，[SrtBook.bookKey] 为空）仍写
/// 「字幕书」——消除特殊情况只在这一处判据。
/// P4：SRT/有声书卡上屏名统一入口——过 display-title 门面应用编辑弹窗写入的
/// override。门面按身份分派：bookKey 非空走 EPUB 共享身份 `hoshi://book/<key>`，
/// 空串哨兵（standalone SRT）走 `hoshi://srtbook/<uid>`（BUG-1018 A3，与
/// `_srtBookMediaItem` 同一套分派）。
String _srtDisplayTitle(SrtBook book) => displayTitleForBook(
  bookKey: book.bookKey,
  srtUid: book.uid,
  rawTitle: book.title,
);

/// SRT 卡（[SrtBook]）该用哪个阅读器打开：配对书的 [BookFormat] 经唯一派生点
/// [ReaderFushiSource.mediaSourceKeyFor] 现算（反馈 Ndnxy3mNdG）。[formatOf] 查不到
/// （standalone 字幕书、正文还没生成）按 EPUB——生成的正文就是 EPUB。
String srtBookMediaSourceKey(
  SrtBook book, {
  required BookFormat? Function(String bookKey) formatOf,
}) => ReaderFushiSource.mediaSourceKeyFor(
  (book.bookKey.isEmpty ? null : formatOf(book.bookKey)) ?? BookFormat.epub,
);

bool isEpubBackedAudiobookSrt(SrtBook book) {
  if (book.bookKey.isEmpty) return false;
  final List<String>? audioPaths = book.audioPaths;
  final bool hasAudioPaths = audioPaths != null && audioPaths.isNotEmpty;
  final String? audioRoot = book.audioRoot;
  final bool hasAudioRoot = audioRoot != null && audioRoot.isNotEmpty;
  return hasAudioPaths || hasAudioRoot;
}

/// 书架批删 / 批量解散的逐项执行（gap-novelmisc-7 批删兜底）。
///
/// 每一项单独兜住：某一本删的时候抛了（库被占用、磁盘尾活失败……）记进
/// [logSource] 的错误日志、计入 `failed`，**接着删下一本**。以前异常直接冲出循环：
/// 后面的书一本都没删，书架 provider 不刷新、多选态不退出、没有任何提示，异常还
/// 成了一条未处理的异步错误。[deleteOne] 返回这一项是否真的删掉了（`done` 计数，
/// 与 BUG-439 的诚实计数同口径）；[onItemDone] 每处理完一项（成败都算）调一次，
/// 驱动进度弹窗。
Future<({int done, int failed})> runShelfBatchDeleteItems<K>(
  Iterable<K> keys,
  Future<bool> Function(K key) deleteOne, {
  required void Function() onItemDone,
  required String logSource,
}) async {
  int done = 0;
  int failed = 0;
  for (final K key in keys) {
    try {
      if (await deleteOne(key)) done++;
    } catch (e, stack) {
      failed++;
      ErrorLogService.instance.log(logSource, e, stack);
    } finally {
      onItemDone();
    }
  }
  return (done: done, failed: failed);
}

/// books domain methods extracted via part-of (TODO-587); shared private scope.
extension _ReaderHistoryBooks on _ReaderFushiHistoryPageState {
  // v79：srtBookTagMapProvider 键换 uid（String）。泛型 map 索引不受编译器
  // 保护——int 键查 String 键 map 恒 miss 且 analyze 全绿（review5-3），
  // 类型签名钉死在 String 上防复发。
  List<BookTagRow> _srtBookTags(String srtUid) =>
      _tagsFromMap(ref.watch(srtBookTagMapProvider).valueOrNull, srtUid);

  /// [selectable]（默认 true）= 多选态可单独勾选。块2：合集行成员卡传 false
  /// （selectionKey 置空 → 不画勾、不可单独勾），点击照常开书。
  /// [removeFromCollection] 非空（合集详情页成员卡）时给长按 / 右键对话框补「移出合集」
  /// 动作，让键盘/手柄用户（聚焦长按 A 弹此对话框，不经网格指针菜单）也能移出。
  /// [focusIdPrefix]：详情页渲染路径传 'collection-detail-' 隔离焦点 id 命名空间
  /// （BUG-1009，见 [_buildCollectionMemberCard]）；书架路径恒空串（id 不变）。
  Widget _buildSrtCard(
    SrtBook book, {
    String? epubCoverUri,
    bool selectable = true,
    VoidCallback? removeFromCollection,
    String focusIdPrefix = '',
  }) {
    final String selKey = 'srt_${book.uid}';
    final int? srtBookId = book.id;
    // TODO-919 / BUG-441：EPUB 有声书配对行（TODO-894 落的 srt_books）按有声书出
    // 副行（「🎧 有声书 · 46%」，对齐状态同 EPUB 卡），纯字幕书写「字幕书」。
    // TODO-935 ①A：引用导入后原音频断链 → 副行改错误态「音频文件丢失」。
    // 反馈 IHgBrvHizT：用户对这组路径点过「不再提示」就退回正常副行。
    // gap-novelmisc-2：断链结论随书单异步算好按 uid 缓存，build 里不同步探盘。
    final bool audioMissing = _srtMissingAudio.showsWarning(
      book,
      hasMissing:
          ref
              .watch(srtBookMissingAudioUidsProvider)
              .valueOrNull
              ?.contains(book.uid) ??
          false,
    );
    // TODO-1094：书架 SRT 卡书名必须与长按对话框同源——两者都基于同一
    // [_srtBookMediaItem]，再经 [MediaSource.getDisplayTitleFromMediaItem] 应用
    // 编辑弹窗写入的 override_title 偏好。以前直接读 DB 原始列 book.title，忽略
    // override，导致「编辑书名」保存后网格仍显示旧名。
    final MediaItem srtItem = _srtBookMediaItem(book);
    final String displayTitle = mediaSource.getDisplayTitleFromMediaItem(
      srtItem,
    );
    return _bookCardShell(
      slotAspectRatio: kShelfBookCardAspectRatio,
      nsfw: MediaNsfwTarget.srtBook(book.uid),
      cardKey: ValueKey<String>('srt_entry_${book.uid}'),
      focusId: FushiFocusId('${focusIdPrefix}reader-shelf-srt-${book.uid}'),
      selectionKey: selectable ? selKey : null,
      dragBookId: srtBookId,
      onTagDropped: (tag) => _addTagToSrtBook(book.uid, tag),
      // 拖卡进合集：SRT 的合集身份是 **uid**，不是上面打标签用的 int 主键
      // `srtBookId`（`_addSrtToCollection` 同源）——两者不可混用。
      dragMediaRef: MediaRef(kind: MediaKind.srt, entryKey: book.uid),
      dragLabel: displayTitle,
      onTap: () => _activateSrtCard(book),
      onLongPress: () => _companionPressed(
        FushiFocusId('${focusIdPrefix}reader-shelf-srt-${book.uid}'),
        () => _showSrtBookDialog(
          book,
          removeFromCollection: removeFromCollection,
        ),
      ),
      child: _bookCardLayout(
        title: displayTitle,
        cover: _buildSrtCover(book, epubCoverUri: epubCoverUri),
        meta: _srtBookMeta(book, srtItem, audioMissing: audioMissing),
        tags: _srtBookTags(book.uid),
        // BUG-990：两阶段下载末段卡已变 SRT 卡但有声书包仍在下 → 继续显示加载覆盖层。
        loadingOverlay: _landedDownloadOverlay(book.bookKey),
        byline: srtItem.author,
        // 刮削过的点卡先进详情页（[_activateSrtCard]），首块不画「继续」按钮外观。
        continuesOnTap: _itemScrapeKeyForSrt(book) == null,
        series: _itemSeriesMetaFor(_itemScrapeKeyForSrt(book)),
      ),
    );
  }

  /// SRT 卡副行（原封面右上角类型 / 断链角标 + 底边进度条）：
  /// - 音频断链 → 错误语气「音频文件丢失」；
  /// - EPUB 有声书配对行 → 与 EPUB 有声书卡同规则（BUG-728：进度读共享 EpubBooks
  ///   行；标了读完按配对 bookKey 命中 [_completedBookKeys]）；
  /// - 纯字幕书 → 「字幕书」，有进度真值时再接阅读状态，没有就不画进度条；字幕没能分到
  ///   各音频文件（`SrtBook.cuesNotSplitFiles`，拍板台 pr4882b）时换警示语气，悬停给出探
  ///   不出时长的文件（与 EPUB 有声书「部分对齐」同一提示层级，优先于「对端有更新」）。
  _ShelfMetaSpec _srtBookMeta(
    SrtBook book,
    MediaItem srtItem, {
    required bool audioMissing,
  }) {
    // 本机从互联对端下载的这本，host 上之后换过音频 / 字幕：副行提示「对端有更新」。
    final bool updateAvailable = isEpubBackedAudiobookSrt(book)
        ? _remoteAudiobookHasUpdate(
            remoteAudiobookRevisionKeyForBook(book.bookKey),
          )
        : _remoteAudiobookHasUpdate(remoteAudiobookRevisionKeyForSrt(book.uid));
    final bool hasProgress = _srtBookHasProgress(book);
    final bool completed =
        book.bookKey.isNotEmpty && _completedBookKeys.contains(book.bookKey);
    final double fraction = _itemReadFraction(srtItem, completed: completed);
    if (audioMissing) {
      return _ShelfMetaSpec(
        status: t.audiobook_audio_missing,
        icon: Icons.error_outline,
        tone: ShelfMetaTone.error,
        progress: hasProgress ? fraction : null,
        completed: completed || fraction >= 1,
      );
    }
    if (isEpubBackedAudiobookSrt(book)) {
      final _ShelfMetaSpec meta = _localBookMeta(
        fraction: fraction,
        completed: completed,
        audiobook: true,
        health: _getAudiobookInfo(book.bookKey).healthKind,
        updateAvailable: updateAvailable,
        condition: _bookSourceCondition(book.bookKey),
      );
      if (hasProgress) return meta;
      return _ShelfMetaSpec(
        status: meta.status,
        icon: meta.icon,
        tone: meta.tone,
        key: meta.key,
        tooltip: meta.tooltip,
      );
    }
    final List<String>? cuesNotSplit = book.cuesNotSplitFiles;
    if (cuesNotSplit != null) {
      return _ShelfMetaSpec(
        key: _kSrtCuesNotSplitMetaKey,
        status: hasProgress
            ? '${t.shelf_card_meta_cues_not_split} · '
                  '${_readProgressLabel(fraction, completed: completed)}'
            : t.shelf_card_meta_cues_not_split,
        icon: FushiIcons.warning,
        tone: ShelfMetaTone.warning,
        progress: hasProgress ? fraction : null,
        completed: completed || fraction >= 1,
        tooltip: t.audiobook_cue_split_failed(files: cuesNotSplit.join(', ')),
      );
    }
    if (updateAvailable) {
      return _ShelfMetaSpec(
        status:
            '${t.profile_media_srtbook} · '
            '${t.remote_book_audiobook_update_available}',
        icon: FushiIcons.cloudSync,
        progress: hasProgress ? fraction : null,
        completed: completed || fraction >= 1,
        key: _kAudiobookUpdateMetaKey,
        tooltip: t.remote_book_audiobook_update_download,
      );
    }
    return _ShelfMetaSpec(
      status: hasProgress
          ? '${t.profile_media_srtbook} · '
                '${_readProgressLabel(fraction, completed: completed)}'
          : t.profile_media_srtbook,
      icon: Icons.subtitles_outlined,
      progress: hasProgress ? fraction : null,
      completed: completed || fraction >= 1,
    );
  }

  Widget _buildSrtCover(SrtBook book, {String? epubCoverUri}) {
    // TODO-919 / BUG-441：占位/封面 fallback 图标随卡片类型走——EPUB 有声书配对行
    // 用耳机，纯字幕书用字幕，与副行保持同一判据。
    final IconData fallbackIcon = isEpubBackedAudiobookSrt(book)
        ? FushiIcons.audiobook
        : Icons.subtitles_outlined;
    // TODO-1191：SRT 卡封面优先用「编辑信息」弹窗写入的 override thumbnail（经
    // [MediaSource.setOverrideThumbnailFromMediaItem]，与 EPUB 等其它书卡同源）。
    // 以前 SRT 卡只读 book.coverPath（旧外层「选择封面图片」专有写入），忽略
    // override，导致在编辑信息弹窗里选的封面在网格卡上不生效。现在统一到 override，
    // 无 override 再退回 book.coverPath（向后兼容历史外层写入的封面）与关联 EPUB 封面。
    // BUG-1317：读 override 封面必须走 resolveOverrideThumbnailFile——它才认得
    // 存量的旧文件名（源键烧进 hash）并就地迁移；裸 getOverrideThumbnailFilename
    // 只拿得到规范路径，会把还没迁移的封面判成「没有」。
    final File? overrideCover = ReaderFushiSource.instance
        .resolveOverrideThumbnailFile(
          appModel: appModel,
          item: _srtBookMediaItem(book),
        );
    if (overrideCover != null) {
      return _buildFileCover(overrideCover.path, fallbackIcon);
    }
    final String? ownCoverPath = _existingCoverFilePath(book.coverPath);
    if (ownCoverPath != null) {
      return _buildFileCover(ownCoverPath, fallbackIcon);
    }
    if (book.bookKey.isNotEmpty) {
      final Widget? linkedCover = _buildCoverFromUri(
        epubCoverUri,
        fallbackIcon,
      );
      if (linkedCover != null) return linkedCover;
    }
    return _coverPlaceholderIcon(fallbackIcon);
  }

  MediaItem _srtBookMediaItem(SrtBook book) {
    final String? ownCoverPath = _existingCoverFilePath(book.coverPath);
    final String? imageUrl = ownCoverPath != null
        ? Uri.file(ownCoverPath).toString()
        : _epubCoverUrisByBookKey[book.bookKey];
    // BUG-728：EPUB-backed 有声书在书架只以 SRT 卡出现（其 EPUB 卡被过滤），进度
    // 复用同一本 EpubBooks 行已算好的 position/duration（含听书 normCharOffset 回退）。
    // 无 EPUB backing 的纯字幕书没有字符进度真值，退回 0/1（进度条按 [_srtBookHasProgress]
    // 门控不渲染，不灌水）。
    final ({int position, int duration})? prog =
        _epubProgressByBookKey[book.bookKey];
    return MediaItem(
      // BUG-1018 (A3)：standalone SRT 书（bookKey 空串哨兵）用自己的稳定身份
      // `hoshi://srtbook/<uid>`——以前所有 standalone SRT 书共享
      // mediaIdentifierFor('')，override 书名/封面互相踩、作者保存静默 no-op。
      // EPUB 配对行照旧走 bookKey 身份（与 EPUB 卡同源，进度/override 共享）。
      mediaIdentifier: book.bookKey.isNotEmpty
          ? ReaderFushiSource.mediaIdentifierFor(book.bookKey)
          : ReaderFushiSource.mediaIdentifierForSrtUid(book.uid),
      title: book.title,
      // BUG-1018 (A3)：standalone SRT 书作者列真值在 srt_books.author，回填供
      // 编辑对话框预填/保存往返。EPUB 配对行作者真值在 epubBooks.author（编辑
      // 保存按 bookKey 写穿），此处不冒充。
      author: book.bookKey.isEmpty ? book.author : null,
      mediaTypeIdentifier: ReaderFushiSource.instance.mediaType.uniqueKey,
      // 反馈 Ndnxy3mNdG：阅读器只能由配对书**当前**的 format 经唯一派生点
      // [ReaderFushiSource.mediaSourceKeyFor] 现算。以前写死 EPUB 阅读器，旧版
      // 给 PDF 挂上的有声书一打开就是 EPUB 阅读器 + 白屏正文。书架上还没有配对书
      // 行（standalone 字幕书正文未生成）时按 EPUB——生成的正文本就是 EPUB。
      mediaSourceIdentifier: srtBookMediaSourceKey(
        book,
        formatOf: (String key) => _bookFormatByBookKey[key],
      ),
      position: prog?.position ?? 0,
      duration: prog?.duration ?? 1,
      canDelete: false,
      canEdit: true,
      imageUrl: imageUrl,
    );
  }

  /// BUG-728：SRT 卡是否有可展示的阅读进度真值。仅 EPUB-backed 有声书（其 bookKey
  /// 命中 [_epubProgressByBookKey]，进度来自共享的 EpubBooks 行 + reader_positions）
  /// 才画进度条；纯字幕书无字符进度，返回 false，保持无进度条（不显永远空的条）。
  bool _srtBookHasProgress(SrtBook book) =>
      book.bookKey.isNotEmpty &&
      _epubProgressByBookKey.containsKey(book.bookKey);

  /// 点 / Enter / 手柄 A 激活 SRT 卡：刮削过（[_itemScrapeKeyForSrt] 非 null）先进
  /// 元数据详情页，没刮削的照旧直接开书（同 [_activateEpubCard]）。
  Future<void> _activateSrtCard(SrtBook book) async {
    if (_itemScrapeKeyForSrt(book) != null) {
      await _pushSrtDetail(book);
      return;
    }
    await _openSrtBook(book);
  }

  Future<void> _openSrtBook(SrtBook book) async {
    if (book.bookKey.isEmpty) {
      FushiToast.show(msg: t.srt_epub_not_ready, severity: ToastSeverity.error);
      return;
    }
    // BUG-456: SRT books must use the normal media entry so AppModel registers
    // the reader source; direct page pushes leave currentMediaSource null.
    // 反馈 Ndnxy3mNdG：源按卡上派生好的 mediaSourceIdentifier 取（与 EPUB 卡
    // `item.getMediaSource` 同一条路），不写死 [ReaderFushiSource]。
    final MediaItem item = _srtBookMediaItem(book);
    await appModel.openMedia(
      ref: ref,
      mediaSource: item.getMediaSource(appModel: appModel),
      item: item,
    );
  }

  /// 字幕书 / 有声书卡的长按菜单：与书卡同一份登记表（[BookMenuAction]），按卡片
  /// 种类（[BookMenuHost.forSrtBook]）派生，不再另抄一份清单（BUG-5827）。
  List<DialogAction> _srtExtraActions(
    BuildContext dialogContext,
    SrtBook book, {
    VoidCallback? removeFromCollection,
    bool fromDetailPage = false,
  }) => _bookMenuActions(
    _BookMenuTarget.srtCard(
      book: book,
      item: _srtBookMediaItem(book),
      menuContext: dialogContext,
      removeFromCollection: removeFromCollection,
      fromDetailPage: fromDetailPage,
    ),
  );

  /// 书卡 / 字幕书卡菜单的唯一构建点（BUG-5827）：按 [BookMenuAction] 的声明顺序，
  /// 只取登记在本卡种类上的动作；有声工作台入口组由 [BookMenuAction.audioWorkbench]
  /// 一处排序（组内各项在 [_bookMenuAction] 里自己返回空，或像独立字幕书的「重新导入」
  /// 那样留在原来的快捷位）。
  List<DialogAction> _bookMenuActions(_BookMenuTarget target) {
    // 本菜单是书卡通往**别的模块**的集散地（听书 / 漫画 / 在线服务），一次快照后
    // 逐条按模块过滤：被关掉的模块不留可点位置。
    final ModuleVisibility modules = _moduleVisibility;
    return <DialogAction>[
      for (final BookMenuAction action in BookMenuAction.values)
        if (action.hosts.contains(target.host))
          ..._bookMenuAction(action, target, modules),
    ];
  }

  /// [action] 在 [target] 这张卡上的菜单项（运行时条件不满足时为空）。
  ///
  /// [BookMenuAction.hosts] 已经决定了这张卡上**有没有**这一项；这里只判运行时条件，
  /// 并按卡片身份分派（书卡的标签 / 合集 / 隐私 / 删除落在 `epub_books`，字幕书卡的落在
  /// `srt_books`）。[_BookMenuTarget.menuContext] 是要收起的那个菜单的 context。
  List<DialogAction> _bookMenuAction(
    BookMenuAction action,
    _BookMenuTarget target,
    ModuleVisibility modules,
  ) {
    final MediaItem item = target.item;
    final String bookKey = target.bookKey;
    final SrtBook? book = target.srtBook;
    final BuildContext menu = target.menuContext ?? context;
    final bool listening = modules.isEnabled(ModuleId.listening);
    switch (action) {
      case BookMenuAction.delete:
        return <DialogAction>[
          DialogDangerAction(
            label: t.dialog_delete,
            onPressed: book == null
                ? () => _confirmDeleteEpub(item, bookKey)
                : () async {
                    Navigator.pop(menu);
                    await _confirmDeleteSrtBook(book);
                  },
          ),
        ];
      case BookMenuAction.removeFromCollection:
        // 合集详情页成员卡：补「移出合集」（网格右键 / 长按与键盘/手柄长按 A 都走这
        // 一个菜单，BUG-2969）。排在整理段最前：整理段只平铺前
        // [MediaItemDialogFrame.organizeMaxRows] 行，排在后面会被挤进「更多 ›」。
        return _removeFromCollectionActions(menu, target.removeFromCollection);
      case BookMenuAction.relocateMissingAudio:
        // 2026-10 体验优化：「音频文件丢失」此前只在角标 Tooltip 里（触屏看不到），
        // 菜单里只有一颗不说原因的「重新定位文件」快捷键。改为列表首项，文案把
        // 原因和动作一起说出来。
        if (book == null || !_srtBookHasMissingAudio(book) || !listening) {
          return const <DialogAction>[];
        }
        return <DialogAction>[
          DialogListAction(
            label: '${t.audiobook_audio_missing} · ${t.audiobook_relocate}',
            icon: Icons.find_replace_outlined,
            group: DialogActionGroup.content,
            onPressed: () async {
              Navigator.pop(menu);
              await _relocateSrtBookAudio(book);
            },
          ),
        ];
      case BookMenuAction.missingAudioHandling:
        // 反馈 IHgBrvHizT：断链书卡此前只有「重新定位」一条出路（且随听书模块门控），
        // 错误态副行关不掉。这几项都在书架卡菜单里就能处理、不用进书，也不通往别的
        // 模块，所以不按模块过滤；每一项都有对应的撤销项。
        if (book == null) return const <DialogAction>[];
        return _srtMissingAudioActions(menu, book);
      case BookMenuAction.illustrations:
        // 「查看插画」不属于有声流程：低频项，收进「更多」（#4b）。字幕书卡只在该
        // bookKey 有 EpubBooks 行（[_epubBackedBookKeys] = extractDir 存在）时展示
        // （TODO-1191）；复用同一 [_openIllustrations]（无插图时页面友好占位）。
        if (book != null && !_epubBackedBookKeys.contains(bookKey)) {
          return const <DialogAction>[];
        }
        return <DialogAction>[
          DialogListAction(
            label: t.view_illustrations,
            icon: Icons.image_outlined,
            group: DialogActionGroup.content,
            onPressed: () => _openIllustrations(item, bookKey),
          ),
        ];
      case BookMenuAction.audioWorkbench:
        return _bookMenuAudioWorkbench(target, modules);
      case BookMenuAction.importAudiobook ||
          BookMenuAction.reimportAudiobook ||
          BookMenuAction.removeAudiobook ||
          BookMenuAction.importMangaAudio ||
          BookMenuAction.makeAudiobook ||
          BookMenuAction.mangaAudioWorkbench:
        // 由 [BookMenuAction.audioWorkbench] 一处排（拍板 Ew0AxAgycu）。
        return const <DialogAction>[];
      case BookMenuAction.attachEpub:
        // 「添加书籍文件」：下载 + 自动转录出来的有声书正文是 cue 生成的，拿到对应
        // EPUB 后此前无处可配（反馈 Q0kWQNkF2f / Ulw9gIyZGk）。EPUB 有声书的配对行
        // 已有用户的正文，不给。
        if (book == null || !listening || !srtBookCanAttachEpub(book)) {
          return const <DialogAction>[];
        }
        return <DialogAction>[
          DialogQuickAction(
            label: t.srt_book_attach_epub,
            icon: FushiIcons.books,
            onPressed: () async {
              Navigator.pop(menu);
              await _attachEpubToSrtBook(book);
            },
          ),
        ];
      case BookMenuAction.remoteAudiobookDownload:
        // BUG-2505：本地已有这本书、还没有它的有声书、而对端有配套有声书 → 给一个
        // 显式的补拉入口。远端卡按「本端已有」被整条藏掉后，这里是唯一能到达对端
        // 有声书的地方（候选表见 [_RemoteBookState.audiobookOnly]）。
        if (!listening || _remoteAudiobookOnlyFor(bookKey) == null) {
          return const <DialogAction>[];
        }
        return <DialogAction>[
          DialogListAction(
            label: t.remote_book_audiobook_download,
            icon: FushiIcons.cloudDownload,
            group: DialogActionGroup.content,
            onPressed: () => _downloadRemoteAudiobookOnly(
              _remoteAudiobookOnlyFor(bookKey)!,
              bookKey,
            ),
          ),
        ];
      case BookMenuAction.remoteAudiobookRefetch:
        // 本机已有有声书、对端也有：host 上重新转录 / 换了字幕之后，从这里把新字幕
        // （或整本有声书）重新拉回来。只更新字幕不动音频，进度 / 断点 / 统计都保留。
        // host 上这本在本机下载之后换过音频 / 字幕时，「重新下载」改叫「下载更新」并
        // 排到第一项（书卡副行同时提示「对端有更新」）。
        if (!listening) return const <DialogAction>[];
        // 纯字幕（standalone）有声书：判据是「对端按 uid 列着这本独立字幕书」
        // （[_remoteSrtRefetchFor]）——BUG-4197：收下来的字幕书 bookKey 指向收端再生成
        // 的正文，不再为空，按 bookKey 为空判会把入口藏掉。
        if (book != null && _remoteSrtRefetchFor(book.uid) != null) {
          final bool updateAvailable = _remoteAudiobookHasUpdate(
            remoteAudiobookRevisionKeyForSrt(book.uid),
          );
          return _remoteRefetchActions(
            updateAvailable: updateAvailable,
            refreshSubtitles: () async {
              final RemoteAudiobookInfo remote = _remoteSrtRefetchFor(
                book.uid,
              )!;
              Navigator.pop(menu);
              await _refetchRemoteSrtAudiobook(remote, subtitlesOnly: true);
            },
            redownload: () async {
              final RemoteAudiobookInfo remote = _remoteSrtRefetchFor(
                book.uid,
              )!;
              Navigator.pop(menu);
              await _refetchRemoteSrtAudiobook(
                remote,
                subtitlesOnly: false,
                updateOnly: updateAvailable,
              );
            },
          );
        }
        // 书的有声书（对端按 bookKey 列）：书卡，以及顶替书卡的 EPUB 有声书卡——
        // 本机有了有声书，书卡就被有声书卡藏掉了，入口只挂在书卡上等于够不到。
        if (bookKey.isEmpty || _remoteAudiobookRefetchFor(bookKey) == null) {
          return const <DialogAction>[];
        }
        final bool updateAvailable = _remoteAudiobookHasUpdate(
          remoteAudiobookRevisionKeyForBook(bookKey),
        );
        return _remoteRefetchActions(
          updateAvailable: updateAvailable,
          refreshSubtitles: () => _refetchRemoteAudiobook(
            _remoteAudiobookRefetchFor(bookKey)!,
            bookKey,
            subtitlesOnly: true,
          ),
          redownload: () => _refetchRemoteAudiobook(
            _remoteAudiobookRefetchFor(bookKey)!,
            bookKey,
            subtitlesOnly: false,
            updateOnly: updateAvailable,
          ),
          keepLocal: _remoteAudiobookInConflict(bookKey)
              ? () => _keepLocalAudiobookVersion(bookKey)
              : null,
        );
      case BookMenuAction.rename:
        // 三库页对称：视频卡 / 游戏卡的菜单里「重命名」都排在列表项首位。落的是显示名
        // 覆盖层，epub_books.title / srt_books.title 不动（同 bookKey 换身份的理由）。
        return <DialogAction>[
          DialogListAction(
            label: t.book_rename,
            icon: Icons.drive_file_rename_outline,
            slot: ItemMenuSlot.edit,
            onPressed: () => _renameBook(menu, item),
          ),
        ];
      case BookMenuAction.detail:
        // 元数据详情页（与视频卡「详情」同一套海报面板外观）：封面 / 刮削资料 /
        // 进度 / 开始阅读 / 刮削。
        // 漫画的详情页就是作品页（[BookMenuAction.mangaSeries]），不再另开一张；
        // 从详情页「管理本书」打开时详情页已在栈上。
        if (target.fromDetailPage || _isMangaItem(item)) {
          return const <DialogAction>[];
        }
        return <DialogAction>[
          DialogListAction(
            label: t.book_detail_open_action,
            icon: FushiIcons.info,
            slot: ItemMenuSlot.primary,
            onPressed: book == null
                ? () => _openEpubDetail(item)
                : () => _openSrtDetail(menu, book),
          ),
        ];
      case BookMenuAction.refreshFromSource:
        // 只标记、不自动刷新（拍板台 1DaVBFXQEIb）：扫描发现原件变了的书才有这一项。
        final int? changedSourceId = ref
            .read(bookSourceConditionsProvider)
            .valueOrNull?[bookKey]
            ?.changedSourceId;
        if (changedSourceId == null) return const <DialogAction>[];
        return <DialogAction>[
          DialogListAction(
            label: t.book_source_refresh_action,
            icon: FushiIcons.refresh,
            group: DialogActionGroup.content,
            onPressed: () async {
              Navigator.pop(menu);
              await _refreshBookFromSource(bookKey, changedSourceId);
            },
          ),
        ];
      case BookMenuAction.fileLocation:
        // 桌面才有文件管理器契约（[currentRevealHost] 在移动端返回 null）——整条隐藏，
        // 而不是画一个点了没反应的按钮。漫画卷要手改 mokuro 数据时，这一条直接把书目录
        // 里的 manga.json 选中，省掉「书在哪个 bookKey 目录」这层猜。
        if (currentRevealHost() == null) return const <DialogAction>[];
        return <DialogAction>[
          DialogListAction(
            label: t.media_file_location_open,
            icon: FushiIcons.folderOpen,
            slot: ItemMenuSlot.more,
            onPressed: () => _openBookFileLocation(bookKey),
          ),
        ];
      case BookMenuAction.stats:
        // 右键 / 长按反查本书的学习统计。身份带上字幕书 uid：后台听书时钟对字幕书
        // 按 uid 记账（`SessionBookInfo.studyMediaKey`），与删统计同口径。
        return <DialogAction>[
          DialogListAction(
            label: t.media_stats_action,
            icon: FushiIcons.statistics,
            group: DialogActionGroup.progress,
            onPressed: () => _openItemStatistics(item, <String>{
              if (bookKey.isNotEmpty) bookKey,
              if (book != null) book.uid,
            }),
          ),
        ];
      case BookMenuAction.tracking:
        // 追踪（MangaBaka / AniList）：链接、待确认的匹配、手动搜索。
        final VoidCallback? track = _bookTrackingEntry(target, modules);
        if (track == null) return const <DialogAction>[];
        return <DialogAction>[
          DialogListAction(
            label: t.media_tracking_track_action,
            icon: FushiIcons.tracking,
            group: DialogActionGroup.progress,
            onPressed: track,
          ),
        ];
      case BookMenuAction.completed:
        // 有声书完成状态与书共用同一 EpubBooks.completedAt（按 bookKey）。
        final bool completed = _completedBookKeys.contains(bookKey);
        return <DialogAction>[
          DialogListAction(
            label: completed
                ? t.book_mark_uncompleted_action
                : t.book_mark_completed_action,
            icon: completed ? Icons.check_circle : Icons.check_circle_outline,
            group: DialogActionGroup.progress,
            slot: ItemMenuSlot.primary,
            selected: completed,
            onPressed: () => _toggleBookCompleted(bookKey),
          ),
        ];
      case BookMenuAction.resetProgress:
        // 误点开一本书后把它变回「没读过」：进度归零 + 取消读完 + 离开继续阅读，
        // 学习记录可选只撤最近一次 / 全清（默认不动），见 [_resetBookReadingState]。
        // 后台听书时钟对字幕书按 uid 记账，所以统计身份带上 uid。
        return <DialogAction>[
          DialogListAction(
            label: t.library_progress_reset_action,
            icon: Icons.restart_alt_outlined,
            group: DialogActionGroup.progress,
            onPressed: () =>
                _resetBookReadingState(item, bookKey, srtUid: book?.uid),
          ),
        ];
      case BookMenuAction.scrapeCover:
        // 统一三库页刮削入口：卡菜单直达「在线刮削封面」（拍板 left3612：有声书 /
        // 字幕书卡同样直挂）。流程与详情页「刮削」同一个 [_scrapeBookItem]，封面落
        // override 层。刮削要打第三方 API，属「在线服务」模块。
        if (!modules.isEnabled(ModuleId.services)) {
          return const <DialogAction>[];
        }
        return <DialogAction>[
          DialogListAction(
            label: t.book_scrape_cover,
            icon: FushiIcons.imageSearch,
            slot: ItemMenuSlot.edit,
            onPressed: () async {
              Navigator.pop(menu);
              await _scrapeBookItem(item);
            },
          ),
        ];
      case BookMenuAction.addToCollection:
        // 单卡「加入合集」：与批量三档共用同一 DAO 路径。合集详情页成员卡语境（已注入
        // 「移出合集」）不显示——同一条目在详情页语境下再加合集没有意义。书卡身份从
        // bookKey 起步、落库前换算成 uid（v83 成员表键）；字幕书卡 entryKey = uid。
        if (target.removeFromCollection != null) {
          return const <DialogAction>[];
        }
        return <DialogAction>[
          DialogListAction(
            label: t.add_to_collection,
            icon: Icons.collections_bookmark_outlined,
            onPressed: book == null
                ? () => _addEpubToCollection(item, bookKey)
                : () async {
                    Navigator.pop(menu);
                    await _addSrtToCollection(book);
                  },
          ),
        ];
      case BookMenuAction.tags:
        // 统一三库页卡菜单：与视频 / 游戏卡对称含「标签」项（用户 2026-07-28 拍板推翻
        // TODO-455）。书卡身份 = bookKey，字幕书卡身份 = SrtBooks.uid。
        return <DialogAction>[
          DialogListAction(
            label: t.tag_label,
            icon: Icons.sell_outlined,
            onPressed: () => _openMediaTagPicker(
              book == null
                  ? MediaRef(kind: MediaKind.epub, entryKey: bookKey)
                  : MediaRef(kind: MediaKind.srt, entryKey: book.uid),
            ),
          ),
        ];
      case BookMenuAction.workLinks:
        // 跨模块「同一作品」（作品图谱）：书没有详情页，区块装进弹窗。有声书卡与书卡
        // 是同一本书，端点同为 (book, bookKey)。
        return <DialogAction>[
          DialogListAction(
            label: t.media_link_add,
            icon: FushiIcons.link,
            slot: ItemMenuSlot.edit,
            onPressed: () =>
                _showWorkLinks((kind: MediaLinkKind.book, key: bookKey)),
          ),
        ];
      case BookMenuAction.privacy:
        // 隐私：分级与 NSFW。书卡（本地书 / 漫画没有外部分级可依）身份 = bookKey；
        // 字幕书卡身份 = SrtBooks.uid（与书卡一样有公开 / 私密 / 上锁三级）。
        return <DialogAction>[
          mediaPrivacyAction(
            context,
            db: appModel.database,
            kind: book == null ? TagHostKind.epub : TagHostKind.srt,
            entryKey: book == null ? bookKey : book.uid,
            title: item.title,
          ),
        ];
      case BookMenuAction.profile:
        return <DialogAction>[
          DialogListAction(
            label: t.profile_book_profile,
            icon: Icons.account_circle_outlined,
            group: DialogActionGroup.settings,
            onPressed: () => _openBookProfilePicker(item, bookKey),
          ),
        ];
      case BookMenuAction.language:
        // 内容语言：决定正文用哪条字体链，写在**承载正文**的那一行。书卡与 EPUB
        // 有声书配对行的正文是 epub_books 行（阅读器开书读 EpubBooks.language）；正文
        // 由字幕生成 / 没有书行的字幕书，阅读器读的是 SrtBooks.language
        // （_applySrtBookLanguage）。SRT 文件本身不声明语言，只能手动指定。
        return <DialogAction>[
          DialogListAction(
            label: t.book_language_action,
            icon: Icons.translate,
            group: DialogActionGroup.settings,
            onPressed: book == null || !srtBookCanAttachEpub(book)
                ? () => _openBookLanguagePicker(bookKey)
                : () => _openSrtBookLanguagePicker(menu, book),
          ),
        ];
      case BookMenuAction.cssEditor:
        return <DialogAction>[
          DialogListAction(
            label: t.book_css_editor_edit_css,
            icon: Icons.code_outlined,
            group: DialogActionGroup.settings,
            onPressed: () {
              Navigator.pop(menu);
              _openCssEditor(bookKey);
            },
          ),
        ];
      case BookMenuAction.convertFormat:
        // 「书 ↔ 漫画」转化：恰好是「这本书用哪个阅读器打开」的开关。方向由当前卡
        // 自己的源标识决定（`mediaSourceIdentifier` 由 `EpubBooks.format` 派生）。
        //
        // ⚠️ 模块门控**只关一个方向**：漫画关掉时不再提供「转成漫画」（那是把书送进
        // 一个够不到的库）；反向的「转回书」**恒可用**——已经是 manga 格式的书被
        // [filterShelfEntriesByMangaSplit] 从普通书架排除、漫画库又不可达，把回程也
        // 关掉就等于把这些书永久锁死。
        final bool isManga = _isMangaItem(item);
        if (!isManga && !modules.isEnabled(ModuleId.manga)) {
          return const <DialogAction>[];
        }
        return <DialogAction>[
          DialogListAction(
            label: isManga
                ? t.book_convert_to_book_action
                : t.book_convert_to_manga_action,
            icon: isManga ? FushiIcons.books : FushiIcons.readingMode,
            group: DialogActionGroup.content,
            onPressed: () => _convertBookFormat(
              bookKey,
              isManga ? BookFormatTarget.book : BookFormatTarget.manga,
            ),
          ),
        ];
      case BookMenuAction.mangaOcr:
        // 此前单卷的 OCR 只在作品页 / 有声漫画工作台里（反馈 xermqKZnVP：藏得太深）。
        if (!_isMangaItem(item) || !modules.isEnabled(ModuleId.manga)) {
          return const <DialogAction>[];
        }
        return <DialogAction>[
          DialogListAction(
            label: t.manga_library_ocr_action,
            icon: FushiIcons.ocr,
            group: DialogActionGroup.content,
            onPressed: () {
              Navigator.pop(menu);
              unawaited(
                enqueuePendingMangaOcrForBooks(
                  context: context,
                  appModel: appModel,
                  registry: ref.read(mangaOcrJobRegistryProvider),
                  bookKeys: <String>[bookKey],
                ),
              );
            },
          ),
        ];
      case BookMenuAction.mangaSeries:
        // 漫画作品页：卡片点击已经先进这里，但键盘/手柄用户长按 A 弹的是本对话框，
        // 没有这一条就只能从对话框退出去再确认一次卡片。从作品页「管理本卷」打开时
        // 不给（作品页已在栈上）。
        if (!_isMangaItem(item) ||
            !modules.isEnabled(ModuleId.manga) ||
            target.fromDetailPage) {
          return const <DialogAction>[];
        }
        return <DialogAction>[
          DialogListAction(
            label: t.manga_series_open_series,
            icon: FushiIcons.readingMode,
            slot: ItemMenuSlot.primary,
            onPressed: () {
              Navigator.pop(context);
              unawaited(
                Navigator.of(context).push(
                  adaptivePageRoute<void>(
                    context: context,
                    zoomFromCard: true,
                    builder: (BuildContext context) => MangaSeriesPage(
                      target: _mangaSeriesTarget(bookKey, item),
                    ),
                  ),
                ),
              );
            },
          ),
        ];
      case BookMenuAction.floatingLyric:
        // TODO-291 阶段2：「悬浮字幕」= 用该书起一个后台听书会话（无正在播则用该书
        // 启动 + 拉起悬浮窗），该书已是活动会话则改为「关闭悬浮字幕」。属听书模块；
        // 平台门 = 有原生悬浮窗后端（FloatingLyricChannel.supported）。
        if (!(FloatingLyricChannel.supported && listening)) {
          return const <DialogAction>[];
        }
        final bool active = _isBackgroundListeningBook(bookKey);
        return <DialogAction>[
          DialogListAction(
            label: active
                ? t.floating_lyric_stop_action
                : t.floating_lyric_toggle_action,
            icon: active
                ? Icons.subtitles_off_outlined
                : Icons.subtitles_outlined,
            group: DialogActionGroup.progress,
            selected: active,
            onPressed: () => _toggleFloatingLyricFromShelf(bookKey),
          ),
        ];
    }
  }

  /// 「追踪」的可用性与实现，菜单与详情页共用；null = 这张卡上没有。
  VoidCallback? _bookTrackingEntry(
    _BookMenuTarget target,
    ModuleVisibility modules,
  ) =>
      BookMenuAction.tracking.hosts.contains(target.host) &&
          isMediaTrackingEnabled(modules)
      ? target.closing(() => _openBookTracking(target.bookKey))
      : null;

  /// 有声工作台入口组（拍板 Ew0AxAgycu 方案 a，见 [bookCardAudioWorkbenchActions]）：
  /// 「导入」在上、「制作」紧随，同为工作台级、都不进「更多」。每一项先看登记表
  /// 再看运行时条件。
  ///
  /// * 小说书卡：导入有声书 → 制作有声书；
  /// * 有声书卡（配对行）：重新导入（音频 + 字幕两半）→ 制作有声书（同一本书，工作室
  ///   本就支持已有音频的书：替换提醒、重新生成所选、补未配音句子、导出）→ 移除有声书
  ///   （只删有声书、保留书，拍板 pr4880b）；
  /// * 独立字幕书卡：重新导入（与有声书卡同组同外观，拍板 pr4881c）；
  /// * 漫画卡：导入有声漫画 → 有声漫画工作台（受漫画模块门控，导入与工作台里的导入
  ///   步骤同一个函数 [pickAndImportMangaAudio]）。
  List<DialogAction> _bookMenuAudioWorkbench(
    _BookMenuTarget target,
    ModuleVisibility modules,
  ) {
    final _BookAudioEntries entries = _bookAudioEntries(target, modules);
    return bookCardAudioWorkbenchActions(
      importAudiobook: entries.importAudiobook,
      reimportAudiobook: entries.reimportAudiobook,
      removeAudiobook: entries.removeAudiobook,
      makeAudiobook: entries.makeAudiobook,
      importMangaAudio: entries.importMangaAudio,
      openMangaWorkbench: entries.openMangaWorkbench,
      mangaWorkbenchStatus: () =>
          MangaAudioWorkbenchEntry.statusLine(context, target.bookKey),
    );
  }

  /// 有声入口的可用性与实现，菜单与详情页共用这一份判据；null = 这张卡上没有该入口。
  _BookAudioEntries _bookAudioEntries(
    _BookMenuTarget target,
    ModuleVisibility modules,
  ) {
    bool offers(BookMenuAction a) => a.hosts.contains(target.host);
    final MediaItem item = target.item;
    final String bookKey = target.bookKey;
    final bool listening = modules.isEnabled(ModuleId.listening);
    // 「导入有声书」只给能挂有声书的书（EPUB / PDF）；ctl 挂音频的拒绝分支与这里
    // 共用 [BookFormat.supportsAudiobook]。「有声书工作室」的判据只在
    // [audiobookStudioAvailable]（阅读器听书入口与有声书面板同一个）。
    final bool canAttachAudiobook =
        offers(BookMenuAction.importAudiobook) &&
        ReaderFushiSource.mediaItemSupportsAudiobook(item) &&
        listening;
    final SrtBook? srtBook = target.srtBook;
    final SrtBook? reimportBook =
        offers(BookMenuAction.reimportAudiobook) && listening ? srtBook : null;
    // 「移除有声书」只给配对行（I1 单一判据 [isPairedSrtBookRow]）：它名下的有声书
    // 删掉后书还在；正文由字幕生成 / 没有书行的字幕书没有「另一半」，删它就是
    // 「删除」。不随听书模块门控：书架上就能处理卡住的书，不用先进阅读器。
    final SrtBook? removeBook =
        offers(BookMenuAction.removeAudiobook) &&
            srtBook != null &&
            isPairedSrtBookRow(uid: srtBook.uid, bookKey: srtBook.bookKey)
        ? srtBook
        : null;
    final bool canOpenAudiobookStudio =
        offers(BookMenuAction.makeAudiobook) &&
        audiobookStudioAvailable(
          format: ReaderFushiSource.formatForMediaSourceKey(
            item.mediaSourceIdentifier,
          ),
          listeningEnabled: listening,
          bookKey: bookKey,
          subtitleBookUid: target.srtBook?.uid,
        );
    final bool canOpenMangaWorkbench =
        offers(BookMenuAction.mangaAudioWorkbench) &&
        _isMangaItem(item) &&
        modules.isEnabled(ModuleId.manga) &&
        MangaAudioWorkbenchEntry.isAvailable;
    return (
      importAudiobook: canAttachAudiobook
          ? target.closing(() => _openAudiobookImport(item, bookKey))
          : null,
      reimportAudiobook: reimportBook == null
          ? null
          : target.closing(() => _openSrtBookReimport(reimportBook)),
      removeAudiobook: removeBook == null
          ? null
          : target.closing(() => _removeAudiobookFromShelf(removeBook)),
      makeAudiobook: canOpenAudiobookStudio
          ? target.closing(() => _openAudiobookStudio(bookKey))
          : null,
      importMangaAudio:
          offers(BookMenuAction.importMangaAudio) &&
              canOpenMangaWorkbench &&
              listening
          ? target.closing(() => _importMangaAudio(bookKey))
          : null,
      openMangaWorkbench: canOpenMangaWorkbench
          ? target.closing(
              () => MangaAudioWorkbenchEntry.open(context, bookKey: bookKey),
            )
          : null,
    );
  }

  /// 有声书卡「移除有声书」（拍板 pr4880b）：只删有声书、保留书，走与有声工作台
  /// 「删除有声书」同一个 [confirmAndRemoveAudiobook]（按身份级联删配对行与 cue）。
  /// 以「引用原文件」导入、被旧版删掉有声书的存量书，配对行残留、书架上仍是有声书卡，
  /// 此前只能用整本删除的「删除」。
  Future<void> _removeAudiobookFromShelf(SrtBook book) async {
    final bool removed = await confirmAndRemoveAudiobook(
      context: context,
      repo: AudiobookRepository(appModel.database),
      bookKey: book.bookKey,
      message: t.audiobook_card_remove_confirm,
    );
    if (!removed || !mounted) return;
    _refreshSrtBooks();
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    _rebuild(() {});
  }

  /// 正文由字幕生成 / 没有书行的字幕书的内容语言（SrtBooks.language，阅读器开书时
  /// 由 _applySrtBookLanguage 读）。选择器 UI 与书 / 词典共用。
  Future<void> _openSrtBookLanguagePicker(
    BuildContext dialogContext,
    SrtBook book,
  ) async {
    Navigator.pop(dialogContext);
    final String? inherited = await declaredContentLanguage(
      appModel.database,
      MediaKind.srt,
      book.uid,
      own: null,
    );
    if (!mounted) return;
    await showContentLanguagePicker(
      context: context,
      title: t.book_language_action,
      description: t.book_language_description,
      current: book.language,
      autoDetected: inheritedContentLanguageLabel(inherited),
      onSelected: (String? tag) =>
          appModel.database.updateSrtBookLanguage(book.uid, tag),
    );
  }

  /// 单卡「加入合集」（SRT/有声书卡菜单入口）：弹共享的合集选择弹窗（新建合集
  /// 默认名 = 该书标题剥卷号，与批量档1同款推导）；加入成功后按
  /// [_combineAddToExisting] 同款刷新（重取分组映射 + 重绘）。
  Future<void> _addSrtToCollection(SrtBook book) async {
    final bool added = await showAddToCollectionDialog(
      context: context,
      database: appModel.database,
      members: <CollectionMemberAddition>[
        CollectionMemberAddition.of(MediaKind.srt, book.uid),
      ],
      isMemberVisible: _isCollectionMemberVisible,
      // P4：用户看到的默认合集名用改名后的显示名（身份 entryKey 仍是 raw uid）。
      defaultNewName: deriveSeriesDefaultName(<String>[
        _srtDisplayTitle(book),
      ], fallback: t.series_default_name),
    );
    if (!added || !mounted) return;
    _shelfMapsFuture = _loadShelfMaps();
    _rebuild(() {});
  }

  Future<void> _showSrtBookDialog(
    SrtBook book, {
    VoidCallback? removeFromCollection,
    bool fromDetailPage = false,
  }) async {
    final MediaItem item = _srtBookMediaItem(book);
    final double? fraction = _srtBookHasProgress(book)
        ? _menuReadFraction(item)
        : null;
    await showMediaItemActions(
      context: context,
      builder: (ctx) => MediaItemDialogPage(
        item: item,
        isHistory: true,
        nsfw: MediaNsfwTarget.srtBook(book.uid),
        // 与书卡同一条规则：右键菜单不放主动作；正文还没生成的字幕书打不开，也不放。
        showLaunchAction: !fromDetailPage && book.bookKey.isNotEmpty,
        launchInMenu: false,
        launchLabel: _menuReadLabel(fraction ?? 0),
        onLaunch: () => unawaited(_openSrtBook(book)),
        progressLabel: fraction == null ? null : _menuProgressLabel(fraction),
        progress: fraction != null && fraction > 0 ? fraction : null,
        // TODO-1094：SRT 无自选封面且未关联 EPUB 封面时，长按对话框显示与网格
        // `_buildSrtCover` 同判据的占位图标（耳机/字幕），而非整块隐藏封面区。
        coverFallbackIcon: isEpubBackedAudiobookSrt(book)
            ? FushiIcons.audiobook
            : Icons.subtitles_outlined,
        extraActions: (_) => _srtExtraActions(
          ctx,
          book,
          removeFromCollection: removeFromCollection,
          fromDetailPage: fromDetailPage,
        ),
      ),
    );
    if (mounted) _rebuild(() {});
  }

  /// TODO-935 ①A：字幕书引用导入后原音频被移动/删除 → 任一 audioPaths 断链。
  /// 仅对 files 模式（audioPaths）判定；folder 模式（audioRoot）不在本期范围。
  /// 「重新定位」只看断链本身，不看用户是否关过提示——关了提示照样能重新定位。
  bool _srtBookHasMissingAudio(SrtBook book) =>
      _srtMissingAudio.hasMissingAudio(book);

  /// 「从原件刷新」（拍板台 1DaVBFXQEIb）：确认后由扫描引擎拿来源 [sourceId] 里变更后的
  /// 原件按原条目重建这本书（书 ID / 进度 / 统计不动），结果用 toast 报出来——章节结构
  /// 变了、挂着有声书时如实提示「位置 / 对齐可能对不上」，不静默。
  Future<void> _refreshBookFromSource(String bookKey, int sourceId) async {
    final bool confirmed = await showFushiConfirmDialog(
      context: context,
      title: t.book_source_refresh_action,
      message: t.book_source_refresh_confirm,
      confirmLabel: t.book_source_refresh_action,
      icon: FushiIcons.refresh,
    );
    if (!confirmed || !mounted) return;
    final FushiDatabase db = appModel.database;
    try {
      final EpubBookRow? book = await db.getEpubBook(bookKey);
      final MediaSourceRow? source = await db.getMediaSourceById(sourceId);
      final BookSourceRefresh? refreshed = book == null || source == null
          ? null
          : await SourceLibraryScanner(
              db,
              transcribeAudiobook: null,
            ).refreshBookFromSource(source, book.uid);
      if (refreshed == null) {
        FushiToast.show(msg: t.book_source_refresh_not_needed);
      } else {
        // epub_books.title 派生跨设备主键。与书架重命名共用显示名覆盖，不重键。
        final ReaderFushiSource reader = ReaderFushiSource.instance;
        if (refreshed.shouldUpdateTitle(
          reader.overrideTitleForBookKey(bookKey),
        )) {
          await reader.setOverrideTitleFromMediaItem(
            item: reader.overrideTitleMediaItemForIdentifier(
              ReaderFushiSource.mediaIdentifierFor(bookKey),
            ),
            title: refreshed.sourceTitle == book?.title
                ? null
                : refreshed.sourceTitle,
          );
        }
        final bool caveat =
            refreshed.structureChanged || refreshed.hasAudiobook;
        FushiToast.show(
          msg: <String>[
            t.book_source_refresh_done,
            if (refreshed.structureChanged)
              t.book_source_refresh_positions_hint,
            if (refreshed.hasAudiobook) t.book_source_refresh_audiobook_hint,
          ].join('\n'),
          severity: caveat ? ToastSeverity.warning : ToastSeverity.success,
        );
      }
    } on Exception catch (e, stack) {
      ErrorLogService.instance.log(
        'ReaderShelf.refreshBookFromSource',
        e,
        stack,
      );
      FushiToast.show(
        msg: t.book_source_refresh_failed(error: '$e'),
        severity: ToastSeverity.error,
      );
    }
    if (!mounted) return;
    // 正文换了：书单（封面 / 章节数）与状况表一起重算。
    ref.invalidate(bookSourceConditionsProvider);
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    ref.invalidate(srtBooksProvider);
    _rebuild(() {});
  }

  /// 反馈 IHgBrvHizT：断链书卡的处置（不再提示 / 转纯字幕书）与各自撤销的唯一入口。
  SrtBookMissingAudio get _srtMissingAudio =>
      SrtBookMissingAudio(repository: SrtBookRepository(appModel.database));

  /// 反馈 IHgBrvHizT：书架卡菜单里处理「音频文件丢失」的几项。
  ///
  /// - 断链且未关提示 → 「不再提示音频丢失」（保留路径）；已关 → 「恢复音频丢失提示」。
  /// - 断链且不是 EPUB 有声书配对行 → 「转成纯字幕书」（原路径暂存）；
  ///   已转、行上没有音频且有暂存 → 「恢复音频」。
  List<DialogAction> _srtMissingAudioActions(
    BuildContext dialogContext,
    SrtBook book,
  ) {
    final SrtBookMissingAudio missing = _srtMissingAudio;
    final bool hasMissing = missing.hasMissingAudio(book);
    final bool dismissed = hasMissing && missing.isDismissed(book);
    return <DialogAction>[
      if (hasMissing && !dismissed)
        DialogListAction(
          label: t.audiobook_missing_audio_dismiss_action,
          icon: FushiIcons.notificationsOff,
          group: DialogActionGroup.content,
          onPressed: () => _runSrtMissingAudioAction(dialogContext, () async {
            await missing.dismiss(book);
            return true;
          }, t.audiobook_missing_audio_dismissed),
        ),
      if (dismissed)
        DialogListAction(
          label: t.audiobook_missing_audio_undismiss_action,
          icon: FushiIcons.notificationsActive,
          group: DialogActionGroup.content,
          onPressed: () => _runSrtMissingAudioAction(dialogContext, () async {
            await missing.undismiss(book);
            return true;
          }, null),
        ),
      if (missing.canConvertToSubtitleOnly(book))
        DialogListAction(
          label: t.audiobook_missing_audio_convert_action,
          icon: FushiIcons.subtitles,
          group: DialogActionGroup.content,
          onPressed: () => _runSrtMissingAudioAction(
            dialogContext,
            () => missing.convertToSubtitleOnly(book),
            t.audiobook_missing_audio_converted,
          ),
        ),
      if (missing.detachedAudioPaths(book) != null)
        DialogListAction(
          label: t.audiobook_missing_audio_restore_action,
          icon: FushiIcons.undo,
          group: DialogActionGroup.content,
          onPressed: () => _runSrtMissingAudioAction(
            dialogContext,
            () => missing.restoreAudio(book),
            t.audiobook_missing_audio_restored,
          ),
        ),
    ];
  }

  /// 收起卡菜单 → 执行 [action] → 刷新书架；[action] 返回 true 且 [doneMessage]
  /// 非空时弹成功提示。
  Future<void> _runSrtMissingAudioAction(
    BuildContext dialogContext,
    Future<bool> Function() action,
    String? doneMessage,
  ) async {
    Navigator.pop(dialogContext);
    final bool done = await action();
    if (!mounted) return;
    _refreshSrtBooks();
    _rebuild(() {});
    if (done && doneMessage != null) {
      FushiToast.show(msg: doneMessage, severity: ToastSeverity.success);
    }
  }

  /// 重新定位断链音频：让用户重选文件 → 经 [SrtBookRepository.relocateAudioPaths]
  /// 落库（EPUB 有声书配对行连同 `audiobooks` 行同一事务改写，进度不动）。
  /// 复用与导入一致的「引用原路径」语义（重选的桌面真实路径直接存）。
  Future<void> _relocateSrtBookAudio(SrtBook book) async {
    final List<String> selected = await _pickSrtAudioFiles();
    if (selected.isEmpty || !mounted) return;
    final SrtBookRepository repository = SrtBookRepository(appModel.database);
    // 重新定位 = 同一批文件挪了位置：按文件名回到原来的下标（BUG-6020），给用户看
    // 的就是要写下的那个顺序。
    final List<String> picked = await repository.relocationOrder(
      book.uid,
      selected,
    );
    if (!mounted) return;
    // 选完即写库：多个文件时先让用户看一眼字幕会按什么顺序对应它们。
    final bool orderConfirmed = await confirmAudiobookFileOrder(
      context: context,
      paths: picked,
      title: t.audiobook_relocate_order_title,
      message: t.audiobook_relocate_order_message,
      confirmLabel: t.audiobook_relocate,
      icon: FushiIcons.audiobook,
    );
    if (!orderConfirmed || !mounted) return;
    SrtBookRelocateResult result = await repository.relocateAudioPaths(
      book.uid,
      picked,
    );
    if (!mounted) return;
    // 独立字幕书换了文件数：可能是有意合并 / 拆分，问一句再写（字幕按文件依次接排，
    // 总时长不变才对得上）。
    if (result case SrtBookRelocateCountChanged(:final int expected)) {
      final bool confirmed = await showFushiConfirmDialog(
        context: context,
        title: t.audiobook_relocate_count_changed_title,
        message: t.audiobook_relocate_count_changed_message(
          expected: expected,
          picked: picked.length,
        ),
        confirmLabel: t.audiobook_relocate,
        icon: FushiIcons.audiobook,
      );
      if (!confirmed || !mounted) return;
      result = await repository.relocateAudioPaths(
        book.uid,
        picked,
        allowCountChange: true,
      );
      if (!mounted) return;
    }
    final List<String> written;
    switch (result) {
      case SrtBookRelocated(:final List<String> audioPaths):
        written = audioPaths;
      case SrtBookRelocateCountChanged():
        // 已带 allowCountChange 重来，不会再回这个结果。
        return;
      case SrtBookRelocateCountMismatch(:final int expected):
        FushiToast.show(
          msg: t.audiobook_relocate_count_mismatch(
            expected: expected,
            picked: picked.length,
          ),
          severity: ToastSeverity.error,
        );
        return;
      case SrtBookRelocateRecordsConflict(
        :final int srtBookCount,
        :final int audiobookCount,
      ):
        FushiToast.show(
          msg: t.audiobook_relocate_records_conflict(
            srtBookCount: srtBookCount,
            audiobookCount: audiobookCount,
          ),
          severity: ToastSeverity.error,
        );
        return;
      case SrtBookRelocateNotFound():
        return;
    }
    book
      ..audioPaths = written
      ..audioRoot = null
      ..storedAudioRoot = null;
    if (mounted) {
      _refreshSrtBooks();
      _rebuild(() {});
      FushiToast.show(
        msg: t.audiobook_relocate_done,
        severity: ToastSeverity.success,
      );
    }
  }

  /// 全选 / 反选的候选散卡键 = **屏幕上真的画出来的那些散卡**，直接取每帧
  /// [MediaSelectionController.setVisibleOrder] 登记的可见散卡序（那份就是按
  /// `groupByCollections` 折叠后剩下的散卡组逐项推出来的）。
  ///
  /// 此前这里自推一遍资格（`!_isEpubCollectionMember` / `!_isSrtCollectionMember`，
  /// 两个方法已随之删除，免得又被当成判据捡回来），与登记可见序的那份口径是两处
  /// 推导、已经漂开了：`collectionIdOf` 要求合集**当前还存在**才算折叠，那两个
  /// 方法却只查归属键在不在。于是合集行被删、成员行还在的孤儿条目在墙上按散卡
  /// 渲染、进得了可见序，却被判成合集成员排除出候选——单击能勾、全选勾不上、
  /// 反选也还不掉。视频库同一处已收敛到真相源，这里跟上。
  Set<String> _selectableLooseKeys() => _selection.visibleLooseKeys.toSet();

  void _selectAll() {
    _rebuild(
      () => _selection.selectAll(
        loose: _selectableLooseKeys(),
        collections: _visibleCollectionIds,
      ),
    );
  }

  void _invertSelection() {
    _rebuild(
      () => _selection.invert(
        loose: _selectableLooseKeys(),
        collections: _visibleCollectionIds,
      ),
    );
  }

  /// 多选态的批量动作（底部批量操作栏与右键批量菜单同一份，#4b）。
  List<BatchAction> _batchActions() {
    // 块2/3/4：计数与按钮可用态涵盖散卡选中集 + 合集选中集。
    // BUG-2458：散卡选中集里混着远端占位键——「已选 N」计全部，但组合 / 打标签 /
    // 删除三个本地动作只按本地键判可用态与取目标；远端键只喂「下载」。
    final Set<String> localKeys = _selectedLocalKeys;
    final Set<String> remoteKeys = _selectedRemoteKeys;
    final bool hasLocalSelection =
        localKeys.isNotEmpty || _selectedCollectionIds.isNotEmpty;
    // 复查 #5：组合按钮 noop 档（0 合集 0 散卡 / 仅 1 合集且无散卡）不再当启用态死按钮，
    // 只在真能组合（新建 / 并入 / 合并）时才可点，与 [_batchCombineIntoSeries] 同判据。
    final bool canCombine =
        classifyCombine(
          collectionCount: _selectedCollectionIds.length,
          looseCount: localKeys.length,
        ) !=
        CombineTier.noop;
    return <BatchAction>[
      BatchAction(
        key: 'reader_shelf_batch_download',
        // BUG-3337：勾中的合集里有云端成员也可下载（合集一键全部下载）。
        enabled:
            remoteKeys.isNotEmpty ||
            _selectedCollectionRemoteMembers.isNotEmpty,
        onPressed: _batchDownloadSelectedRemote,
        icon: Icons.download_outlined,
        label: t.remote_book_download,
      ),
      BatchAction(
        key: 'reader_shelf_batch_combine',
        enabled: canCombine,
        onPressed: _batchCombineIntoSeries,
        // 组合成系列用 playlist_add，与页头「收藏夹」入口的
        // collections_bookmark_outlined 区分开（二者语义无关，避免同图标歧义）。
        icon: Icons.playlist_add,
        label: t.combine_into_series,
      ),
      // 加进已有合集或新建：与「组合」并存（反馈 HWqknkaR8P）。选中了合集时含义不清（是它的
      // 成员还是它自己），交给「组合」。
      BatchAction(
        key: 'reader_shelf_batch_add_to_collection',
        enabled: localKeys.isNotEmpty && _selectedCollectionIds.isEmpty,
        disabledReason: _selectedCollectionIds.isEmpty
            ? null
            : t.add_to_collection_not_for_collections,
        onPressed: () => unawaited(_batchAddToCollection()),
        icon: FushiIcons.collections,
        label: t.add_to_collection,
      ),
      // AI 整理所选（spec 2026-10-20 §10.1）：只把选中的散卡与选中合集的成员交给 AI。
      if (isAiModuleEnabled(_moduleVisibility))
        BatchAction(
          key: 'reader_shelf_batch_ai_organize',
          enabled: hasLocalSelection,
          onPressed: _batchAiOrganize,
          icon: FushiIcons.aiAssistant,
          label: t.library_organize_selection_action,
        ),
      BatchAction(
        // 散卡与合集都能打标签（合集在选择器里二选一：合集本身 / 合集内全部条目）。
        key: 'reader_shelf_batch_tag',
        enabled: hasLocalSelection,
        onPressed: _batchShowTagPicker,
        icon: Icons.sell_outlined,
        label: t.tag_label,
      ),
      // BUG-3337：漫画库多选补「识别文字」——与卡菜单同一条排队路径
      // （[enqueuePendingMangaOcrForBooks]），选中合集时识别合集里的每一本。
      if (_mangaOnly && _moduleVisibility.isEnabled(ModuleId.manga))
        BatchAction(
          key: 'reader_shelf_batch_ocr',
          enabled: hasLocalSelection,
          onPressed: _batchOcrSelectedManga,
          icon: FushiIcons.ocr,
          label: t.manga_library_ocr_action,
        ),
      BatchAction(
        key: 'reader_shelf_batch_language',
        enabled: hasLocalSelection,
        onPressed: () => unawaited(_batchPickContentLanguage()),
        icon: Icons.translate,
        label: t.book_language_action,
      ),
      BatchAction(
        // 只作用于散卡书（合集不是一本书，没有进度可重置），与打标签同一可用态。
        key: 'reader_shelf_batch_reset_progress',
        enabled: localKeys.isNotEmpty,
        onPressed: _batchResetReadingState,
        icon: Icons.restart_alt_outlined,
        label: t.library_progress_reset_action,
      ),
      BatchAction(
        key: 'reader_shelf_batch_delete',
        enabled: hasLocalSelection,
        onPressed: _batchDeleteConfirm,
        icon: Icons.delete_outline,
        label: t.dialog_delete,
        destructive: true,
      ),
    ];
  }

  /// 多选态下右键 / 长按卡片：批量菜单（与底部批量操作栏同一份动作）。
  void _showBatchMenu() {
    unawaited(
      showBatchItemActions(
        context: context,
        selectedCount: _selectedKeys.length + _selectedCollectionIds.length,
        actions: _batchActions(),
      ),
    );
  }

  Widget _buildBatchActionBar() {
    return BatchActionBar(
      selectedCount: _selectedKeys.length + _selectedCollectionIds.length,
      onSelectAll: _selectAll,
      onInvertSelection: _invertSelection,
      actions: _batchActions(),
      onExit: _exitSelectionMode,
    );
  }

  /// 多选「识别文字」：散卡漫画 + 选中合集里的每一本。目标在剪枝后一次定死。
  Future<void> _batchOcrSelectedManga() async {
    if (!await _pruneStaleSelection() || !mounted) return;
    final Set<String> bookKeys = <String>{
      for (final String key in _selectedLocalKeys)
        if (_parseBookKey(key) case final String bookKey) bookKey,
    };
    // 剪枝刚刷新过 bookKey→uid 换算表（[_collectionBookKeys] 用它反查）。
    for (final int id in _selectedCollectionIds) {
      bookKeys.addAll(await _collectionBookKeys(id));
    }
    if (!mounted || bookKeys.isEmpty) return;
    final int queued = await enqueuePendingMangaOcrForBooks(
      context: context,
      appModel: appModel,
      registry: ref.read(mangaOcrJobRegistryProvider),
      bookKeys: bookKeys,
    );
    if (queued > 0 && mounted) _exitSelectionMode();
  }

  /// 合集 [collectionId] 里的书（合集序）的 bookKey。成员行 epub entryKey = uid
  /// （v83）；透传 / 旧行仍是 bookKey，按本页的 bookKey→uid 换算表反查回 bookKey。
  Future<List<String>> _collectionBookKeys(int collectionId) async {
    final Map<String, String> bookKeyByUid = <String, String>{
      for (final MapEntry<String, String> e in _epubUidByKey.entries)
        e.value: e.key,
    };
    final List<MediaCollectionItemRow> items = await appModel.database
        .getCollectionItems(collectionId);
    return <String>[
      for (final MediaCollectionItemRow item in items)
        if (MediaKind.tryParse(item.mediaType) == MediaKind.epub)
          bookKeyByUid[item.entryKey] ?? item.entryKey,
    ];
  }

  /// 合集入口的「识别文字」是否出现：只在漫画库页、漫画模块开着时。合集右键菜单
  /// 与合集页头部按钮共用这一个判据。
  bool get _collectionOcrAvailable =>
      _mangaOnly && _moduleVisibility.isEnabled(ModuleId.manga);

  /// 合集「识别文字」（拍板 xermqKZnVP）：[pickVolumes] 为假 = 一键把整套里还没
  /// 识别的卷全部排上；为真 = 弹勾选面板只识别勾中的卷。分派在
  /// [recognizeMangaTextForBooks]，两条都落到与书卡 / 多选相同的排队路径。
  Future<void> _recognizeCollectionText(
    MediaCollectionRow collection, {
    required bool pickVolumes,
  }) async {
    final List<String> bookKeys = await _collectionBookKeys(collection.id);
    if (!mounted) return;
    await recognizeMangaTextForBooks(
      context: context,
      appModel: appModel,
      registry: ref.read(mangaOcrJobRegistryProvider),
      bookKeys: bookKeys,
      pickVolumes: pickVolumes,
    );
  }

  /// 批量设内容语言：散卡写条目自己的语言，合集写作品级默认语言。
  Future<void> _batchPickContentLanguage() async {
    if (!await _pruneStaleSelection() || !mounted) return;
    final FushiDatabase db = appModel.database;
    final List<BatchContentLanguageItem> items = <BatchContentLanguageItem>[];
    void addBook(String bookKey) => items.add((
      read: () async => (await db.getEpubBook(bookKey))?.language,
      write: (String? tag) => db.updateEpubBookLanguage(bookKey, tag),
    ));
    for (final String key in _selectedLocalKeys) {
      if (!key.startsWith('srt_')) {
        final String? bookKey = _parseBookKey(key);
        if (bookKey != null) addBook(bookKey);
        continue;
      }
      final String uid = key.substring(4);
      final SrtBook? book = await SrtBookRepository(db).findByUid(uid);
      if (book == null) continue;
      // 与卡菜单同一判据：配对有声书的正文是那本书，语言写在书行上。
      if (!srtBookCanAttachEpub(book) &&
          await db.getEpubBook(book.bookKey) != null) {
        addBook(book.bookKey);
        continue;
      }
      items.add((
        read: () async => (await db.getSrtBookByUid(uid))?.language,
        write: (String? tag) => db.updateSrtBookLanguage(uid, tag),
      ));
    }
    if (!mounted) return;
    await showBatchContentLanguagePicker(
      context: context,
      db: db,
      collectionIds: _selectedCollectionIds,
      items: items,
      onDone: () {
        if (mounted) _exitSelectionMode();
      },
    );
  }

  /// 批量「重置阅读状态」：与单卡同一确认框、同一落地函数 [resetBookReadingState]。
  /// 目标在弹窗前定死（与 [_batchDeleteConfirm] 同纪律）；纯字幕书（bookKey 空）没有
  /// 进度 / 读完真值载体，跳过且不计数。
  Future<void> _batchResetReadingState() async {
    if (!await _pruneStaleSelection() || !mounted) return;
    final Set<String> targetKeys = _selectedLocalKeys;
    final FushiDatabase db = appModel.database;
    final SrtBookRepository srtRepo = SrtBookRepository(db);
    final List<({String bookKey, String? srtUid, String title})> targets =
        <({String bookKey, String? srtUid, String title})>[];
    for (final String key in targetKeys) {
      if (key.startsWith('srt_')) {
        final SrtBook? book = await srtRepo.findByUid(key.substring(4));
        if (book != null && book.bookKey.isNotEmpty) {
          targets.add((
            bookKey: book.bookKey,
            srtUid: book.uid,
            title: book.title,
          ));
        }
        continue;
      }
      final String? bookKey = _parseBookKey(key);
      if (bookKey == null) continue;
      final EpubBookRow? row = await db.getEpubBook(bookKey);
      if (row == null) continue;
      targets.add((bookKey: bookKey, srtUid: null, title: row.title));
    }
    if (targets.isEmpty || !mounted) return;
    final StudyRecordResetScope? records = await showLibraryProgressResetDialog(
      context,
      title: t.library_progress_reset_action,
      message:
          '${t.library_progress_reset_book_message}\n\n'
          '${t.library_progress_reset_batch_message(n: targets.length)}',
      trackingOn: appModel.isMediaTrackingOn,
    );
    if (records == null || !mounted) return;
    int done = 0;
    for (final ({String bookKey, String? srtUid, String title}) target
        in targets) {
      try {
        await resetBookReadingState(
          db: db,
          bookKey: target.bookKey,
          title: target.title,
          extraStatKeys: <String>{if (target.srtUid != null) target.srtUid!},
          records: records,
        );
        done++;
      } catch (e, stack) {
        ErrorLogService.instance.log(
          'ReaderHistory.batchResetReadingState',
          e,
          stack,
        );
      }
    }
    if (!mounted) return;
    _exitSelectionMode();
    _afterReadingStateReset();
    FushiToast.show(
      msg: done == targets.length
          ? t.library_progress_reset_batch_done(n: done)
          : t.library_progress_reset_failed,
      severity: done == targets.length
          ? ToastSeverity.success
          : ToastSeverity.warning,
    );
  }

  /// 块4：批量删除区分解散/删媒体。
  /// - 选中合集 → 解散（[FushiDatabase.deleteMediaCollection]：只解除分组，不删媒体本体）；
  /// - 选中散卡 → 删媒体本体（EPUB/SRT，现状语义）；
  /// - 混选 → 确认框文案写明「删 N 个媒体、解散 M 个合集」。
  Future<void> _batchDeleteConfirm() async {
    // 先剔幽灵键再取数：确认框里的 N / M 必须是真会被删的条数。
    if (!await _pruneStaleSelection() || !mounted) return;
    // **在弹确认框之前就把目标定死**：选中集是只暴露当前可见项的派生视图，弹窗
    // 期间任何一次改变可见序的重建（筛选 provider 解析完成、书架刷新）都会让它
    // 自己变，跨 await 两侧各读一次会让确认框的数字与实际删除量对不上。
    final Set<String> targetKeys = _selectedLocalKeys;
    final Set<int> targetCollectionIds = Set<int>.of(_selectedCollectionIds);
    final int mediaCount = targetKeys.length;
    final int collectionCount = targetCollectionIds.length;
    if (mediaCount == 0 && collectionCount == 0) return;
    final String baseMessage = collectionCount == 0
        ? t.batch_delete_confirm(n: mediaCount)
        : mediaCount == 0
        ? t.batch_dissolve_confirm(m: collectionCount)
        : t.batch_delete_mixed_confirm(n: mediaCount, m: collectionCount);
    // 勾过但被当前搜索/标签筛选挡住的那些不会被删，必须说出来。
    // 只数本地键：远端占位键不是删除对象（BUG-2458 审查 #4）。
    final int hidden = _selection.hiddenSelectedCountWhere(
      (String key) => !_isRemoteSelectionKey(key),
    );
    final String message = hidden == 0
        ? baseMessage
        : '$baseMessage\n\n${t.batch_hidden_by_filter_note(n: hidden)}';
    // TODO-2470 死角②：勾选框只在它真能兑现时才摆出来，两个条件缺一不可——
    //   ① 本轮真会删媒体本体（纯解散合集 mediaCount==0 只解除分组，scope 无处可用，
    //      合集自身的删除传播走 collection_sync_engine；与视频页同一判断）；
    //   ② 本机存在删除传播通道（纯本地零网络判据）。
    final bool canSyncEverywhere =
        mediaCount > 0 &&
        await hasDeletionPropagationChannel(SyncRepository(appModel.database));
    // 「同时删除本地文件」只在选中散卡里至少有一条**显式登记了 app 目录之外的
    // 原始音频**时才摆出来（书本体没有可删原件，见 ReaderFushiSource.deleteBook）。
    final bool anyLocalFiles =
        mediaCount > 0 && await _selectionHasLocalFiles();
    // 「同时删除统计数据」只在选中散卡里至少有一本**带 bookKey** 的书时摆出来；
    // 全是纯字幕书就不摆（执行时也跳过它们，见下面的删除循环）。
    final bool anyStatisticsTarget =
        mediaCount > 0 && await _selectionHasStatisticsTarget(targetKeys);
    // 「保留已下载章节」只在选中散卡里至少有一部在线漫画时摆出来。
    final bool anyOnlineManga =
        mediaCount > 0 && await _selectionHasOnlineManga(targetKeys);
    final DeletePromptPreferenceStore preferenceStore =
        DeletePromptPreferenceStore(appModel.database);
    final DeletePromptRememberedChoices? rememberedChoices =
        await preferenceStore.load();
    if (!mounted) return;
    final DeleteDecision? decision = await showAppDialog<DeleteDecision>(
      context: context,
      builder: (ctx) => ReaderHistoryDeleteDialog(
        title: t.dialog_delete,
        message: message,
        // 纯解散合集（mediaCount==0）不碰媒体本体，不能挂「会删解压目录/有声书」
        // 的披露；只有真删散卡时才披露真实删除范围。
        disclosure: mediaCount == 0
            ? null
            : buildDeletionDisclosure(
                target: DeletionDisclosureTarget.shelfBook,
              ),
        showSyncScope: canSyncEverywhere,
        localFilesSubtitle: anyLocalFiles
            ? t.delete_local_files_audio_desc
            : null,
        // 纯解散合集不删任何书，统计无从谈起；全是纯字幕书同样不摆。
        statisticsSubtitle: anyStatisticsTarget ? _statisticsSubtitle : null,
        keepDownloadsSubtitle: anyOnlineManga
            ? t.delete_keep_downloads_desc
            : null,
        rememberedChoices: rememberedChoices,
        onPersistChoices: preferenceStore.write,
        onConfirm: (DeleteDecision d) => Navigator.pop(ctx, d),
      ),
    );
    if (decision == null || !mounted) return;

    // 2026-10 体验优化：确认后进入忙碌态——阻塞式进度弹窗（不可点遮罩 / 返回
    // 关闭），批量栏与卡片在删除期间都点不到。此前确认框一关页面毫无反馈，
    // 几十本书要删好几秒，用户以为没生效又点一次，或在删除途中改选中集。
    final Set<String> toDelete = targetKeys;
    final ValueNotifier<int> progress = ValueNotifier<int>(0);
    final int total = targetCollectionIds.length + toDelete.length;
    final NavigatorState progressNavigator = Navigator.of(
      context,
      rootNavigator: true,
    );
    unawaited(
      showAppDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (BuildContext ctx) => PopScope<Object?>(
          canPop: false,
          child: _ShelfBatchDeleteProgressDialog(
            progress: progress,
            total: total,
          ),
        ),
      ),
    );
    // 等进度弹窗真正挂上再开删：删除若瞬间完成，下面的 pop 不能先于 push。
    await WidgetsBinding.instance.endOfFrame;
    try {
      await _runBatchDelete(
        targetKeys: toDelete,
        targetCollectionIds: targetCollectionIds,
        collectionCount: collectionCount,
        decision: decision,
        progress: progress,
      );
    } finally {
      progressNavigator.pop();
    }
  }

  /// [_batchDeleteConfirm] 确认后的执行体（2026-10 体验优化拆出，外层负责忙碌态）。
  /// 每处理完一个目标（合集或散卡）把 [progress] +1。
  Future<void> _runBatchDelete({
    required Set<String> targetKeys,
    required Set<int> targetCollectionIds,
    required int collectionCount,
    required DeleteDecision decision,
    required ValueNotifier<int> progress,
  }) async {
    final DeleteScope scope = decision.scope;
    final bool deleteLocalFiles = decision.deleteLocalFiles;
    final bool deleteStatistics = decision.deleteStatistics;

    // 先解散选中合集（只删合集容器 + 成员引用行，绝不删媒体本体）。
    // 用确认框弹出前定死的那份目标，不重新读选中集。
    final Set<int> toDissolve = targetCollectionIds;
    final ({int done, int failed}) dissolveOutcome =
        await runShelfBatchDeleteItems<int>(
          toDissolve,
          (int id) async =>
              await appModel.database.deleteMediaCollection(id) > 0,
          onItemDone: () => progress.value++,
          logSource: 'ReaderHistory.batchDissolveCollection',
        );
    final int dissolved = dissolveOutcome.done;

    int deleted = 0;
    int failed = dissolveOutcome.failed;
    LocalFileDeleteReport localFiles = const LocalFileDeleteReport();
    // 目标集在确认框弹出前就定死（[targetKeys]），不重新读 `_selectedKeys`。
    final Set<String> toDelete = targetKeys;
    if (deleteLocalFiles) {
      // 先停止引用再销毁实体：正在播的那本若在本批里，句柄不放掉删除必然失败。
      // 会话身份对 EPUB 有声书是 bookKey、对纯字幕书是 srt uid，两种都塞进去。
      final List<String> sessionKeys = <String>[];
      for (final String key in toDelete) {
        if (key.startsWith('srt_')) {
          sessionKeys.add(key.substring(4));
          continue;
        }
        final String? bookKey = _parseBookKey(key);
        if (bookKey != null) sessionKeys.add(bookKey);
      }
      await appModel.audiobookHost.audiobookSession.stopIfPlayingAny(
        sessionKeys,
      );
    }
    // 每本都不单独回收数据库空间（compactDatabase:false），整批结束后在 finally 里
    // 回收一次：以前每删一本都跑一次整库 VACUUM + wal_checkpoint，批删 N 本串行 N 次。
    try {
      final ({int done, int failed}) outcome =
          await runShelfBatchDeleteItems<String>(
            toDelete,
            (String key) async {
              if (key.startsWith('srt_')) {
                final String uid = key.substring(4);
                final SrtBookRepository repo = SrtBookRepository(
                  appModel.database,
                );
                final SrtBook? book = await repo.findByUid(uid);
                if (book != null) {
                  // BUG-3101：配对了 EPUB 的字幕书由 deleteBook 整本删（srt 行随事务级联
                  // 删除），纯字幕书走 repo（scope 落地为 srtbook 墓碑）——只走一条路径，
                  // 计数按这条路径的真实结果（以前 deleteBook 后再按 uid 删一次，回报 0 行，
                  // 「已删除 N 本」少算）。纯字幕书刻意不删统计：它的统计只能按 title 定位，
                  // 会连坐同名 EPUB（见 [_selectionHasStatisticsTarget]）。
                  final DeleteBookResult removed = await ReaderFushiSource
                      .instance
                      .deleteSrtShelfBook(
                        db: appModel.database,
                        book: book,
                        thumbnailsDirectory: appModel.thumbnailsDirectory,
                        scope: scope,
                        deleteLocalFiles: deleteLocalFiles,
                        deleteStatistics: deleteStatistics,
                        compactDatabase: false,
                      );
                  localFiles = localFiles.merge(removed.localFiles);
                  return removed.deleted;
                }
                return false;
              } else {
                final String? bookKey = _parseBookKey(key);
                if (bookKey != null) {
                  final DeleteBookResult result = await ReaderFushiSource
                      .instance
                      .deleteBook(
                        db: appModel.database,
                        bookKey: bookKey,
                        thumbnailsDirectory: appModel.thumbnailsDirectory,
                        scope: scope,
                        deleteLocalFiles: deleteLocalFiles,
                        deleteStatistics: deleteStatistics,
                        keepDownloadedFiles: decision.keepDownloadedFiles,
                        compactDatabase: false,
                      );
                  localFiles = localFiles.merge(result.localFiles);
                  return result.deleted;
                }
                return false;
              }
            },
            onItemDone: () => progress.value++,
            logSource: 'ReaderHistory.batchDelete',
          );
      deleted = outcome.done;
      failed += outcome.failed;
    } finally {
      if (deleted > 0) {
        await ReaderFushiSource.compactAfterBookDeleteBestEffort(
          appModel.database,
        );
      }
    }
    if (!mounted) return;
    _refreshSrtBooks();
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    ref.invalidate(bookTagMapProvider);
    ref.invalidate(srtBookTagMapProvider);
    // 解散后合集映射失效，重取（合集行随之消失）。
    _shelfMapsFuture = _loadShelfMaps();
    _exitSelectionMode();
    // 复查 #7：零成功（deleted==0 且 dissolved==0）时兜底文案按「选择构成」诚实分派——
    // 只选散卡（collectionCount==0）说「已删除 0 本」，否则说「已解散 0 个合集」；不再
    // 无条件谎报解散类别（对齐 BUG-439 诚实计数精神）。
    final String successMsg = deleted > 0 && dissolved > 0
        ? t.batch_delete_mixed_success(n: deleted, m: dissolved)
        : deleted > 0
        ? t.batch_delete_success(n: deleted)
        : collectionCount == 0
        ? t.batch_delete_success(n: deleted)
        : t.batch_dissolve_success(m: dissolved);
    FushiToast.show(
      msg: successMsg,
      // 有条目失败（已记错误日志）时计数照实说、提示降为警告。
      severity: failed == 0 && (deleted > 0 || dissolved > 0)
          ? ToastSeverity.success
          : ToastSeverity.warning,
    );
    reportLocalFileDeleteFailures(
      localFiles,
      source: 'ReaderHistory.batchDeleteLocalFiles',
    );
  }

  /// 选中散卡里是否至少有一本能安全删统计的书：EPUB / PDF / 漫画（bookKey 选择
  /// 键），或配对了 EPUB 的字幕书（bookKey 非空）。纯字幕书（bookKey 空）不算——
  /// 它的 legacy 统计与墓碑只能按 title 定位，删它会连坐同名 EPUB 的统计。
  /// [bookKey] 是不是在线漫画书架条目（删书确认框据此摆「保留已下载章节」）。
  Future<bool> _isOnlineManga(String bookKey) async {
    final EpubBookRow? row = await appModel.database.getEpubBook(bookKey);
    return row != null &&
        OnlineMangaLibraryEntry.tryParse(row.sourceMetadata) != null;
  }

  /// 选中的散卡里有没有在线漫画。
  Future<bool> _selectionHasOnlineManga(Set<String> keys) async {
    for (final String key in keys) {
      if (key.startsWith('srt_')) continue;
      final String? bookKey = _parseBookKey(key);
      if (bookKey != null && await _isOnlineManga(bookKey)) return true;
    }
    return false;
  }

  Future<bool> _selectionHasStatisticsTarget(Set<String> keys) async {
    final FushiDatabase db = appModel.database;
    for (final String key in keys) {
      if (!key.startsWith('srt_')) {
        if (_parseBookKey(key) != null) return true;
        continue;
      }
      final SrtBook? book = await SrtBookRepository(
        db,
      ).findByUid(key.substring(4));
      if (book != null &&
          ReaderFushiSource.srtBookOffersStatisticsDeletion(book)) {
        return true;
      }
    }
    return false;
  }

  /// 选中的散卡里有没有任何一条有可删的本机原件（批删确认框据此决定摆不摆
  /// 「同时删除本地文件」）。纯字幕书看自己的音频列，EPUB 看附带有声书 / 配对字幕书。
  Future<bool> _selectionHasLocalFiles() async {
    final FushiDatabase db = appModel.database;
    for (final String key in _selectedLocalKeys) {
      if (key.startsWith('srt_')) {
        final SrtBook? book = await SrtBookRepository(
          db,
        ).findByUid(key.substring(4));
        if (book == null) continue;
        if (await resolveAudiobookHasLocalFiles(
          book.audioPaths,
          fromFolderScan: book.audioFromFolderScan,
        )) {
          return true;
        }
        if (book.bookKey.isNotEmpty &&
            await ReaderFushiSource.instance.hasLocalFiles(
              db: db,
              bookKey: book.bookKey,
            )) {
          return true;
        }
      } else {
        final String? bookKey = _parseBookKey(key);
        if (bookKey != null &&
            await ReaderFushiSource.instance.hasLocalFiles(
              db: db,
              bookKey: bookKey,
            )) {
          return true;
        }
      }
    }
    return false;
  }

  /// 批量操作前把选中集收敛到真实存在的条目上，真剔掉了就明说。
  ///
  /// 与视频库同一纪律（见 `home_video_page._pruneStaleSelection`）：选中集不随库
  /// 变化剪枝，多选态期间同步下架 / 别处删除都会留下幽灵键，落库时撞外键——打标签
  /// 会把弹窗卡死在 loading、组合会静默失败、确认框数字是虚数。
  ///
  /// 存在性全集取**全库**而非可见集：被搜索或标签筛掉的书仍然存在，用户先勾后筛
  /// 是合法用法，不该被悄悄剔掉。
  ///
  /// 返回剔完后是否还有东西可做。
  Future<bool> _pruneStaleSelection() async {
    if (_selection.isEmpty) return false;
    final FushiDatabase db = appModel.database;
    // 存在性真值必须取自**书架选择键的来源表**，不是名字相近的 `media_items`：
    // 书架 EPUB 卡的选择键是 `ReaderFushiSource.mediaIdentifierFor(bookKey)`，
    // bookKey 的真值在 `epub_books`（`fushiBooksProvider` 也是从这里取的）；
    // `getAllMediaItems()` 是另一张表、另一套 mediaIdentifier 语义，拿它做判据
    // 会把全部选中项误判成幽灵键而整批剔光。
    final List<EpubBookMeta> epubBooks = await db.getEpubBookMetas();
    // v83：合集成员表 epub entryKey = `epub_books.uid`，而选择键解码出的身份仍是
    // bookKey。批量组合/加合集都在本剪枝之后立即落库，借同一批行顺带刷新
    // bookKey→uid 换算表（[_loadShelfMaps] 同款口径），保证写库前换算不吃旧值。
    _epubUidByKey = <String, String>{
      for (final EpubBookMeta row in epubBooks)
        if (row.uid.isNotEmpty) row.bookKey: row.uid,
    };
    final List<SrtBook> srtBooks = await SrtBookRepository(db).listAll();
    final List<MediaCollectionRow> collections = await db
        .getAllMediaCollections();
    if (!mounted) return false;
    // BUG-2458：远端占位键的存在性真值是最近一次拉到的远端目录（占位卡就是从它
    // 渲染的），不在本地表里；不纳入就会被当幽灵键整批剔光。
    final _RemoteBookState? remoteState = _lastRemoteState;
    final int dropped = _selection.retainExisting(
      loose: <String>{
        for (final EpubBookMeta row in epubBooks)
          ReaderFushiSource.mediaIdentifierFor(row.bookKey),
        for (final SrtBook book in srtBooks) 'srt_${book.uid}',
        if (remoteState != null) ...<String>[
          for (final RemoteBookInfo book in remoteState.books)
            _remoteBookSelectionKey(book),
          for (final RemoteAudiobookInfo book in remoteState.srtAudiobooks)
            _remoteSrtSelectionKey(book),
        ],
      },
      collections: <int>{for (final MediaCollectionRow c in collections) c.id},
    );
    if (dropped == 0) return _selection.isNotEmpty;
    _rebuild(() {});
    FushiToast.show(
      msg: t.batch_selection_stale_skipped(
        n: dropped + _selection.length,
        m: dropped,
      ),
      severity: ToastSeverity.warning,
    );
    return _selection.isNotEmpty;
  }

  Future<void> _batchShowTagPicker() async {
    // 幽灵键会让 bookTags 外键插入抛异常，弹窗把落库 await 在 loading 态里，
    // 一抛就永远转圈（卡死）。必须在开弹窗前剔干净。
    if (!await _pruneStaleSelection() || !mounted) return;
    // 共享标签选择器（搜索 / 一键新建 / 三态）。散卡按 epub=bookKey、srt=uid 成
    // MediaRef；选中的合集交给选择器的「合集本身 / 合集内全部条目」二选一（单个格子
    // 模式下选中合集也能批量打标签，不再只作用于散卡）。
    final List<MediaRef> media = <MediaRef>[
      for (final String key in _selectedLocalKeys)
        if (key.startsWith('srt_'))
          MediaRef(kind: MediaKind.srt, entryKey: key.substring(4))
        else if (_parseBookKey(key) case final String bookKey)
          MediaRef(kind: MediaKind.epub, entryKey: bookKey),
    ];
    final TagTargets targets = TagTargets(
      media: media,
      collectionIds: _selectedCollectionIds.toList()..sort(),
    );
    if (targets.isEmpty) return;
    await showTagPicker(context, targets: targets);
    if (!mounted) return;
    ref.invalidate(allTagsProvider);
    ref.invalidate(collectionTagMapProvider);
    ref.invalidate(filteredCollectionIdsProvider);
    ref.invalidate(bookTagMapProvider);
    ref.invalidate(srtBookTagMapProvider);
    ref.invalidate(filteredBookIdsProvider);
    ref.invalidate(filteredSrtBookUidsProvider);
  }

  /// v83：合集成员表的 epub entryKey 已切 `epub_books.uid`；选区解码身份
  /// （[shelfSelectionToEntry]）与标题/封面映射仍在 bookKey 域。排序、标题匹配
  /// 全程留在 bookKey 域，只在**落库那一步**经本函数单向换算；换算不上（书行
  /// 被并发删除的残余竞态）沿用原值——与 addToCollection 撞外键的既有剪枝兜底
  /// 一致，不静默丢条目。srt/video 键本就是稳定 uid，原样透传。
  String _collectionEntryKeyFor(ShelfEntryRef ref) =>
      ref.mediaType == MediaKind.epub
      ? (_epubUidByKey[ref.entryKey] ?? ref.entryKey)
      : ref.entryKey;

  /// 多选「AI 整理所选」：选中的散卡（成员行键，epub 换成 uid）+ 选中合集的成员。
  Future<void> _batchAiOrganize() async {
    if (!await _pruneStaleSelection() || !mounted) return;
    final FushiDatabase db = appModel.database;
    final Set<String> keys = <String>{};
    for (final String key in _selectedLocalKeys) {
      final ShelfEntryRef? ref = shelfSelectionToEntry(
        key,
        ShelfSelectionSurface.books,
      );
      if (ref == null) continue;
      keys.add('${ref.mediaType.dbValue}\u0000${_collectionEntryKeyFor(ref)}');
    }
    for (final int id in _selectedCollectionIds) {
      for (final MediaCollectionItemRow m in await db.getCollectionItems(id)) {
        keys.add('${m.mediaType}\u0000${m.entryKey}');
      }
    }
    if (keys.isEmpty || !mounted) return;
    _exitSelectionMode();
    await _aiOrganizeShelf(onlyEntryKeys: keys);
  }

  /// 批量「加入合集」：把选中的散卡加进一个已有合集或新建的合集（与单卡菜单同一个弹窗）。
  /// 和「组合」不同，不必先选中目标合集。
  Future<void> _batchAddToCollection() async {
    if (!await _pruneStaleSelection() || !mounted) return;
    final List<ShelfEntryRef> refs = _selectedLooseRefsInOrder();
    if (refs.isEmpty) return;
    final ({String name, List<Widget> covers}) draft =
        _newCollectionDraftForSelection();
    final bool added = await showAddToCollectionDialog(
      context: context,
      database: appModel.database,
      // v83：epub 落库键 = uid（[_collectionEntryKeyFor]，剪枝时已刷新换算表）。
      members: <CollectionMemberAddition>[
        for (final ShelfEntryRef ref in refs)
          CollectionMemberAddition.of(
            ref.mediaType,
            _collectionEntryKeyFor(ref),
          ),
      ],
      defaultNewName: draft.name,
      previewCovers: draft.covers,
      isMemberVisible: _isCollectionMemberVisible,
    );
    if (!added || !mounted) return;
    _exitSelectionMode();
    _shelfMapsFuture = _loadShelfMaps();
    _rebuild(() {});
  }

  /// 选中的本地散卡，按显示标题自然序（「组合」与「加入合集」共用）。
  List<ShelfEntryRef> _selectedLooseRefsInOrder() {
    // 成员序按显示标题自然序落盘（`卷1 < 卷2 < 卷10`），不用 `_selectedKeys` 的
    // 点选顺序——否则框选一套书建出来的合集内部是乱的（BUG-1436）。标题走
    // display-title 门面，与用户看到的一致。
    // 键带 mediaType：epub 的 bookKey 与 srt 的 uid 是两个独立值域，裸 entryKey
    // 做映射键有撞键风险。
    final Map<String, String> titleByRef = <String, String>{
      for (final MediaItem item in _visibleEpubBooks)
        if (shelfSelectionToEntry(
              item.mediaIdentifier,
              ShelfSelectionSurface.books,
            )
            case final ShelfEntryRef ref)
          '${ref.mediaType}|${ref.entryKey}': displayTitleForBook(
            item: item,
            rawTitle: item.title,
          ),
      for (final SrtBook book in _visibleSrtBooks)
        '${MediaKind.srt}|${book.uid}': _srtDisplayTitle(book),
    };
    return sortNewCollectionMembersNaturally(
      <ShelfEntryRef>[
        for (final String key in _selectedLocalKeys)
          if (shelfSelectionToEntry(key, ShelfSelectionSurface.books)
              case final ShelfEntryRef ref)
            ref,
      ],
      titleOf: (ShelfEntryRef r) =>
          titleByRef['${r.mediaType}|${r.entryKey}'] ?? r.entryKey,
    );
  }

  /// 块3：批量「组合」按钮三档自适应（[classifyCombine]）。书架选择键经
  /// shelfSelectionToEntry 解码成 (mediaType, entryKey)：
  /// - 仅散卡 → 命名弹窗新建合集（[_combineCreateNew]）；
  /// - 恰 1 合集 + 若干散卡 → 散卡并入该合集（[_combineAddToExisting]，不弹命名）；
  /// - ≥2 合集（可带散卡）→ 合并成一个（[_combineMergeCollections]，默认名=成员最多合集名）。
  Future<void> _batchCombineIntoSeries() async {
    // 幽灵键会让 addToCollection 撞外键且无人 catch（用户只看到「点了没反应」）。
    if (!await _pruneStaleSelection() || !mounted) return;
    final List<int> collectionIds = _selectedCollectionIds.toList()..sort();
    final List<ShelfEntryRef> looseRefs = _selectedLooseRefsInOrder();
    final CombineTier tier = classifyCombine(
      collectionCount: collectionIds.length,
      looseCount: looseRefs.length,
    );
    switch (tier) {
      case CombineTier.noop:
        return;
      case CombineTier.createNew:
        await _combineCreateNew(looseRefs);
      case CombineTier.addToExisting:
        await _combineAddToExisting(collectionIds.single, looseRefs);
      case CombineTier.mergeCollections:
        await _combineMergeCollections(collectionIds, looseRefs);
    }
  }

  /// 用选中的散卡新建合集时，命名弹窗的默认名与封面拼图。
  ({String name, List<Widget> covers}) _newCollectionDraftForSelection() {
    // TODO-1125 B：预填合集默认名——收集选中条目标题（epub 用 mediaIdentifier、srt 用
    // 'srt_<uid>' 与选择键同编码匹配），经 deriveSeriesDefaultName 剥卷号取公共前缀；
    // 推导为空则兜底 t.series_default_name（「新系列」）。
    // P4：标题过 display-title 门面——用户看到的默认合集名应是改名后的新名
    // （合集成员身份 entryKey 仍是 raw，不受影响）。
    final List<String> memberTitles = <String>[
      for (final MediaItem item in _visibleEpubBooks)
        if (_selectedKeys.contains(item.mediaIdentifier))
          displayTitleForBook(item: item, rawTitle: item.title),
      for (final SrtBook book in _visibleSrtBooks)
        if (_selectedKeys.contains('srt_${book.uid}')) _srtDisplayTitle(book),
    ];
    final String defaultName = deriveSeriesDefaultName(
      memberTitles,
      fallback: t.series_default_name,
    );
    // TODO-947：把选中的前 4 本书封面传进命名弹窗，铺成手机文件夹式网格缩略预览，
    // 让用户在确认合并时直观看到「我把哪几本合并进去了」。
    final List<Widget> previewCovers = <Widget>[
      for (final MediaItem item in _visibleEpubBooks)
        if (_selectedKeys.contains(item.mediaIdentifier))
          _slotCover(_ShelfBookSlot(epub: item), _epubCoverUrisByBookKey),
      for (final SrtBook book in _visibleSrtBooks)
        if (_selectedKeys.contains('srt_${book.uid}'))
          _slotCover(_ShelfBookSlot(srt: book), _epubCoverUrisByBookKey),
    ].take(4).toList();
    return (name: defaultName, covers: previewCovers);
  }

  /// 档1：仅散卡 → 命名弹窗新建合集，逐条 addToCollection。
  Future<void> _combineCreateNew(List<ShelfEntryRef> refs) async {
    final ({String name, List<Widget> covers}) draft =
        _newCollectionDraftForSelection();
    final String? name = await showCollectionNameDialog(
      context: context,
      title: t.create_series,
      initialName: draft.name,
      previewCovers: draft.covers,
    );
    if (name == null || !mounted) return;
    final int collectionId = await appModel.database.createMediaCollection(
      name,
    );
    // v83：epub 落库键 = uid（[_collectionEntryKeyFor]，剪枝时已刷新换算表）。
    await appModel.database
        .addAllToCollection(collectionId, <CollectionMemberAddition>[
          for (final ShelfEntryRef ref in refs)
            CollectionMemberAddition.of(
              ref.mediaType,
              _collectionEntryKeyFor(ref),
            ),
        ]);
    if (!mounted) return;
    _exitSelectionMode();
    _shelfMapsFuture = _loadShelfMaps();
    _rebuild(() {});
    FushiToast.show(msg: t.series_created, severity: ToastSeverity.success);
  }

  /// 档2：恰 1 合集 + 若干散卡 → 散卡并入该合集（不弹命名）。
  Future<void> _combineAddToExisting(
    int collectionId,
    List<ShelfEntryRef> refs,
  ) async {
    // v83：epub 落库键 = uid（[_collectionEntryKeyFor]，剪枝时已刷新换算表）。
    await appModel.database
        .addAllToCollection(collectionId, <CollectionMemberAddition>[
          for (final ShelfEntryRef ref in refs)
            CollectionMemberAddition.of(
              ref.mediaType,
              _collectionEntryKeyFor(ref),
            ),
        ]);
    if (!mounted) return;
    _exitSelectionMode();
    _shelfMapsFuture = _loadShelfMaps();
    _rebuild(() {});
    FushiToast.show(
      msg: t.batch_add_to_collection_success(n: refs.length),
      severity: ToastSeverity.success,
    );
  }

  /// 档3：≥2 合集（可带散卡）→ 合并成一个。目标 = 成员最多合集（其名作默认名，
  /// 确认框可改名）；目标吸收其余合集成员（addToCollection）+ 散卡加入，其余合集
  /// deleteMediaCollection 解散（只解除分组，不删媒体本体）。
  Future<void> _combineMergeCollections(
    List<int> collectionIds,
    List<ShelfEntryRef> refs,
  ) async {
    final FushiDatabase db = appModel.database;
    final Map<int, List<MediaCollectionItemRow>> itemsById =
        <int, List<MediaCollectionItemRow>>{};
    for (final int id in collectionIds) {
      itemsById[id] = await db.getCollectionItems(id);
    }
    final MergeTargetChoice choice =
        chooseMergeTarget(<({int id, String name, int memberCount})>[
          for (final int id in collectionIds)
            (
              id: id,
              name: _collectionsById[id]?.name ?? '',
              memberCount: itemsById[id]!.length,
            ),
        ]);
    if (!mounted) return;
    final String? name = await showCollectionNameDialog(
      context: context,
      title: t.collection_merge_title,
      initialName: choice.defaultName,
    );
    if (name == null || !mounted) return;
    final int targetId = choice.targetId;
    // 复查 #6（TOCTOU）：确认框开着期间同步进源合集的新成员，由合并入口按源合集
    // 当前成员行搬家一并带上。
    await mergeMediaCollectionsInto(
      db,
      targetId: targetId,
      sourceIds: collectionIds,
    );
    // v83：epub 落库键 = uid（[_collectionEntryKeyFor]，剪枝时已刷新换算表）。
    await db.addAllToCollection(targetId, <CollectionMemberAddition>[
      for (final ShelfEntryRef ref in refs)
        CollectionMemberAddition.of(ref.mediaType, _collectionEntryKeyFor(ref)),
    ]);
    await db.renameMediaCollection(targetId, name);
    if (!mounted) return;
    _exitSelectionMode();
    _shelfMapsFuture = _loadShelfMaps();
    _rebuild(() {});
    FushiToast.show(msg: t.collection_merged, severity: ToastSeverity.success);
  }

  Future<void> _confirmDeleteSrtBook(SrtBook book) async {
    final bool hasLocalFiles =
        await resolveAudiobookHasLocalFiles(
          book.audioPaths,
          fromFolderScan: book.audioFromFolderScan,
        ) ||
        (book.bookKey.isNotEmpty &&
            await ReaderFushiSource.instance.hasLocalFiles(
              db: appModel.database,
              bookKey: book.bookKey,
            ));
    if (!mounted) return;
    // P4：确认弹窗给人看，书名过门面（删除本体仍按 raw bookKey/uid 身份执行）。
    final DeleteDecision? decision = await _confirmMediaDelete(
      title: t.srt_delete_title,
      message: t.srt_delete_confirm(title: _srtDisplayTitle(book)),
      disclosure: buildDeletionDisclosure(
        target: DeletionDisclosureTarget.shelfBook,
      ),
      localFilesSubtitle: hasLocalFiles
          ? t.delete_local_files_audio_desc
          : null,
      // 纯字幕书（bookKey 空）不摆「同时删除统计数据」：它的 legacy 阅读统计 /
      // 计数行与墓碑只能按 title 定位，同名 EPUB 的统计会被连坐删掉。
      statisticsSubtitle:
          ReaderFushiSource.srtBookOffersStatisticsDeletion(book)
          ? _statisticsSubtitle
          : null,
    );
    if (decision == null) return;
    final DeleteScope scope = decision.scope;

    if (decision.deleteLocalFiles) {
      // 先停止引用再销毁实体（会话身份：srt-backed 是 uid，EPUB 是 bookKey）。
      await appModel.audiobookHost.audiobookSession.stopIfPlayingAny(<String>[
        book.uid,
        if (book.bookKey.isNotEmpty) book.bookKey,
      ]);
    }
    // BUG-3101：按身份只走一条删除路径（配对了 EPUB 的走 deleteBook 整本删，纯
    // 字幕书走 SrtBookRepository，删除范围在两条路上都落地）。以前 deleteBook 之后
    // 又按 uid 删一次 srt 行，行已被级联删掉、回报 0 行，于是每次都弹「删除书籍失败」。
    final DeleteBookResult result = await ReaderFushiSource.instance
        .deleteSrtShelfBook(
          db: appModel.database,
          book: book,
          thumbnailsDirectory: appModel.thumbnailsDirectory,
          scope: scope,
          deleteLocalFiles: decision.deleteLocalFiles,
          deleteStatistics: decision.deleteStatistics,
        );
    if (mounted) {
      reportLocalFileDeleteFailures(
        result.localFiles,
        source: 'ReaderHistory.deleteSrtBookLocalFiles',
      );
      // 2026-10 体验优化：单本删除此前成功失败都静默；没删到行（已被别处删掉 /
      // 写库失败）时卡片原样留着，用户只会以为没点上。
      if (!result.deleted) {
        final String reason = result.failureReason ?? '';
        FushiToast.show(
          msg: reason.isEmpty
              ? t.epub_delete_error
              : '${t.epub_delete_error}: $reason',
          severity: ToastSeverity.error,
        );
      } else {
        FushiToast.show(
          msg: t.batch_delete_success(n: 1),
          severity: ToastSeverity.success,
        );
      }
      _refreshSrtBooks();
      ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
      _rebuild(() {});
    }
  }

  /// 该书当前是否就是活动后台听书会话。
  bool _isBackgroundListeningBook(String bookKey) {
    final session = appModel.audiobookHost.audiobookSession;
    return session.isActive && session.book?.bookKey == bookKey;
  }

  /// 书架长按菜单切「后台听书」（TODO-291 阶段2）。
  /// - 该书已是活动会话 → 停止后台听书。
  /// - 否则 → 启动该书的后台听书会话（无正在播用该书启动；有别的书在播则顶掉切到该书），
  ///   并拉起悬浮窗。无可播放音频时提示。
  Future<void> _toggleFloatingLyricFromShelf(String bookKey) async {
    Navigator.pop(context);
    if (_isBackgroundListeningBook(bookKey)) {
      await appModel.audiobookHost.stopBackgroundListening();
      if (!mounted) return;
      // 2026-10 体验优化：停止后台听书此前静默，用户不确定点没点上。
      FushiToast.show(
        msg: t.floating_lyric_stop_action,
        severity: ToastSeverity.info,
      );
      _rebuild(() {});
      return;
    }
    final BackgroundListenResult result = await appModel.audiobookHost
        .startBackgroundListening(bookKey);
    if (!mounted) return;
    switch (result) {
      case BackgroundListenStarted():
        break;
      case BackgroundListenNoAudio():
        FushiToast.show(
          msg: t.floating_lyric_no_audio,
          severity: ToastSeverity.error,
        );
      case BackgroundListenAudioIncomplete(
        :final AudiobookLaunchAudioIncomplete refusal,
      ):
        showAudiobookAudioIncomplete(refusal);
      case BackgroundListenLoadFailed():
        FushiToast.show(
          msg: t.audiobook_load_error,
          severity: ToastSeverity.error,
        );
    }
    _rebuild(() {});
  }

  Future<void> _confirmDeleteEpub(MediaItem item, String bookKey) async {
    Navigator.pop(context);
    final bool hasLocalFiles = await ReaderFushiSource.instance.hasLocalFiles(
      db: appModel.database,
      bookKey: bookKey,
    );
    final bool onlineManga = await _isOnlineManga(bookKey);
    if (!mounted) return;
    // P4：确认弹窗给人看，书名过门面（删除本体仍按 raw bookKey 身份执行）。
    final DeleteDecision? decision = await _confirmMediaDelete(
      title: t.epub_delete_title,
      message: t.srt_delete_confirm(
        title: displayTitleForBook(item: item, rawTitle: item.title),
      ),
      disclosure: buildDeletionDisclosure(
        target: DeletionDisclosureTarget.shelfBook,
      ),
      localFilesSubtitle: hasLocalFiles
          ? t.delete_local_files_audio_desc
          : null,
      statisticsSubtitle: _statisticsSubtitle,
      keepDownloadsSubtitle: onlineManga ? t.delete_keep_downloads_desc : null,
    );
    if (decision == null) return;

    if (decision.deleteLocalFiles) {
      // 先停止引用再销毁实体：正在播的就是这本时，句柄不放掉删除必然失败。
      await appModel.audiobookHost.audiobookSession.stopIfPlayingAny(<String>[
        bookKey,
      ]);
    }
    final DeleteBookResult result = await ReaderFushiSource.instance.deleteBook(
      db: appModel.database,
      bookKey: bookKey,
      thumbnailsDirectory: appModel.thumbnailsDirectory,
      scope: decision.scope,
      deleteLocalFiles: decision.deleteLocalFiles,
      deleteStatistics: decision.deleteStatistics,
      keepDownloadedFiles: decision.keepDownloadedFiles,
    );
    if (!mounted) return;
    reportLocalFileDeleteFailures(
      result.localFiles,
      source: 'ReaderHistory.deleteEpubLocalFiles',
    );
    if (!result.deleted) {
      // TODO-1359：不再只弹笼统的「删除书籍失败」——把 deleteBook 回报的原因（同时已
      // 写入 ErrorLogService，可在日志页导出）拼进 toast，让用户知道为什么删不掉。
      final String reason = result.failureReason ?? '';
      FushiToast.show(
        msg: reason.isEmpty
            ? t.epub_delete_error
            : '${t.epub_delete_error}: $reason',
        severity: ToastSeverity.error,
      );
      return;
    }
    // 2026-10 体验优化：成功也给反馈（与批量删除同一文案）。
    FushiToast.show(
      msg: t.batch_delete_success(n: 1),
      severity: ToastSeverity.success,
    );
    _refreshSrtBooks();
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    _rebuild(() {});
  }

  /// 书卡 / 字幕书卡菜单「查看统计」：关掉菜单后按本书身份反查统计。[mediaKeys] 是
  /// 书域统计身份（书 / 漫画是 bookKey，字幕书再加 uid：后台听书时钟对字幕书按 uid
  /// 记账，见 `SessionBookInfo.studyMediaKey`）。
  Future<void> _openItemStatistics(
    MediaItem item,
    Set<String> mediaKeys,
  ) async {
    Navigator.pop(context);
    await showMediaItemStatsDialog(
      context,
      database: appModel.database,
      target: MediaItemStatsTarget(
        mediaKind: kActivityMediaBook,
        mediaKeys: mediaKeys,
        title: item.title,
      ),
    );
  }

  /// 「追踪」：打开本书的追踪对话框（书 / 漫画同走 bookKey；菜单由
  /// [_BookMenuTarget.closing] 先收起。
  Future<void> _openBookTracking(String bookKey) async {
    await showBookTrackingDialog(
      context,
      service: appModel.mediaTrackingService,
      bookKey: bookKey,
      openSeriesCard: trackingSeriesCardOpener(appModel),
    );
  }

  /// 书卡 / 配对字幕书卡「重置阅读状态」：先收起长按菜单，弹确认框（可选只撤最近
  /// 一次会话 / 全清学习记录，默认都不动），确认后经 [resetBookReadingState] 落库
  /// （位置写回开头而不是删行——删行会被同步通道从对端灌回，见该函数文件头），
  /// 再让书列表 / 最近阅读时刻 / 读完集合三份缓存一起失效。
  Future<void> _resetBookReadingState(
    MediaItem item,
    String bookKey, {
    String? srtUid,
  }) async {
    Navigator.pop(context);
    if (bookKey.isEmpty) return;
    final StudyRecordResetScope? records = await showLibraryProgressResetDialog(
      context,
      title: t.library_progress_reset_action,
      message: t.library_progress_reset_book_message,
      trackingOn: appModel.isMediaTrackingOn,
      itemTitle: displayTitleForBook(item: item, rawTitle: item.title),
    );
    if (records == null || !mounted) return;
    try {
      await resetBookReadingState(
        db: appModel.database,
        bookKey: bookKey,
        title: item.title,
        extraStatKeys: <String>{if (srtUid != null) srtUid},
        records: records,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('ReaderHistory.resetReadingState', e, stack);
      if (!mounted) return;
      _afterReadingStateReset();
      FushiToast.show(
        msg: t.library_progress_reset_failed,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    _afterReadingStateReset();
    FushiToast.show(
      msg: t.library_progress_reset_done,
      severity: ToastSeverity.success,
    );
  }

  /// 重置阅读状态之后：书列表（进度）、最近阅读时刻与书架映射一起重取；读完集合是
  /// drift watch 流（completedEpubBookKeysProvider），清标记后自己推新值。
  void _afterReadingStateReset() {
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    ref.invalidate(bookLastReadAtProvider);
    _shelfMapsFuture = _loadShelfMaps();
    _rebuild(() {});
  }

  Future<void> _openIllustrations(MediaItem item, String bookKey) async {
    Navigator.pop(context);
    final EpubBookRow? row = await appModel.database.getEpubBook(bookKey);
    if (!mounted || row == null) return;
    Navigator.push(
      context,
      adaptivePageRoute(
        context: context,
        builder: (_) => IllustrationsViewerPage(
          // P4：页标题给人看，过门面；插画定位身份走 extractDir + uid（v82：
          // revealed_images 键 = EpubBooks.uid，行在手直接取）。
          bookTitle: displayTitleForBook(item: item, rawTitle: item.title),
          extractDir: rootRegistry.localPathOrEmpty(row.extractDir),
          bookUid: row.uid,
          database: appModel.database,
          // 「跳到此插图」：画廊已自行 pop，这里按插图所在章 / 章内位置开书
          // （与阅读器内切卷跳章同一条 initialBookmarkJump 路径）。
          onJumpTo: (EpubImageRef image) => appModel.openMedia(
            ref: ref,
            mediaSource: item.getMediaSource(appModel: appModel),
            item: item,
            initialBookmarkJump: Bookmark(
              sectionIndex: image.jumpChapterIndex,
              normCharOffset: image.normCharOffset,
              label: '',
              createdAt: DateTime.now(),
            ),
          ),
        ),
      ),
    );
  }

  /// 书架卡片菜单「重新导入」（字幕书）：音频 + 字幕两半一起换。
  ///
  /// **先按有声书身份分流**：EPUB / 漫画有声书除了 `audiobooks` 行还有一条配对的
  /// `srt_books` 行（`srtbook_epub_<bookKey>`），书架把它渲染成 SRT 卡片，这个菜单项
  /// 因此也出现在有声书卡上。配对行的身份绑定在正文书上（[SrtBook.textBookKey]），
  /// cue 与进度都在正文 bookKey 命名空间：交给有声书导入对话框（它会补 `audiobooks`
  /// 行、音频与字幕两半都能换）。只有独立字幕书走字幕书重新导入。
  ///
  /// 判据只看身份绑定，不看「这个 bookKey 有没有 `audiobooks` 行」：只剩配对行的有声书
  /// 没有那一行，按表判会把它当独立字幕书，换完字幕 cue 落进它不读的命名空间（v183 I1
  /// 复审）。
  Future<void> _openSrtBookReimport(SrtBook book) async {
    final String? textBookKey = book.textBookKey;
    if (textBookKey != null) {
      await _openAudiobookImportForKey(textBookKey);
      return;
    }

    final SrtBookRepository repo = SrtBookRepository(appModel.database);
    final SrtBookReimportOutcome? outcome =
        await showAppDialog<SrtBookReimportOutcome>(
          context: context,
          builder: (_) => SrtBookReimportDialog(
            book: book,
            db: appModel.database,
            repo: repo,
            stopPlayback: () => ref
                .read(audiobookHostProvider)
                .audiobookSession
                .stopIfPlayingAny(<String>[book.uid, book.bookKey]),
          ),
        );
    if (outcome == null || !mounted) return;
    _refreshSrtBooks();
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    _rebuild(() {});
  }

  /// 给正文由 cue 生成（或根本没生成正文）的字幕书配上用户的书籍文件。
  ///
  /// 预填这本书现有的音频与字幕（都在 App 私有目录里，用户在选择器里找不到），
  /// 用户只选 EPUB，走书籍导入对话框唯一的对齐导入路径。新书自带音频 / 字幕的
  /// 副本，所以导入成功后原字幕书成了重复条目——交给标准删除确认让用户决定。
  Future<void> _attachEpubToSrtBook(SrtBook book) async {
    final SrtBookEpubAttachPrefill prefill =
        await resolveSrtBookEpubAttachPrefill(book);
    if (!mounted) return;
    final bool? imported = await showAppDialog<bool>(
      context: context,
      builder: (_) => BookImportDialog(
        prefs: appModel.prefsRepo,
        repo: SrtBookRepository(appModel.database),
        audiobookRepo: AudiobookRepository(appModel.database),
        db: appModel.database,
        requireBook: true,
        initialSubtitlePath: prefill.subtitlePath,
        initialAudioPaths: prefill.audioPaths.isEmpty
            ? null
            : prefill.audioPaths,
      ),
    );
    if (imported != true || !mounted) return;
    _refreshSrtBooks();
    ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
    _rebuild(() {});
    FushiToast.show(
      msg: t.srt_book_attach_epub_remove_old_hint,
      severity: ToastSeverity.info,
    );
    await _confirmDeleteSrtBook(book);
  }

  Future<List<String>> _pickSrtAudioFiles() async {
    final Set<String> audioExtensions = AudiobookStorage.audioExtensions
        .map((String ext) => ext.replaceFirst('.', ''))
        .toSet();
    final List<String> paths = await pickRealFilePaths(
      context: context,
      appModel: appModel,
      allowedExtensions: audioExtensions,
    );
    return orderAudiobookFiles(paths);
  }

  Future<void> _openAudiobookImport(MediaItem item, String bookKey) async {
    await _openAudiobookImportForKey(bookKey);
  }

  Future<void> _openAudiobookStudio(String bookKey) async {
    await openTtsStudioPage(context, appModel: appModel, bookKey: bookKey);
    if (mounted) _rebuild(() {});
  }

  /// 漫画卡「导入有声漫画」直达入口（拍板 Ew0AxAgycu）：与有声漫画工作台里的导入
  /// 步骤同一个函数，只是不必先进工作台。
  Future<void> _importMangaAudio(String bookKey) async {
    await pickAndImportMangaAudio(appModel.database, bookKey);
    if (mounted) _rebuild(() {});
  }

  /// 打开 [AudiobookImportDialog] 本体（调用方负责先收起自己的菜单）。
  /// 卡菜单入口与字幕书「重新导入」的分流入口共用，避免第二处手抄 extractDir 查询。
  Future<void> _openAudiobookImportForKey(String bookKey) async {
    final EpubBookRow? row = await appModel.database.getEpubBook(bookKey);
    if (!mounted) return;
    await showAppDialog<bool>(
      context: context,
      builder: (_) => AudiobookImportDialog(
        prefs: appModel.prefsRepo,
        bookKey: bookKey,
        repo: AudiobookRepository(appModel.database),
        extractDir: rootRegistry.tryResolveNullable(row?.extractDir),
      ),
    );
    if (mounted) {
      _refreshSrtBooks();
      _rebuild(() {});
    }
  }

  /// 文件拖入书架后的路由：分类 → 命中测试 → 决策 → 打开对应对话框/提示。
  /// [globalPosition] 为 [FushiFileDropTarget] 透出的 Flutter global/view 坐标，
  /// 可直接与卡片登记表（同坐标系屏幕矩形）命中测试。分发本体在
  /// [routeReaderShelfDrop]，与书 / 漫画「导入」视图的整页落点共用（IM2）。
  Future<void> _handleShelfDrop(List<String> paths, Offset globalPosition) =>
      routeReaderShelfDrop(
        context: context,
        appModel: appModel,
        mangaOnly: _mangaOnly,
        paths: paths,
        globalPosition: globalPosition,
        hitTestCard: _cardDropRegistry.hitTest,
        onLibraryChanged: () {
          _refreshSrtBooks();
          ref.invalidate(fushiBooksProvider(JapaneseLanguage.instance));
        },
        onAudiobookAttached: () => _rebuild(() {}),
      );

  /// 书的内容语言选择框。选择器 UI 与词典共用（[showContentLanguagePicker]），
  /// 这里只负责读当前值与写库。
  ///
  /// 写完刷新页面即可——阅读器下次开书时读 EpubBooks.language 建链；书已经开着
  /// 时改语言不即时重渲（正文 CSS 在开书时生成），关掉重开生效。
  Future<void> _openBookLanguagePicker(String bookKey) async {
    Navigator.pop(context);
    final FushiDatabase db = appModel.database;
    final EpubBookRow? row = await db.getEpubBook(bookKey);
    final String? inherited = await declaredContentLanguage(
      db,
      MediaKind.epub,
      bookKey,
      own: null,
    );
    if (!mounted) return;
    final String? current = row?.language;
    await showContentLanguagePicker(
      context: context,
      title: t.book_language_action,
      description: t.book_language_description,
      current: current,
      // 书没有「自动值」可显示：dc:language 在导入时就直接写进了同一列，读回来
      // 分不清是自动回填的还是用户手动指定的。选「自动」后会继承所在合集的默认语言，
      // 有的话显示它；没有留空 = 只显示「自动」这一项本身。
      autoDetected: inheritedContentLanguageLabel(inherited),
      // 写完不刷新书架：语言不出现在卡片上，重建一遍纯属浪费。生效点在阅读器
      // 开书时读这一列建字体链。
      onSelected: (String? tag) => db.updateEpubBookLanguage(bookKey, tag),
    );
  }

  Future<void> _openCssEditor(String bookKey) async {
    final EpubBookRow? row = await appModel.database.getEpubBook(bookKey);
    final String extractDir = rootRegistry.localPathOrEmpty(row?.extractDir);
    final bool exists = await EpubStorage.bookDirExists(extractDir);
    if (!exists) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          FushiSnackBar(content: Text(t.book_css_editor_no_extract_dir)),
        );
      }
      return;
    }
    if (mounted) {
      await Navigator.push(
        context,
        adaptivePageRoute<void>(
          context: context,
          builder: (_) => BookCssEditorPage(extractDir: extractDir),
        ),
      );
    }
  }

  Future<void> _openBookProfilePicker(MediaItem item, String bookKey) async {
    Navigator.pop(context);
    final ProfileRepository profileRepo = ref.read(profileRepositoryProvider);
    final ProfileUiState profileState = ref.read(profileViewModelProvider);
    // 生效值表按这部作品的绑定层解析（组合阶段 6），媒体类型 / 内容语言与开书时同一判据。
    final ({ProfileMediaKind mediaType, String? languageTag}) bookContext =
        await resolveBookProfileContext(
          appModel.database,
          bookKey,
          manga: item.mediaSourceIdentifier == MangaFushiSource.kUniqueKey,
        );
    if (!mounted) return;

    await showAppDialog<void>(
      context: context,
      builder: (ctx) => _BookProfileDialog(
        bookUid: bookKey,
        title: item.title,
        mediaType: bookContext.mediaType,
        languageTag: bookContext.languageTag,
        profileRepo: profileRepo,
        editing: ref.read(profileViewModelProvider.notifier),
        profiles: profileState.profiles,
        activeProfileName: profileState.activeProfile?.name ?? '',
      ),
    );
  }
}

class _AudiobookInfo {
  const _AudiobookInfo({required this.hasAudiobook, required this.healthKind});
  final bool hasAudiobook;
  final HealthKind healthKind;
}

/// 书架批量删除的阻塞式进度弹窗（2026-10 体验优化）。
class _ShelfBatchDeleteProgressDialog extends StatelessWidget {
  const _ShelfBatchDeleteProgressDialog({
    required this.progress,
    required this.total,
  });

  final ValueNotifier<int> progress;
  final int total;

  @override
  Widget build(BuildContext context) {
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    return FushiDialogFrame(
      maxWidth: 360,
      scrollable: false,
      child: Padding(
        padding: EdgeInsets.all(tokens.spacing.card),
        child: ValueListenableBuilder<int>(
          valueListenable: progress,
          builder: (BuildContext context, int done, Widget? _) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  '${t.delete_in_progress} $done / $total',
                  style: tokens.type.listTitle,
                ),
                SizedBox(height: tokens.spacing.gap),
                // 设计系统分派版：MD3 走 M3E 波浪轨道，Apple 走细轨。
                FushiLinearProgressIndicator(
                  value: total == 0 ? null : done / total,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
