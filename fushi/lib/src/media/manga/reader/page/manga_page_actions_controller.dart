/// 漫画阅读页的落点动作（L4 拆漫画页 State 第三轮）：右键菜单、触屏长按页图面板、
/// 中键 / 侧键「跳到点击句」，以及它们共用的落点解析（点中那句、可复制的 OCR
/// 文本、演出稿里的那句配音）和动作本体（复制文字、图片动作、设为封面）。
///
/// 原先散在 `_MangaFushiPageState` 里（`_showReaderContextMenu`、
/// `_onMangaPageLongPress`、`_onMangaPointerSeek`、`_hitSentenceAt`、
/// `_playFromTargetAt`、`_audioLineTargetAt`、`_editAudioLine`、`_ocrCopyTextsAt`、
/// `_copyOcrText`、`_runMangaPageImageAction`、`_setMangaPageAsCover`，以及菜单项
/// 枚举和两个记录类型）。页面只经 [MangaPageActionsHost] 给它落点要读的状态和
/// 菜单里那几条翻页 / 缩放 / 方向命令。
library;

import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_line_editor.dart'
    show editMangaAudioLineInPlace, mangaAudioHasLineAt;
import 'package:fushi/src/media/manga/manga_overlay_html.dart'
    show mangaSentenceGroupBlockIndices;
import 'package:fushi/src/media/manga/manga_view_prefs.dart'
    show kMangaZoomMaxPercent, kMangaZoomMinPercent;
import 'package:fushi/src/media/manga/reader/manga_lookup_pause.dart'
    show MangaLookupSentence;
import 'package:fushi/src/media/manga/reader/manga_page_sentences.dart'
    show mangaPageCopyText, mangaSentenceGroupCopyText;
import 'package:fushi/src/media/manga/reader/page/manga_sentence_favorite.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart'
    show mangaSeekToClickedLineClaimsButton;
import 'package:fushi/src/media/manga/reader/page/manga_reader_page_pure.dart'
    show mangaHitPageIndex;
import 'package:fushi/src/reader/image_actions_sheet.dart'
    show
        ImageAction,
        ImageSheetExtraAction,
        imageActionIcon,
        imageActionLabel,
        imageActionsFor,
        runImageAction,
        showImageActionsSheet;
import 'package:fushi/src/shortcuts/shortcut_registry.dart';
import 'package:fushi/src/utils/components/fushi_haptics.dart'
    show fushiLiftHaptic;
import 'package:fushi/src/utils/components/fushi_material_components.dart'
    show FushiPopupMenuItem;
import 'package:fushi/src/utils/components/glass/fushi_glass_overlays.dart'
    show showFushiContextMenu;
import 'package:fushi/src/utils/fushi_icons.dart';
import 'package:fushi/src/utils/misc/fushi_toast.dart';
import 'package:fushi/src/utils/misc/image_file_saver.dart'
    show defaultTargetPlatformForImageSave;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

/// 右键菜单项。图片动作项带对应的全局 [ImageAction]。
enum _MangaContextAction {
  playFromSentence,
  copyText,
  favoriteText,
  copyPageText,
  editAudioLine,
  previous,
  next,
  jump,
  direction,
  zoomIn,
  zoomOut,
  copyImage(ImageAction.copy),
  shareImage(ImageAction.share),
  saveImage(ImageAction.save),
  setCover;

  const _MangaContextAction([this.imageAction]);

  /// 图片动作项对应的全局 [ImageAction]；非图片项为 null。
  final ImageAction? imageAction;

  static _MangaContextAction forImageAction(ImageAction action) =>
      values.firstWhere((_MangaContextAction a) => a.imageAction == action);
}

/// 长按 / 右键落点可复制的 OCR 文本：[sentence] 点中那句，[page] 整页。
typedef _MangaOcrCopyTexts = ({String? sentence, String? page});

/// 落点动作控制器向页面要的东西。
abstract interface class MangaPageActionsHost {
  /// 页面还挂着（`State.mounted`）。
  bool get pageActionsHostAlive;

  /// 弹菜单 / 面板、发触感用的 context。
  BuildContext get pageActionsHostContext;

  /// 本卷 OCR 真值（落点页号越界判据、点中那句、可复制文本都从它算）。
  MokuroPayload? get pageActionsHostPayload;

  /// 当前跨页方向是否从右往左（整页复制按阅读顺序排句）。
  bool get pageActionsHostRtl;

