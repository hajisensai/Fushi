// GENERATED-NOTE: extracted from reader_fushi_history_page.dart (TODO-587).
part of '../reader_fushi_history_page.dart';

/// 书架封面图铺满书皮：等比缩放（永不变形）、居中，比书形更窄的封面上下各裁一点。
///
/// 封面区恒为书封比例（[shelfBookCellAspectRatio]，1:1.42），常见的 2:3 封面上下合计
/// 只裁约 5%。此前是 [BoxFit.fitHeight]：那时封面区比书封扁（TODO-552），铺满会裁掉
/// 一大截；现在它只会让窄封面两侧露出书皮衬底（用户 2026-12-23「不要裸露」）。
BoxFit get _bookCardCoverFit => BoxFit.cover;

/// Book / audiobook / SRT / remote shelf card slot aspect ratio (width / height).
///
/// 书类卡槽取接近书封的竖长比例，封面铺满时几乎不裁（TODO-786）。
///
/// 2026-10-25 库页定版：封面下的文字块换成 [ShelfCardMeta]（标题两行 + 副行一行
/// + 进度条，约 74px，随文字缩放），封面区要保持约 1:1.42 的竖长书封比例。按
/// 三档网格宽度（150 / 180 / 210，卡内四边各让 12px）推算：封面高 = 1.42 × 内宽，
/// 卡槽高 = 封面高 + 文字块 + 24，卡槽比例落在 0.55–0.58，取中间档 180 / 320。
const double kShelfBookCardAspectRatio = 180 / 320;

/// card domain methods extracted via part-of (TODO-587); shared private scope.
extension _ReaderHistoryCardWidgets on _ReaderFushiHistoryPageState {
  String? _existingCoverFilePath(String? coverPath) {
    if (coverPath == null || coverPath.isEmpty) return null;
    try {
      return File(coverPath).existsSync() ? coverPath : null;
    } catch (_) {
      return null;
    }
  }

  Widget? _buildCoverFromUri(String? coverUri, IconData placeholderIcon) {
    if (coverUri == null || coverUri.isEmpty) return null;
    String? coverPath;
    if (coverUri.startsWith('file://')) {
      try {
        coverPath = Uri.parse(coverUri).toFilePath();
      } catch (_) {
        coverPath = null;
      }
    } else if (p.isAbsolute(coverUri)) {
      coverPath = coverUri;
    }
    final String? existingPath = _existingCoverFilePath(coverPath);
    return existingPath == null
        ? null
        : _buildFileCover(existingPath, placeholderIcon);
  }

  Widget _buildFileCover(String coverPath, IconData placeholderIcon) {
    return FadeInImage(
      imageErrorBuilder: (_, __, ___) => _coverPlaceholderIcon(placeholderIcon),
      placeholder: MemoryImage(kTransparentImage),
      // BUG-959: 降采样解码，避免 EPUB 原始封面(常 1600×2400)整帧撑爆 ImageCache。
      image: resizedFileImage(File(coverPath)),
      fit: _bookCardCoverFit,
    );
  }

  Widget _coverPlaceholderIcon(IconData icon) {
    // 巡检 B11：深色主题下无封面占位与背景零对比。改走共享占位
    // [ShelfCoverPlaceholder]（与视频库 / 游戏库同一件）：MD3 = 比卡面高一阶的
    // surfaceContainerHigh 柔和填充、Apple = tertiaryFill 系统灰填充，都不再画
    // 1px 描边方框；墨水屏由组件自己保留描边不填充。
    return ShelfCoverPlaceholder(icon: icon);
  }

