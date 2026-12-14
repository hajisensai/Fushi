import 'dart:async';

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/floating_ball/floating_ball_config.dart';
import 'package:fushi/src/floating_ball/floating_ball_scene.dart';
import 'package:fushi/src/media/manga/reader/page/manga_chapter_loader.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_input_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_navigator.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_ocr_controller.dart';
import 'package:fushi/src/media/manga/reader/page/manga_reader_settings_controller.dart';
import 'package:fushi/src/reader/reader_desktop_chrome.dart'
    show ReaderHeaderAction;
import 'package:material_ui/material_ui.dart';

/// 全局悬浮球（docs/specs/2026-09-28-floating-ball.md）的漫画场景按钮：上 / 下
/// 一页、识别框开关、整卷 OCR（手动 / 重跑，与顶栏同条件）、章节目录（仅书架在线
/// 条目）。翻页走与键盘 / 手柄同一个 [MangaReaderInputController.execute]；其余与顶栏
/// 同名按钮同一执行体。正文没就绪时不给按钮（[actionsEnabled] 与顶栏动作组同一判据）。
///
/// 键是 `kMangaFloatingBallButtons` 里的 id；显示哪几颗由 设置 → 悬浮球 → 漫画
/// 决定。应用内悬浮球关闭时宿主不渲染，这里无条件挂载也无副作用。
///
/// 与设计系统无关：只登记场景动作，真正的按钮由全局悬浮球宿主按当前设计系统画。
class MangaFloatingBallSceneView extends StatelessWidget {
  const MangaFloatingBallSceneView({
    required this.actionsEnabled,
    required this.itemId,
    required this.itemTitle,
    required this.input,
    required this.navigator,
    required this.settings,
    required this.ocr,
    required this.loader,
    super.key,
  });

  /// 正文就绪、可以给动作（与顶栏动作组同一判据）。
  final bool actionsEnabled;

  /// 悬浮球「AI」上下文里的条目身份（持久书行 uid，没有时退回书键）；AI 取上下文时现读。
  final String Function() itemId;

  /// 悬浮球「AI」上下文里的条目标题（书行 raw 标题）；AI 取上下文时现读。
  final String? Function() itemTitle;

  final MangaReaderInputController input;
  final MangaReaderNavigator navigator;
  final MangaReaderSettingsController settings;
  final MangaReaderOcrController ocr;
  final MangaChapterLoader loader;

  /// 悬浮球「AI」取的当前页面上下文（漫画页）。
  Map<String, Object?> _aiContext() {
    final int total = navigator.spreads.length;
    return <String, Object?>{
      'itemKind': 'manga',
      'itemId': itemId(),
      'itemTitle': itemTitle(),
      'position': total > 0
          ? 'page ${navigator.currentPage + 1} · spread ${navigator.currentSpread + 1}/$total'
          : 'page ${navigator.currentPage + 1}',
    };
  }

  @override
  Widget build(BuildContext context) {
    if (!actionsEnabled) {
      return FloatingBallScene(
        scope: FloatingBallScope.manga,
        aiContext: _aiContext,
        actions: const <String, ReaderHeaderAction>{},
      );
    }
    // 图标跟文字走（上一页 ‹ / 下一页 ›），不按右→左翻页镜像：球是一列竖排的
    // 「图标 + 文字」，与页面左右没有空间对应，镜像后成了「上一页 ›」，用户
    // 当成画反了（BUG-3365 截图）。
    return FloatingBallScene(
      scope: FloatingBallScope.manga,
      aiContext: _aiContext,
      actions: <String, ReaderHeaderAction>{
        'previous': ReaderHeaderAction(
          key: const ValueKey<String>('manga_floating_ball_previous'),
          icon: Icons.chevron_left,
          label: t.shortcut_action_manga_page_backward,
          onPressed: () => input.execute(
            MangaReaderInputAction.previous,
            source: MangaReaderInputSource.floatingBall,
          ),
        ),
        'next': ReaderHeaderAction(
          key: const ValueKey<String>('manga_floating_ball_next'),
          icon: Icons.chevron_right,
          label: t.shortcut_action_manga_page_forward,
          onPressed: () => input.execute(
            MangaReaderInputAction.next,
            source: MangaReaderInputSource.floatingBall,
          ),
        ),
        'ocr_boxes': ReaderHeaderAction(
          key: const ValueKey<String>('manga_floating_ball_ocr_boxes'),
          icon: settings.showOcrBoxes
              ? Icons.highlight_alt
              : Icons.highlight_alt_outlined,
          label: t.manga_ocr_boxes_toggle,
          onPressed: () => unawaited(settings.toggleOcrBoxes()),
        ),
        if (ocr.showManualVolumeAction)
          'ocr_volume': ReaderHeaderAction(
            key: const ValueKey<String>('manga_floating_ball_ocr_volume'),
            icon: Icons.document_scanner_outlined,
            label: t.manga_reader_ocr_volume,
            onPressed: () =>
                unawaited(ocr.maybeStartVolume(userInitiated: true)),
          ),
        if (ocr.showRerunVolumeAction)
          'ocr_rerun': ReaderHeaderAction(
            key: const ValueKey<String>('manga_floating_ball_ocr_rerun'),
            icon: Icons.document_scanner_outlined,
            label: t.manga_reader_ocr_rerun,
            onPressed: () => unawaited(ocr.rerunVolume()),
          ),
        if (loader.shelfEntry != null)
          'chapters': ReaderHeaderAction(
            key: const ValueKey<String>('manga_floating_ball_chapters'),
            icon: Icons.list_alt_outlined,
            label: t.manga_series_chapters_action,
            onPressed: navigator.switchingChapter
                ? null
                : () => unawaited(navigator.showChapterPicker()),
          ),
      },
    );
  }
}