  /// 本次会话的缩放倍率（菜单缩放项的文案与可用性）。
  int get pageActionsHostZoomPercent;

  /// WebView 顶部在屏幕上的下移量（固定态顶栏让位时 WebView 不从屏幕 0 开始）。
  double get pageActionsHostWebViewTopInset;

  /// 本页书行（设为封面写回它）。
  EpubBookRow? get pageActionsHostBookRow;

  /// 只有呈现完成的载荷才允许记录出处，章切换过程中身份与图片可能暂时不一致。
  bool get pageActionsHostSwitchingChapter;
  String? get pageActionsHostChapterKey;
  String get pageActionsHostChapterName;

  /// 0-based 整卷页码对应的页图文件（本地卷按 manga.json，在线章取会话缓存）。
  Future<File?> pageActionsHostPageFileAt(int pageIndex);

  /// 成品音频 / 现场朗读接得上这句（「从此句播放」列不列）。
  bool pageActionsHostCanPlayFrom(MangaLookupSentence sentence);

  /// 从这句开始播。
  void pageActionsHostPlayFrom(MangaLookupSentence sentence);

  /// 非左键按下已把 OS 键盘焦点交给原生 WebView：收回来。
  void pageActionsHostReclaimFocus();

  /// 菜单「上一页 / 下一页」（连续模式按页锚点跳，分页模式翻一步）。
  Future<void> pageActionsHostStep({required bool forward});

  /// 菜单「跳到页」。
  Future<void> pageActionsHostShowPageJumpDialog();

  /// 菜单「改从左往右 / 从右往左」。
  Future<void> pageActionsHostToggleDirection();

  /// 菜单「缩放 + / −」。
  Future<void> pageActionsHostSetZoomPercent(int percent);
}

/// 漫画阅读页落点动作的唯一持有者。
class MangaPageActionsController {
  MangaPageActionsController({
    required MangaPageActionsHost host,
    required FushiDatabase database,
    required FushiShortcutRegistry registry,
    required AudioProductionHost audioProduction,
    required String bookKey,
  }) : _host = host,
       _database = database,
       _registry = registry,
       _audioProduction = audioProduction,
       _bookKey = bookKey;

  final MangaPageActionsHost _host;
  final FushiDatabase _database;
  final FushiShortcutRegistry _registry;
  final AudioProductionHost _audioProduction;
  final String _bookKey;

  /// 查词、右键和长按共享同一个原句解析与身份。OCR 缺失或命中越界时不提供收藏。
  MangaSentenceFavorite? favoriteAt(int? page, int? group, {String? sentence}) {
    final EpubBookRow? row = _host.pageActionsHostBookRow;
    final MokuroPayload? payload = _host.pageActionsHostPayload;
    if (_database.writeGate.isReadonly ||
        _host.pageActionsHostSwitchingChapter ||
        row == null ||
        payload == null ||
        page == null ||
        group == null ||
        page < 0 ||
        page >= payload.images.length) {
      return null;
    }
    final String? text =
        sentence ?? mangaSentenceGroupCopyText(payload.images[page], group);
    if (text == null || text.isEmpty) return null;
    final String? chapter = _host.pageActionsHostChapterKey;
    return MangaSentenceFavorite(
      text: text,
      bookKey: _bookKey,
      bookTitle: row.title,
      chapterKey: chapter,
      chapterName: chapter == null ? null : _host.pageActionsHostChapterName,
      page: page,
      group: group,
    );
  }