  Widget _bookCardShell({
    required VoidCallback onTap,
    required VoidCallback onLongPress,
    required Widget child,
    // TODO-786：卡槽宽高比由调用点显式传入——书/有声书/SRT/远端统一用
    // [kShelfBookCardAspectRatio]（书架视频分区死路径已删，视频卡归「视频」tab）。
    // 参数化而非在壳里硬编码媒体类型分支。
    required double slotAspectRatio,
    Key? cardKey,
    FushiFocusId? focusId,
    String? selectionKey,
    Object? dragBookId,
    void Function(BookTagRow tag)? onTagDropped,
    MediaRef? dragMediaRef,
    String? dragLabel,
    // 可标 NSFW 的本地宿主（远端条目为 null）：封面按「模糊 NSFW 封面」打模糊。
    MediaNsfwTarget? nsfw,
  }) {
    final bool selected =
        selectionKey != null && _selectedKeys.contains(selectionKey);
    final FushiDesignTokens tokens = FushiDesignTokens.of(context);
    final SelectionSlot? slot = selectionKey == null
        ? null
        : SelectionSlot.loose(selectionKey);
    // 从封面放大打开、返回时缩回封面：[card] 是 [FushiZoomSource] 之下的
    // context，打开前从它激活起点。
    void handleTap(BuildContext card) {
      void open() => FushiZoomSource.opener(card, onTap)();
      if (slot == null) {
        open();
        return;
      }
      if (_selectionMode) {
        _toggleSelection(slot.looseKey!);
        return;
      }
      // 桌面 Ctrl/⌘（macOS）/ Shift + 点击 = 不经工具栏直接进多选并选中该卡。
      if (selectionEntryModifierPressed(context)) {
        _enterSelectionWith(slot);
        return;
      }
      open();
    }

    Widget buildInteractive(BuildContext card) {
      final VoidCallback longPress = FushiZoomSource.opener(card, onLongPress);
      Widget interactiveCard = ContextMenuTrigger(
        // 桌面端鼠标右键打开与长按相同的书籍上下文菜单（PC 用户惯例），多选态压制不变。
        // 哪个鼠标键唤出由绑定表决定（默认右键），不再硬绑次按钮。多选态下参与勾选
        // 的卡右键弹针对选中集的批量菜单（#3803）；不参与勾选的卡（slot == null）
        // 右键让位，不弹与它无关的批量菜单。
        onInvoke: contextMenuInvoker(
          _selectionMode ? (slot == null ? null : _showBatchMenu) : longPress,
        ),
        child: Padding(
          key: cardKey,
          padding: EdgeInsets.all(
            ShelfGridCellInset.of(context, tokens.spacing.rowVertical),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              canRequestFocus: false,
              // 封面即卡片：状态层 / 水波与封面同圆角（[shelfCoverRadius]）。
              borderRadius: shelfCoverRadius(context),
              // 封面卡不画状态层 / 水波（2026-10-25）：悬停 / 按下的灰底会在
              // 封面后面露出一块底板，反馈由 FushiHoverLift 与材质扫光负责。
              overlayColor: const WidgetStatePropertyAll<Color>(
                Colors.transparent,
              ),
              splashFactory: NoSplash.splashFactory,
              onTap: () => handleTap(card),
              // 未进入选择态时，触屏与桌面长按都保留上下文菜单；只有显式进入选择态后
              // 才摘掉卡片识别器，让祖先 SelectionDragArea 接管长按扫选。
              onLongPress: _selectionMode ? null : longPress,
              child: AspectRatio(
                aspectRatio: slotAspectRatio,
                // 勾选圈与选中罩画在**封面上**（卡内 [ShelfCoverFrame] 读这一层），
                // 不再连标题 footer 一起罩住整个卡槽。
                child: ShelfCoverSelection(
                  selectionMode: _selectionMode && selectionKey != null,
                  selected: selected,
                  child: MediaNsfwCoverScope(target: nsfw, child: child),
                ),
              ),
            ),
          ),
        ),
      );
      if (focusId != null &&
          FushiFocusRoot.maybeControllerOf(context) != null) {
        interactiveCard = Actions(
          actions: <Type, Action<Intent>>{
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                handleTap(card);
                return null;
              },
            ),
          },
          child: FushiFocusTarget(id: focusId, child: interactiveCard),
        );
      }
      // Gamepad long-press (hold A) on the focused card invokes the same
      // onLongPress as the mouse (book details / actions). In selection mode the
      // long-press is disabled (tap toggles selection), so it's a pass-through.
      return GamepadLongPressActions(
        onLongPress: _selectionMode ? null : longPress,
        child: interactiveCard,
      );
    }

    final Widget card = FushiZoomSource(
      id: focusId ?? selectionKey ?? cardKey,
      borderRadius: shelfCoverRadius(context),
      child: Builder(builder: buildInteractive),
    );
    // 悬停抬升：与游戏库 / 视频库同一个壳（内含墨水屏与「减弱动态效果」两处
    // 降级）。多选态关掉——那时卡片是勾选目标，跟指针放大只会干扰框选。
    // AnimatedScale 只做绘制变换、不改变 layout 尺寸，
    // `book_drag_target_layout_test.dart` 的等尺寸断言仍成立。
    Widget result = FushiHoverLift(
      enabled: !_selectionMode,
      builder: (BuildContext _, bool __) => card,
    );
    if (dragBookId != null && onTagDropped != null && !_selectionMode) {
      result = BookDragTarget(
        bookId: dragBookId,
        onTagDropped: onTagDropped,
        child: result,
      );
    }
    // 拖卡进合集：拖拽源包在标签 drop target **外面**——两者方向相反（这张卡既能
    // 被拖走、也能接住落下的标签），泛型不同互不干扰；Draggable 只加 Listener，
    // 不改变布局（`book_drag_target_layout_test.dart` 的等尺寸断言仍成立）。
    if (dragMediaRef != null && !_selectionMode) {
      result = MediaCardDraggable(
        mediaRef: dragMediaRef,
        label: dragLabel ?? '',
        child: result,
      );
    }
    // 长按扫选靠命中测试反查「手指下面是哪一格」，故身份标记包在最外层（
    // [MetaData] 默认 deferToChild，只有真命中卡片时才进命中路径）。不改布局。
    if (slot != null) {
      result = SelectionSlotTarget(slot: slot, child: result);
    }
    return result;
  }

  /// 书卡布局（2026-10-25 库页定版）：上面是封面（材质由网格外的
  /// [ShelfCoverMaterialScope] 决定），下面是 [ShelfCardMeta] 文字块。
  ///
  /// 用户原话「全部都不用角标设计」：封面上**不压任何角标**——类型、对齐状态、
  /// 远端 ☁、下载状态、标签、进度条一律进封面下的副行（[meta] + [tags]）。封面上
  /// 只剩多选勾选圈 / 选中罩（共享 [ShelfCoverFrame] 画）和导入 / 下载中的居中
  /// 加载遮罩（[loadingOverlay]，BUG-990 / 远端下载进行中）。
  ///
  /// [byline]（作者）与 [continuesOnTap]（点卡 = 接着读，色块拼贴首块据此画
  /// 「继续」按钮外观）只在封面色块卡上用；原网格卡的文字块不变。[series]
  /// 非 null（单本有刮削资料 / 横版背景图）时色块换系列色块：[cover] 当竖版
  /// 海报斜放、背景图铺尾侧、概览 / chip 来自刮削资料。
  Widget _bookCardLayout({
    required String title,
    required Widget cover,
    required _ShelfMetaSpec meta,
    List<BookTagRow> tags = const <BookTagRow>[],
    Widget? loadingOverlay,
    String? byline,
    bool continuesOnTap = false,
    FushiSeriesMeta? series,
  }) {
    final Widget metaBlock = ShelfCardMeta(
      title: title,
      subtitle: meta.status,
      leadingIcon: meta.icon,
      tone: meta.tone,
      progress: meta.progress,
      completed: meta.completed,
      trailing: tags.isEmpty ? null : ShelfMetaTags(tags: _shelfMetaTags(tags)),
    );
    final String? tooltip = meta.tooltip;
    // 库页布局为拼贴 / 规整色块时，格子包了 [FushiCoverBlockScope]：同一份信息
    // 换成封面色块卡（[_shelfCoverBlock]），卡壳与交互不变。scope 在格子里、
    // 不在页面 context 上，所以经 Builder 在卡内读。
    return Builder(
      builder: (BuildContext cellContext) {
        final FushiCoverBlockSize? block = FushiCoverBlockScope.maybeOf(
          cellContext,
        );
        if (block != null) {
          return _shelfCoverBlock(
            size: block,
            title: title,
            covers: <Widget>[cover],
            meta: meta,
            tags: tags,
            coverOverlay: loadingOverlay,
            byline: byline,
            continuesOnTap: continuesOnTap,
            series: series,
          );
        }
        return _bookCardGridLayout(
          cover: cover,
          metaBlock: metaBlock,
          meta: meta,
          tooltip: tooltip,
          loadingOverlay: loadingOverlay,
        );
      },
    );
  }

  /// 原封面网格的书卡：封面 + 封面下 [ShelfCardMeta]。
  Widget _bookCardGridLayout({
    required Widget cover,
    required Widget metaBlock,
    required _ShelfMetaSpec meta,
    required String? tooltip,
    required Widget? loadingOverlay,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: _bookCardCoverFrame(
            Stack(
              fit: StackFit.expand,
              children: [
                ClipRect(child: cover),
                if (loadingOverlay != null)
                  Positioned.fill(child: Center(child: loadingOverlay)),
              ],
            ),
          ),
        ),
        SizedBox(
          // 随文字缩放变高（BUG-1184 同一诉求：大字号下文字不被裁）。
          height: ShelfCardMeta.heightFor(context),
          child: KeyedSubtree(
            key: meta.key,
            child: tooltip == null
                ? metaBlock
                : FushiTooltip(message: tooltip, child: metaBlock),
          ),
        ),
      ],
    );
  }

  /// 封面框是共享 [ShelfCoverFrame]：材质库页（网格外有 [ShelfCoverMaterialScope]）
  /// 画光面书皮 + 接触阴影 + 悬停扫光；墨水屏 / 无材质时退回描边或圆角封面框。
  Widget _bookCardCoverFrame(Widget child) {
    return ShelfCoverFrame(child: child);
  }

  /// 副行尾部的用户标签（[ShelfMetaTags]：标签色点 + 名字）。状态文字留在副行
  /// 正文，标签不再拼成 `#tag` 文本（用户 2026-10-26：「#4⭐」太抽象）。
  List<ShelfMetaTag> _shelfMetaTags(List<BookTagRow> tags) => <ShelfMetaTag>[
    for (final BookTagRow tag in tags)
      (label: tag.name, color: Color(tag.colorValue)),
  ];

  /// 条目的阅读比例（0–1），口径见 [shelfReadFraction]。
  double _itemReadFraction(MediaItem item, {bool completed = false}) =>
      shelfReadFraction(
        completed: completed,
        position: item.position,
        duration: item.duration,
      );

  /// 阅读状态文案，口径见 [bookReadProgressLabel]。
  String _readProgressLabel(double fraction, {bool completed = false}) =>
      bookReadProgressLabel(fraction, completed: completed);

  /// 本地书卡的副行：普通书 / 漫画只写阅读状态（不标类型）；有声书写「🎧 有声书 ·
  /// 46%」，对齐失败 / 部分对齐换错误 / 警示语气与原因。
  ///
  /// [condition]（[bookSourceConditionsProvider] 查出的这本书的状况）优先于其余各支：
  /// 受管内容不在了的书整行换成错误语气的「不可用」（悬停给出原因与怎么恢复，拍板台
  /// 1DaVBFXQEIc）——它打不开，进度 / 对齐状态此刻都不是用户要看的；原件在入库后变过的
  /// 书在阅读状态前接警示语气的「原件已变更」（1DaVBFXQEIb）。
  _ShelfMetaSpec _localBookMeta({
    required double fraction,
    required bool completed,
    bool audiobook = false,
    HealthKind health = HealthKind.notApplicable,
    bool updateAvailable = false,
    bool audiobookDownloadFailed = false,
    BookSourceCondition? condition,
  }) {
    final String status = _readProgressLabel(fraction, completed: completed);
    final bool done = completed || fraction >= 1;
    final BookUnavailableReason? unavailable = condition?.unavailable;
    if (unavailable != null) {
      return _ShelfMetaSpec(
        key: _kBookUnavailableMetaKey,
        status: t.book_unavailable_meta,
        icon: FushiIcons.error,
        tone: ShelfMetaTone.error,
        progress: fraction,
        completed: done,
        tooltip: bookUnavailableReasonText(unavailable),
      );
    }
    if (condition?.sourceChanged ?? false) {
      return _ShelfMetaSpec(
        key: _kBookSourceChangedMetaKey,
        status: '${t.book_source_changed_meta} · $status',
        icon: FushiIcons.warning,
        tone: ShelfMetaTone.warning,
        progress: fraction,
        completed: done,
        tooltip: t.book_source_changed_tooltip,
      );
    }
    // 从对端下这本书时正文落地了、有声书包没下成：失败写在这本书自己的卡上（书照常
    // 可读，补拉入口在书卡菜单）。本机已经有有声书（例如之后由同步补齐）时不再提示。
    if (audiobookDownloadFailed && !audiobook) {
      return _ShelfMetaSpec(
        key: _kAudiobookDownloadFailedMetaKey,
        status: '${t.shelf_card_meta_audiobook_download_failed} · $status',
        icon: FushiIcons.error,
        tone: ShelfMetaTone.error,
        progress: fraction,
        completed: done,
        tooltip: t.remote_book_audiobook_download_failed,
      );
    }
    if (!audiobook) {
      return _ShelfMetaSpec(
        status: status,
        progress: fraction,
        completed: done,
      );
    }
    switch (health) {
      case HealthKind.failed:
        return _ShelfMetaSpec(
          status: t.shelf_card_meta_alignment_failed,
          icon: FushiIcons.error,
          tone: ShelfMetaTone.error,
          progress: fraction,
          completed: done,
        );
      case HealthKind.partial:
        return _ShelfMetaSpec(
          status: '${t.shelf_card_meta_alignment_partial} · $status',
          icon: FushiIcons.warning,
          tone: ShelfMetaTone.warning,
          progress: fraction,
          completed: done,
        );
      case HealthKind.ok:
      case HealthKind.unrun:
      case HealthKind.running:
      case HealthKind.notApplicable:
        // 从互联对端下载的有声书，host 上之后换过音频 / 字幕：提示可下载更新
        // （对齐失败 / 部分对齐的提示更要紧，留给上面两支）。
        if (updateAvailable) {
          return _ShelfMetaSpec(
            status:
                '${t.section_audiobook} · '
                '${t.remote_book_audiobook_update_available}',
            icon: FushiIcons.cloudSync,
            progress: fraction,
            completed: done,
            key: _kAudiobookUpdateMetaKey,
            tooltip: t.remote_book_audiobook_update_download,
          );
        }
        return _ShelfMetaSpec(
          status: '${t.section_audiobook} · $status',
          icon: FushiIcons.audiobook,
          progress: fraction,
          completed: done,
        );
    }
  }
}