  /// 触屏长按页图（JS `onMangaPageLongPress`，payload 带被按住那页的 `data-page`）：
  /// 弹与小说正文 / 歌词插图同一个图片动作面板，作用于那一页而不是当前跨页。
  Future<void> onPageLongPress(String payloadJson) async {
    Object? decoded;
    try {
      decoded = jsonDecode(payloadJson);
    } on FormatException {
      return;
    }
    final MokuroPayload? payload = _host.pageActionsHostPayload;
    if (decoded is! Map || payload == null || !_host.pageActionsHostAlive) {
      return;
    }
    final BuildContext context = _host.pageActionsHostContext;
    // 与右键菜单同一口径：越界页号不得被页图解析夹到首 / 末页拿错图。
    final int? pageIndex = mangaHitPageIndex(decoded, payload.images.length);
    if (pageIndex == null) return;
    final _MangaOcrCopyTexts texts = _ocrCopyTextsAt(decoded);
    final MangaSentenceFavorite? favorite = favoriteAt(
      pageIndex,
      switch (decoded['group']) {
        final num n => n.toInt(),
        _ => null,
      },
      sentence: texts.sentence,
    );
    fushiLiftHaptic(context);
    final MangaLookupSentence? playFrom = _playFromTargetAt(decoded);
    final MangaLookupSentence? audioLine = await _audioLineTargetAt(decoded);
    if (!context.mounted) return;
    final File? file = await _host.pageActionsHostPageFileAt(pageIndex);
    if (!context.mounted) return;
    if (file == null || !await file.exists()) {
      FushiToast.show(
        msg: t.reader_image_file_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!context.mounted) return;
    final bool? saved = await favorite?.readStatus(_database);
    if (!context.mounted) return;
    final String? sentence = texts.sentence;
    final String? pageText = texts.page;
    await showImageActionsSheet(
      context,
      file: file,
      extraActions: <ImageSheetExtraAction>[
        // 触屏上「跳到这句播放」的入口（桌面另有中键，见 [onPointerSeek]）：
        // 与小说有声书长按选区操作条的「从本句播放」同名同义。
        if (playFrom != null)
          ImageSheetExtraAction(
            id: 'manga_play_from_sentence',
            icon: FushiIcons.playCircle,
            label: t.play_from_cue,
            run: () async {
              _host.pageActionsHostPlayFrom(playFrom);
            },
          ),
        if (sentence != null)
          ImageSheetExtraAction(
            id: 'manga_copy_text',
            icon: FushiIcons.copy,
            label: t.manga_ocr_copy_text,
            run: () => _copyOcrText(sentence),
          ),
        if (favorite != null && saved != null)
          ImageSheetExtraAction(
            id: 'manga_favorite_text',
            icon: FushiIcons.star,
            label: saved
                ? t.video_remote_control_unfavorite
                : t.widget_activity_favorite_sentence,
            run: () async {
              await favorite.apply(_database, save: !saved);
            },
          ),
        if (pageText != null)
          ImageSheetExtraAction(
            id: 'manga_copy_page_text',
            icon: FushiIcons.copy,
            label: t.manga_ocr_copy_page_text,
            run: () => _copyOcrText(pageText),
          ),
        if (audioLine != null)
          ImageSheetExtraAction(
            id: 'manga_edit_audio_line',
            icon: FushiIcons.voice,
            label: t.manga_audio_line_edit,
            run: () => _editAudioLine(audioLine),
          ),
      ],
    );
  }

  /// 长按 / 右键落点那句（命中文本块的句子分组）的 OCR 块；没点中文本块为 null。
  MangaLookupSentence? _hitSentenceAt(Map<dynamic, dynamic> hit) {
    final MokuroPayload? payload = _host.pageActionsHostPayload;
    final int? pageIndex = payload == null
        ? null
        : mangaHitPageIndex(hit, payload.images.length);
    final Object? group = hit['group'];
    if (payload == null || pageIndex == null || group is! num) return null;
    final List<int> blocks = mangaSentenceGroupBlockIndices(
      payload.images[pageIndex],
      group.toInt(),
    );
    return blocks.isEmpty ? null : (pageIndex: pageIndex, blocks: blocks);
  }

  /// 落点那句能「从此句播放」时返回它（右键菜单 / 长按面板据此列这一项）：点中了
  /// 气泡，且成品音频 / 现场朗读正在进行、接得上这句。
  MangaLookupSentence? _playFromTargetAt(Map<dynamic, dynamic> hit) {
    final MangaLookupSentence? target = _hitSentenceAt(hit);
    if (target == null || !_host.pageActionsHostCanPlayFrom(target)) {
      return null;
    }
    return target;
  }

  /// 页内 JS 的非左键、非右键按下（`onMangaPointerSeek`，payload 同右键菜单的落点
  /// `{page, group}`）：按键绑的是有声书的「跳到点击句」（默认中键，与小说阅读器、
  /// 歌词页同一个绑定 [isSeekToClickedSentenceButton]）就从点中那句播。
  ///
  /// 漫画页自己的鼠标绑定优先：同一个键在 manga / universal / global 阶梯上绑了别的
  /// 动作时（由 Flutter 侧 `MangaReaderInputController.handlePointerDown` 或鼠标桥
  /// 执行），这里让位，不让一次按下既翻页又跳句（[mangaSeekToClickedLineClaimsButton]）。
  void onPointerSeek(int button, String payloadJson) {
    if (!mangaSeekToClickedLineClaimsButton(_registry, button)) return;
    // 非左键按下已把 OS 键盘焦点交给原生 WebView（BUG-4718 同族），收回来。
    _host.pageActionsHostReclaimFocus();
    Object? decoded;
    try {
      decoded = jsonDecode(payloadJson);
    } on FormatException {
      return;
    }
    if (decoded is! Map || !_host.pageActionsHostAlive) return;
    final MangaLookupSentence? target = _hitSentenceAt(decoded);
    if (target == null) return;
    _host.pageActionsHostPlayFrom(target);
  }

  /// 落点那句在这卷有声漫画演出稿里时返回它（菜单 / 长按面板据此列「编辑这句配音」，
  /// 拍板 bnAC_eferQ）；没点中气泡、没有演出稿、旧版只读时为 null。
  Future<MangaLookupSentence?> _audioLineTargetAt(
    Map<dynamic, dynamic> hit,
  ) async {
    final MangaLookupSentence? target = _hitSentenceAt(hit);
    if (target == null || _database.writeGate.isReadonly) return null;
    final bool known = await mangaAudioHasLineAt(
      _audioProduction,
      bookKey: _bookKey,
      page: target.pageIndex,
      blocks: target.blocks,
    );
    return known ? target : null;
  }

  /// 就地改这一句配音（不离开阅读页）；改动影响读法且这句已生成过时只重生成这一句。
  Future<void> _editAudioLine(MangaLookupSentence target) =>
      editMangaAudioLineInPlace(
        _host.pageActionsHostContext,
        host: _audioProduction,
        bookKey: _bookKey,
        page: target.pageIndex,
        blocks: target.blocks,
      );

  /// 长按 / 右键落点的可复制 OCR 文本（反馈 hjUlprxxKI：把漫画 OCR / mokuro 文本
  /// 复制出去，例如贴进 AI 聊天问意思）。JS 只回传落点页号 `page` 与命中文本块的
  /// 句子分组号 `group`（overlay 的 `_ocrHitPayload`）；文本真值在 Dart 侧从该页
  /// OCR 块算（与查词 / 制卡 / 朗读同一次分组）：`sentence` 是点中那句的整句，
  /// `page` 是整页按阅读顺序一行一句。没有对应文字的项为 null，菜单 / 面板就不列它。
  _MangaOcrCopyTexts _ocrCopyTextsAt(Map<dynamic, dynamic> hit) {
    final MokuroPayload? payload = _host.pageActionsHostPayload;
    final int? pageIndex = payload == null
        ? null
        : mangaHitPageIndex(hit, payload.images.length);
    if (payload == null || pageIndex == null) {
      return (sentence: null, page: null);
    }
    final MokuroImage image = payload.images[pageIndex];
    final Object? rawGroup = hit['group'];
    return (
      sentence: rawGroup is num
          ? mangaSentenceGroupCopyText(image, rawGroup.toInt())
          : null,
      page: mangaPageCopyText(image, rightToLeft: _host.pageActionsHostRtl),
    );
  }

  Future<void> _copyOcrText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (_host.pageActionsHostAlive) FushiToast.show(msg: t.copied_to_clipboard);
  }

  /// 右键菜单的图片动作（保存 / 分享 / 复制）：与小说正文、插图册、缩放看图
  /// 同一份动作本体（image_actions_sheet.dart 的 [runImageAction]；保存 =
  /// 手机写系统相册、桌面另存为）。作用于右键落点那一页 [pageIndex]（与长按面板
  /// 同一口径），不是当前跨页的主页：双页跨页右键左页，复制出来的必须是左页
  /// （反馈 NfaXdQeLyD）。
  Future<void> _runPageImageAction(ImageAction action, int pageIndex) async {
    final File? file = await _host.pageActionsHostPageFileAt(pageIndex);
    if (file == null || !await file.exists()) {
      FushiToast.show(
        msg: t.reader_image_file_unavailable,
        severity: ToastSeverity.error,
      );
      return;
    }
    await runImageAction(action, file);
  }

  Future<void> _setPageAsCover(int pageIndex) async {
    final File? source = await _host.pageActionsHostPageFileAt(pageIndex);
    final EpubBookRow? row = _host.pageActionsHostBookRow;
    if (source == null || row == null || !await source.exists()) return;
    final String relative = p
        .relative(
          source.path,
          from: rootRegistry.tryResolveNullable(row.extractDir),
        )
        .replaceAll('\\', '/');
    await (_database.update(_database.epubBooks)
          ..where((t) => t.uid.equals(row.uid)))
        .write(EpubBooksCompanion(coverPath: Value<String?>(relative)));
    if (_host.pageActionsHostAlive) {
      FushiToast.show(msg: t.manga_page_set_cover);
    }
  }