/// 「不可用」副行的 key（widget 测试定位用）。
const ValueKey<String> _kBookUnavailableMetaKey = ValueKey<String>(
  'shelf_meta_book_unavailable',
);

/// 「原件已变更」副行的 key（widget 测试定位用）。
const ValueKey<String> _kBookSourceChangedMetaKey = ValueKey<String>(
  'shelf_meta_book_source_changed',
);

/// [reason] 给用户看的一句话：文件为什么不在、怎么恢复。
String bookUnavailableReasonText(BookUnavailableReason reason) =>
    switch (reason) {
      BookUnavailableReason.sourceOffline => t.book_unavailable_source_offline,
      BookUnavailableReason.originalMissing =>
        t.book_unavailable_original_missing,
      BookUnavailableReason.needsRescan => t.book_unavailable_needs_rescan,
      BookUnavailableReason.needsReimport => t.book_unavailable_needs_reimport,
    };

/// 「有声书下载失败」副行的 key（widget 测试定位用）。
const ValueKey<String> _kAudiobookDownloadFailedMetaKey = ValueKey<String>(
  'shelf_meta_audiobook_download_failed',
);

/// 字幕书「字幕没能分到各音频文件」副行的 key（widget 测试定位用）。
const ValueKey<String> _kSrtCuesNotSplitMetaKey = ValueKey<String>(
  'shelf_meta_srt_cues_not_split',
);

/// 「对端有更新」副行的 key（widget 测试定位用）。
const ValueKey<String> _kAudiobookUpdateMetaKey = ValueKey<String>(
  'shelf_meta_audiobook_update',
);

/// 封面下副行的内容（[_ReaderHistoryCardWidgets._bookCardLayout] 的 `meta`）。
///
/// [status] 是副行的状态段（标签由布局接在后面）；[progress] 为 null 时不画进度条
/// （仍占位，同一网格行高一致）；[key] 挂在文字块上，供 widget 测试定位某一种状态
/// （如远端「未下载」/「下载失败」）；[tooltip] 非空时整块文字悬停给出完整说明。
class _ShelfMetaSpec {
  const _ShelfMetaSpec({
    this.status,
    this.icon,
    this.tone = ShelfMetaTone.normal,
    this.progress,
    this.completed = false,
    this.key,
    this.tooltip,
  });

  final String? status;
  final IconData? icon;
  final ShelfMetaTone tone;
  final double? progress;
  final bool completed;
  final Key? key;
  final String? tooltip;
}