  /// 页内右键（JS `onMangaContextMenu`，payload 是落点 `{x, y, page, group}`）。
  Future<void> showContextMenu(String payloadJson) async {
    Object? decoded;
    try {
      decoded = jsonDecode(payloadJson);
    } on FormatException {
      return;
    }
    if (decoded is! Map || !_host.pageActionsHostAlive) return;
    final BuildContext context = _host.pageActionsHostContext;
    // 图片项（复制 / 分享 / 保存 / 设为封面）绑右键落点那一页；没落在页上就不列，
    // 不回落当前页（跨页时当前页只是两页之一）。
    final int? hitPage = mangaHitPageIndex(
      decoded,
      _host.pageActionsHostPayload?.images.length ?? 0,
    );
    final double x = (decoded['x'] as num?)?.toDouble() ?? 0;
    // JS clientY 是 WebView 视口坐标；固定态顶栏让位时 WebView 顶部不在屏幕 0。
    final double y =
        ((decoded['y'] as num?)?.toDouble() ?? 0) +
        _host.pageActionsHostWebViewTopInset;
    // BUG-1438（与 BUG-129/261/381/781 同族）：JS 报的 clientX/clientY 是**窗口坐标**
    // （漫画页整棵子树被 FushiAppUiScaleNeutralizer 中和回净缩放=1，WebView 铺满真实
    // 视口）。菜单路由在全局 FushiAppUiScale 的缩放画布里，窗口坐标→Overlay 本地坐标
    // 的换算（含贴边翻转用的边界）由 [showFushiContextMenu] 在路由自己的 Overlay 上
    // 沿真实渲染变换链做，这里只给窗口坐标。
    final Offset globalPosition = Offset(x, y);
    final _MangaOcrCopyTexts ocrTexts = _ocrCopyTextsAt(decoded);
    final MangaSentenceFavorite? favorite = favoriteAt(
      hitPage,
      switch (decoded['group']) {
        final num n => n.toInt(),
        _ => null,
      },
      sentence: switch (decoded['selectedText']) {
        final String text
            when ocrTexts.sentence != null && text.trim().isNotEmpty =>
          text.trim(),
        _ => ocrTexts.sentence,
      },
    );
    final bool? saved = await favorite?.readStatus(_database);
    if (!context.mounted) return;
    final MangaLookupSentence? playFrom = _playFromTargetAt(decoded);
    final MangaLookupSentence? audioLine = await _audioLineTargetAt(decoded);
    if (!context.mounted) return;
    final bool rtl = _host.pageActionsHostRtl;
    final int zoomPercent = _host.pageActionsHostZoomPercent;
    final _MangaContextAction? action =
        await showFushiContextMenu<_MangaContextAction>(
          context: context,
          globalPosition: globalPosition,
          items: <PopupMenuEntry<_MangaContextAction>>[
            // 有声漫画 / 朗读进行中右键点在气泡上：从这句播（反馈 RCsvzByem-，与小说
            // 有声书的「从本句播放」同名同义）。
            if (playFrom != null)
              FushiPopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.playFromSentence,
                icon: FushiIcons.play,
                label: t.play_from_cue,
              ),
            // 右键点在 OCR 文本块上才有「复制文字」；本页有 OCR 文字就有「复制本页
            // 文字」（反馈 hjUlprxxKI）。
            if (ocrTexts.sentence != null)
              FushiPopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.copyText,
                icon: FushiIcons.copy,
                label: t.manga_ocr_copy_text,
              ),
            if (favorite != null && saved != null)
              FushiPopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.favoriteText,
                icon: FushiIcons.star,
                label: saved
                    ? t.video_remote_control_unfavorite
                    : t.widget_activity_favorite_sentence,
              ),
            if (ocrTexts.page != null)
              FushiPopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.copyPageText,
                icon: FushiIcons.copyAll,
                label: t.manga_ocr_copy_page_text,
              ),
            // 右键点在已进演出稿的气泡上：就地改这句配音（拍板 bnAC_eferQ）。
            if (audioLine != null)
              FushiPopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.editAudioLine,
                icon: FushiIcons.mic,
                label: t.manga_audio_line_edit,
              ),
            if (playFrom != null ||
                ocrTexts.sentence != null ||
                ocrTexts.page != null ||
                audioLine != null)
              const PopupMenuDivider(),
            FushiPopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.previous,
              icon: FushiIcons.chevronLeft,
              label: t.manga_previous_page,
            ),
            FushiPopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.next,
              icon: FushiIcons.chevronRight,
              label: t.manga_next_page,
            ),
            FushiPopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.jump,
              icon: FushiIcons.findInPage,
              label: t.manga_jump_to_page,
            ),
            FushiPopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.direction,
              icon: FushiIcons.swap,
              label: rtl ? t.manga_direction_ltr : t.manga_direction_rtl,
            ),
            FushiPopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.zoomIn,
              enabled: zoomPercent < kMangaZoomMaxPercent,
              icon: FushiIcons.zoomIn,
              label: '${t.manga_zoom} + ($zoomPercent%)',
            ),
            FushiPopupMenuItem<_MangaContextAction>(
              value: _MangaContextAction.zoomOut,
              enabled: zoomPercent > kMangaZoomMinPercent,
              icon: FushiIcons.zoomOut,
              label: '${t.manga_zoom} − ($zoomPercent%)',
            ),
            // 图片动作按平台列（与长按图片面板同一判据 [imageActionsFor]）。
            if (hitPage != null) ...<PopupMenuEntry<_MangaContextAction>>[
              for (final ImageAction imageAction in imageActionsFor(
                defaultTargetPlatformForImageSave(),
              ))
                FushiPopupMenuItem<_MangaContextAction>(
                  value: _MangaContextAction.forImageAction(imageAction),
                  icon: imageActionIcon(imageAction),
                  label: imageActionLabel(imageAction),
                ),
              FushiPopupMenuItem<_MangaContextAction>(
                value: _MangaContextAction.setCover,
                icon: FushiIcons.portraitImage,
                label: t.manga_page_set_cover,
              ),
            ],
          ],
        );
    if (!_host.pageActionsHostAlive || action == null) return;
    switch (action) {
      case _MangaContextAction.playFromSentence:
        if (playFrom != null) _host.pageActionsHostPlayFrom(playFrom);
        return;
      case _MangaContextAction.copyText:
        final String? sentence = ocrTexts.sentence;
        if (sentence != null) await _copyOcrText(sentence);
        return;
      case _MangaContextAction.favoriteText:
        if (favorite != null && saved != null) {
          await favorite.apply(_database, save: !saved);
        }
        return;
      case _MangaContextAction.copyPageText:
        final String? pageText = ocrTexts.page;
        if (pageText != null) await _copyOcrText(pageText);
        return;
      case _MangaContextAction.editAudioLine:
        if (audioLine != null) await _editAudioLine(audioLine);
        return;
      case _MangaContextAction.previous:
        await _host.pageActionsHostStep(forward: false);
        return;
      case _MangaContextAction.next:
        await _host.pageActionsHostStep(forward: true);
        return;
      case _MangaContextAction.jump:
        await _host.pageActionsHostShowPageJumpDialog();
        return;
      case _MangaContextAction.direction:
        await _host.pageActionsHostToggleDirection();
        return;
      case _MangaContextAction.zoomIn:
        await _host.pageActionsHostSetZoomPercent(
          _host.pageActionsHostZoomPercent + 10,
        );
        return;
      case _MangaContextAction.zoomOut:
        await _host.pageActionsHostSetZoomPercent(
          _host.pageActionsHostZoomPercent - 10,
        );
        return;
      case _MangaContextAction.copyImage:
      case _MangaContextAction.shareImage:
      case _MangaContextAction.saveImage:
        if (hitPage != null) {
          await _runPageImageAction(action.imageAction!, hitPage);
        }
        return;
      case _MangaContextAction.setCover:
        if (hitPage != null) await _setPageAsCover(hitPage);
        return;
    }
  }
}
