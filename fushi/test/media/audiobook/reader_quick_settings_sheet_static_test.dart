import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/utils/components/settings_shared.dart'
    show kSettingsRowTitleMaxLines;

import '../../helpers/dart_decl_ast.dart';
import '../../helpers/source_guard.dart';
import '../../pages/reader_fushi_page_source_corpus.dart';

void main() {
  test('reader quick settings owns the in-book settings hierarchy', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();

    expect(source, contains('class ReaderQuickSettingsSheet'));
    expect(source, contains("page: 'layout'"));
    expect(source, contains("page: 'behavior'"));
    expect(source, contains("page: 'location'"));
    // TODO-802：「外观」分类整组删除，不再有 appearance 导航项 / 子页分支。
    expect(source, isNot(contains("page: 'appearance'")));
    expect(source, isNot(contains("case 'appearance':")));
    expect(source, contains("page: 'audiobook'"));
    expect(source, isNot(contains('class AudiobookSettingsSheet')));
  });

  test('reader quick settings home has no appearance nav row; appearance group '
      'dropped (TODO-802)', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();
    final String mainSource = _between(
      source,
      '  Widget _buildMainPage(BuildContext context, ThemeData theme)',
      '  Widget _buildSubPage(BuildContext context, ThemeData theme)',
    );

    // 手机/窄窗折叠：主页只剩「阅读进度 + 分类导航行 + 动作行」。
    expect(mainSource, isNot(contains('_buildAppearanceInline')));
    expect(mainSource, contains('_buildProgressSection(theme)'));
    expect(
      mainSource,
      contains('AdaptiveSettingsSection(children: navigationRows)'),
    );
    // TODO-802：外观分类整组删除，主页不再有「外观」导航行。
    expect(mainSource, isNot(contains("page: 'appearance'")));
    // 导航置首：location 行排在 navigationRows 第一位（在 layout 之前）。
    final int locIdx = mainSource.indexOf("page: 'location'");
    final int layoutIdx = mainSource.indexOf("page: 'layout'");
    expect(locIdx, isNonNegative);
    expect(layoutIdx, isNonNegative);
    expect(locIdx, lessThan(layoutIdx), reason: '导航（location）必须是窄窗主页第一个分类行');

    // 内联外观方法已删，不应再存在。
    expect(source, isNot(contains('Widget _buildAppearanceInline(')));
    expect(source, isNot(contains('Widget _buildQuickControlsSection(')));

    // TODO-802：外观卡 + 其行集合 helper 整个删除（外观详情、外观行集合都不再存在）。
    expect(
      source,
      isNot(contains('_appearanceCardChildren')),
      reason: 'TODO-802：外观行集合 helper 已删',
    );
    expect(
      source,
      isNot(contains('Widget _buildAppearanceDetail()')),
      reason: 'TODO-802：外观详情子页已删',
    );
    expect(
      source,
      isNot(contains('ReaderGroup.appearance')),
      reason: 'TODO-802：ReaderGroup.appearance 枚举值已删，不应再被引用',
    );
    expect(source, isNot(contains('Widget _buildThemeSelector()')));
  });

  test('layout sub-page hosts theme selector + book-CSS row; lyrics mode keeps '
      'them reachable (TODO-802/774/801)', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();

    // TODO-802/774：主题选择器从已删的「外观」组并入「布局与显示」子页顶部；
    // TODO-801：CSS 行也在 layout 子页（仅 extractDir 可用时）。
    final String layoutDetailSource = _between(
      source,
      '  Widget _buildLayoutDetail()',
      '  Widget _buildLocationSection(ThemeData theme)',
    );
    expect(
      layoutDetailSource,
      contains('_buildThemeSelectorSection()'),
      reason: 'TODO-802：主题选择器并入 layout 子页（外观组已删）',
    );
    // layout schema 行可能先赋给局部变量再放进 children，按空白无关的代码形态
    // 匹配调用，并要求它真的进了渲染树（直接内联或经局部变量）。
    final String compactLayoutDetail = compactCode(layoutDetailSource);
    final RegExpMatch? layoutContentCall = RegExp(
      r'(?:final(?:Widget)?(\w+)=)?_buildReaderGroupContent\(ReaderGroup\.layout,',
    ).firstMatch(compactLayoutDetail);
    expect(
      layoutContentCall,
      isNotNull,
      reason: 'layout 子页详情渲染 layout schema 行',
    );
    final String? layoutContentLocal = layoutContentCall!.group(1);
    if (layoutContentLocal != null) {
      expect(
        compactLayoutDetail,
        contains('children:<Widget>['),
        reason: 'layout 子页详情以 Column children 组装各 section',
      );
      final String childrenTail = compactLayoutDetail.substring(
        compactLayoutDetail.indexOf('children:<Widget>['),
      );
      expect(
        RegExp(
          '[\\[,]${RegExp.escape(layoutContentLocal)},',
        ).hasMatch(childrenTail),
        isTrue,
        reason: 'layout schema 行赋给局部变量后必须放进 children 渲染',
      );
    }
    expect(
      layoutDetailSource,
      contains('_buildBookCssEditorSection()'),
      reason: 'TODO-801/BUG-573：编辑书籍 CSS 行经等宽 section 随 layout 子页详情渲染',
    );
    expect(
      layoutDetailSource,
      contains('widget.extractDir != null'),
      reason: 'extractDir 不可用时不渲染 CSS 行（保留显示条件）',
    );

    // 主题选择器卡用主题专用 context（换肤后还 _syncThemeSelection）。
    final String themeSectionSource = _between(
      source,
      '  Widget _buildThemeSelectorSection(',
      '  Widget _buildBookCssEditorRow()',
    );
    expect(
      themeSectionSource,
      contains('buildThemeSelector(_themeSettingsContext())'),
    );

    // CSS 编辑入口行本身仍保留打开 BookCssEditorPage + 返回后整章重排的逻辑。
    final String cssRowSource = _between(
      source,
      '  Widget _buildBookCssEditorRow()',
      '  Widget _buildLayoutDetail()',
    );
    expect(cssRowSource, contains('book_css_editor_edit_css'));
    expect(
      cssRowSource,
      contains('BookCssEditorPage(extractDir: widget.extractDir!'),
    );
    expect(cssRowSource, contains('_reloadLayoutLive()'));

    // 'layout' 子页分支调用 _buildLayoutDetail（非直接 _buildReaderGroupContent）。
    expect(
      source,
      contains(': _buildLayoutDetail()'),
      reason: 'layout 子页（非歌词模式）经 _buildLayoutDetail 渲染',
    );

    // TODO-802 可达性：歌词模式布局子页也露出主题选择器 + CSS 行，否则删外观组后
    // 歌词模式将完全够不到主题/CSS。
    final String lyricsSource = _between(
      source,
      '  Widget _buildLyricsDisplaySection()',
      '  Widget _buildLyricsMarginSection()',
    );
    expect(
      lyricsSource,
      contains('_buildThemeSelectorSection()'),
      reason: 'TODO-802：歌词模式必须能达到主题选择器',
    );
    expect(
      lyricsSource,
      contains('_buildBookCssEditorSection()'),
      reason: 'TODO-802/BUG-573：歌词模式（extractDir 可用时）经等宽 section 达到编辑书籍 CSS',
    );
    expect(lyricsSource, contains('widget.extractDir != null'));
  });

  test('reader quick settings sheet uses shared MD3 sheet chrome', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();

    // sheet 外壳骨架已抽到共享 FushiMasterDetailSettingsSheet（TODO-583）：阅读器
    // 经它进入 PopScope + FushiModalSheetFrame + master-detail；frame / maxHeightFactor
    // 的断言下沉到 master_detail_settings_sheet_test。这里只锁阅读器仍走共享外壳，
    // 且没退回旧的 SafeArea / 2px 拖拽手柄 bespoke chrome。
    expect(source, contains('FushiMasterDetailSettingsSheet('));
    expect(source, isNot(contains('child: SafeArea(')));
    expect(source, isNot(contains('BorderRadius.circular(2)')));
  });

  test('reader quick settings action buttons use shared MD3 icon controls', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();
    // 返回页头已抽到共享 FushiSettingsSubPageHeader（TODO-583）：从共享文件读它。
    final String sharedSheetSource = File(
      'lib/src/settings/master_detail_settings_sheet.dart',
    ).readAsStringSync();
    final String headerSource = _between(
      sharedSheetSource,
      'class FushiSettingsSubPageHeader',
      'class FushiMasterDetailSettingsSheet',
    );
    // 音画同步连发键 2026-11 抽到共享步进器（快捷设置与歌词模式同步面板共用，
    // 反馈 G5xYgLcp4p）：从步进器文件读它。
    final String stepperSource = File(
      'lib/src/media/audiobook/audiobook_av_sync_stepper.dart',
    ).readAsStringSync();
    final String favoriteActionSource = _between(
      source,
      'class _InBookIconButton',
      'class AudiobookVolumeRow',
    );
    final String repeatActionSource = _between(
      stepperSource,
      'class AudiobookRepeatIconButton',
      stepperSource.length,
    );

    expect(source, contains('FushiIconButton('));
    expect(source, contains('class _InBookIconButton'));
    expect(source, contains('AudiobookAvSyncStepper('));
    expect(stepperSource, contains('class AudiobookRepeatIconButton'));
    expect(repeatActionSource, contains('FushiIconButton('));
    for (final String actionSource in <String>[
      headerSource,
      favoriteActionSource,
      repeatActionSource,
    ]) {
      final String normalized = _withoutSharedIconButton(actionSource);
      expect(normalized, isNot(contains('return IconButton(')));
      expect(normalized, isNot(contains('child: IconButton(')));
      expect(
        actionSource,
        isNot(contains('visualDensity: VisualDensity.compact')),
      );
    }
    expect(
      favoriteActionSource,
      isNot(contains('constraints: const BoxConstraints(minWidth: 32')),
    );

    final String inBookSource = _between(
      source,
      '  Widget _buildSearchSection(ThemeData theme)',
      'class _InBookTocRow',
    );
    expect(inBookSource, contains('FushiIconButton('));
    expect(inBookSource, isNot(contains('FilledButton.tonal(')));
    expect(inBookSource, isNot(contains('VisualDensity.compact')));
  });

  test(
    'audiobook play bar restores the MD3 filled-tonal play frame (TODO-297)',
    () {
      // 代际守卫翻转：48a8d2044 曾把播放条全部按钮换成扁平的 FushiIconButton，
      // TODO-297 把主操作（播放/暂停）还原成原生 [IconButton.filledTonal]（MD3 圆框
      // + state-layer + ripple），其余键（上一句/下一句/follow/设置）还原成无框原生
      // [IconButton]。锁住「图标 + 圆框 md3」旧观感不再回退到扁平自定义按钮。
      final String source = File(
        'lib/src/media/audiobook/audiobook_play_bar.dart',
      ).readAsStringSync();

      // 播放/暂停键是 filled-tonal 圆框。经设计系统分派包装：MD3 下渲染的
      // 正是原生 IconButton.filledTonal，玻璃设计系统下换成玻璃圆钮。
      expect(source, contains('FushiIconButtonControl.filledTonal('));
      // 不再用扁平的共享 FushiIconButton 渲染播放条按钮。
      expect(source, isNot(contains('FushiIconButton(')));
    },
  );

  test('reader quick settings sheet uses MD3 spacing tokens', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();

    expect(source, contains('FushiDesignTokens.of(context)'));
    expect(source, isNot(contains('const SizedBox(height: 12)')));
    expect(source, isNot(contains('const SizedBox(height: 8)')));
    expect(source, isNot(contains('const SizedBox(width: 8)')));
    expect(
      source,
      isNot(contains('padding: const EdgeInsets.only(bottom: 8)')),
    );
    expect(
      source,
      isNot(contains('contentPadding: const EdgeInsets.symmetric(')),
    );
    expect(
      source,
      isNot(contains('padding: const EdgeInsets.symmetric(horizontal: 12')),
    );
    expect(
      source,
      isNot(contains('padding: const EdgeInsets.symmetric(vertical: 12')),
    );
    expect(source, isNot(contains('spacing: 6')));
    expect(source, isNot(contains('runSpacing: 6')));
    expect(source, isNot(contains('const SizedBox(height: 4)')));
    expect(source, isNot(contains('const SizedBox(width: 4)')));
    expect(source, isNot(contains('const SizedBox(width: 6)')));
    expect(source, isNot(contains('const SizedBox(width: 10)')));
    expect(source, isNot(contains('const SizedBox(height: 2)')));
    expect(source, isNot(contains('top: 12,')));
    expect(source, isNot(contains('bottom: 4,')));
    expect(source, isNot(contains('start: (cupertino ? 16 : 12)')));
  });

  test('reader quick settings section headings use shared settings chrome', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();

    expect(source, contains('SettingsSectionHeader('));
    expect(source, isNot(contains('style: theme.textTheme.titleMedium')));
  });

  test(
    'in-book settings header uses theme typography without hardcoded size',
    () {
      // 返回页头已抽到共享 FushiSettingsSubPageHeader（TODO-583）：扫共享文件。
      final String source = File(
        'lib/src/settings/master_detail_settings_sheet.dart',
      ).readAsStringSync();
      final String headerSource = source.substring(
        source.indexOf('class FushiSettingsSubPageHeader'),
        source.indexOf('class FushiMasterDetailSettingsSheet'),
      );

      expect(headerSource, contains('Theme.of(context).textTheme.titleMedium'));
      expect(headerSource, isNot(contains('fontSize: 17')));
    },
  );

  test('reader action row flexes so labels never overflow (BUG-028)', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();
    final String actionRowSource = _between(
      source,
      '  Widget _buildActionRow(BuildContext context)',
      '  Widget _actionBtn(',
    );

    // 根因：spaceAround 只分配正余白，子项固有宽度（标签+固定内边距）超出可用
    // 宽度时照样溢出。修复改为每个按钮 Expanded 均分槽位，且不再用 spaceAround。
    expect(
      actionRowSource,
      contains('Expanded('),
      reason: '动作按钮必须包进 Expanded 才能在任意标签宽度下均分、不溢出',
    );
    expect(
      actionRowSource,
      isNot(contains('MainAxisAlignment.spaceAround')),
      reason: 'spaceAround 不缩子项，是 3.3px 右溢出的根因',
    );

    // 标签在槽位内也要安全降级：短 CJK 标签可换成两行完整显示，
    // 极端长标签仍用 ellipsis 兜底，避免把 Column 无限撑高。
    final String lyricsActionSource = _between(
      source,
      'label: widget.lyricsMode ? t.book_mode : t.lyrics_mode',
      'label: t.action_exit',
    );
    expect(lyricsActionSource, contains('widget.onToggleLyricsMode!()'));

    final String actionBtnSource = _between(
      source,
      '  Widget _actionBtn(',
      'class _InBookTocRow',
    );
    expect(actionBtnSource, contains('overflow: TextOverflow.ellipsis'));
    expect(actionBtnSource, contains('maxLines: 2'));
  });

  test('reader exit waits until the quick-settings overlay is dismissed '
      '(BUG-481)', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();
    final String exitActionSource = _between(
      source,
      'label: t.action_exit',
      '  Widget _actionBtn(',
    );

    expect(
      exitActionSource,
      contains('if (_exitScheduled)'),
      reason: '退出动作必须幂等，避免重复焦点/键盘激活调度多次退出',
    );
    expect(
      exitActionSource,
      contains('_exitScheduled = true;'),
      reason: '第一次退出点击后要立即锁住，不能等下一帧才防重复',
    );
    expect(
      exitActionSource,
      contains('final VoidCallback exitReader'),
      reason: '退出回调要先捕获，避免下一帧读取已卸载 sheet 的 widget 状态',
    );
    expect(
      exitActionSource,
      contains('Navigator.of(context).pop();'),
      reason: '先关闭快捷设置 overlay',
    );
    expect(
      exitActionSource,
      contains('WidgetsBinding.instance.addPostFrameCallback'),
      reason:
          '阅读器退出会 dispose 有声书 session 并同步 notify，必须等 overlay '
          '本帧布局/激活结束后再触发',
    );
    expect(
      exitActionSource,
      contains('exitReader();'),
      reason: '下一帧触发调用方退出阅读器',
    );

    final int popIndex = exitActionSource.indexOf(
      'Navigator.of(context).pop()',
    );
    final int postFrameIndex = exitActionSource.indexOf(
      'WidgetsBinding.instance.addPostFrameCallback',
    );
    final int exitIndex = exitActionSource.indexOf('exitReader();');
    expect(popIndex, isNonNegative);
    expect(
      postFrameIndex,
      greaterThan(popIndex),
      reason: '不能在关闭 overlay 前调度退出',
    );
    expect(
      exitIndex,
      greaterThan(postFrameIndex),
      reason: 'onExitReader 不能和 Navigator.pop 同一布局帧同步执行',
    );
    expect(
      exitActionSource,
      isNot(contains('widget.onExitReader();')),
      reason: '直接同步退出会复现 _RenderLayoutBuilder performLayout 期间被修改',
    );
  });

  test('reader page opens the reader quick settings sheet', () {
    final String readerSource = readReaderPageSource();
    final String playBarSource = File(
      'lib/src/media/audiobook/audiobook_play_bar.dart',
    ).readAsStringSync();

    expect(readerSource, contains('ReaderQuickSettingsSheet'));
    expect(readerSource, isNot(contains('AudiobookSettingsSheet(')));
    expect(playBarSource, isNot(contains('class AudiobookSettingsSheet')));
  });

  test(
    'reading progress section shows book title and current chapter name',
    () {
      final String source = File(
        'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
      ).readAsStringSync();

      // sheet 暴露 chapterLabel 入参，承载阅读器页面反查出的当前章节名。
      expect(source, contains('final String? chapterLabel;'));

      final String progressSource = _between(
        source,
        '  Widget _buildProgressSection(ThemeData theme)',
        '  Widget _buildAudioProgressLine(',
      );
      // 阅读进度区块在数字进度行之上额外渲染书名（epubBook.title）与章节名。
      expect(progressSource, contains('widget.epubBook?.title'));
      expect(progressSource, contains('widget.chapterLabel'));
      // 书名/章节名为空时不渲染空行。
      expect(progressSource, contains('hasTitle'));
      expect(progressSource, contains('hasChapter'));

      // 阅读器页面把当前章节名喂给 sheet。
      final String readerSource = readReaderPageSource();
      expect(readerSource, contains('chapterLabel: _currentChapterLabel()'));
    },
  );

  test('all platforms share side sheets, audiobook panel included', () {
    final String source = readReaderPageSource();
    final String route = _between(
      source,
      '  Future<void> _showAppearanceSheet(',
      '  Widget _buildQuickSettingsSheet(',
    );
    // 2026-09-27：手机的有声书面板也走右侧侧栏，不再有底部抽屉分支。
    expect(route, isNot(contains('readerAudiobookUsesSideSheet(')));
    expect(route, contains('showReaderSideSheet<void>('));
    // 2026-10 整合：四类侧板同一外壳、同一停靠边，开着时原地切换。
    expect(route, contains('switcher: _readerPanelSwitcher('));
    expect(route, contains('ReaderSideSheetSide.right'));
    expect(route, isNot(contains('ReaderQuickSettingsPresentation.sheet')));
    expect(route, isNot(contains('FushiDialogFrame(')));
    expect(route, isNot(contains('adaptiveModalSheet<void>')));
  });

  test('reader quick settings no longer has a master-detail wide layout', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();
    final String chrome = File(
      'lib/src/pages/implementations/reader_fushi/chrome.part.dart',
    ).readAsStringSync();

    // 桌面端与平板宽窗在到达本面板之前就被路由到左右抽屉；面板内的宽窗左右
    // master-detail（左父菜单 + 右详情）已删除，共享外壳的 wideBuilder 只兜底铺窄窗内容。
    expect(chrome, contains('showReaderSideSheet<void>('));
    expect(source, contains('FushiMasterDetailSettingsSheet('));
    expect(source, contains('wideBuilder:'));
    expect(source, isNot(contains('MaterialSupportingPaneLayout(')));
    expect(source, isNot(contains('Widget _buildWidePane(')));
    expect(source, isNot(contains('Widget _buildWidePrimary(')));
    expect(source, isNot(contains('SupportingPaneSide.start')));
    // 2026-10 侧板重设计：设置侧板的分页改由 reader_settings_ia.dart 的
    // readerSettingsTabs 按任务分组给出，宽窗分类表（_wideCategories）已删。
    expect(source, contains('readerSettingsTabs('));
    expect(source, isNot(contains("id: 'appearance'")));

    // 窄窗（手机 bottom sheet）保留原 push：主页 / 子页。
    expect(source, contains('? _buildSubPage(context, theme)'));
    expect(source, contains(': _buildMainPage(context, theme)'));
    expect(source, contains('subPageActive: _subPage != null'));
    expect(source, contains('onPopToParent:'));
    // 旧的「post-frame 测左父菜单内容溢出回退」不得复活。
    expect(source, isNot(contains('_supportingOverflowsWide')));
    expect(source, isNot(contains('_supportingScrollController')));
    expect(source, isNot(contains('_wideProbeHeight')));
  });

  test('narrow nav rows keep the nav-first category order (TODO-725)', () {
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();

    // 窄窗主页 navigationRows 的分类顺序（按 page: 出现顺序）。
    final String mainSource = _between(
      source,
      '  Widget _buildMainPage(BuildContext context, ThemeData theme)',
      '  Widget _buildSubPage(BuildContext context, ThemeData theme)',
    );
    final List<String> narrowOrder = RegExp(
      r"page: '([a-z]+)'",
    ).allMatches(mainSource).map((Match m) => m.group(1)!).toList();

    // TODO-802：「外观」分类已删，顺序里不再含 appearance。
    const List<String> expected = <String>[
      'location',
      'layout',
      'behavior',
      'lookup',
      'audiobook',
    ];
    expect(narrowOrder, expected, reason: '窄窗主页分类顺序必须导航置首：$narrowOrder');
    expect(narrowOrder.first, 'location');
  });

  test('in-book TOC row passes titleMaxLines > 2 so long chapter names wrap '
      '(TODO-1055, BUG-488)', () {
    // 回归守卫：手机端目录（TOC）里长章节名曾被 AdaptiveSettingsRow 的默认 2 行
    // clamp（kSettingsRowTitleMaxLines）截断。修复给 _InBookTocRow 的
    // AdaptiveSettingsRow 传 titleMaxLines: 4 让章节名换行显示完整。
    //
    // settings_row_title_max_lines_test 直接 pump AdaptiveSettingsRow 证明该参数
    // 有效，但那测不到 _InBookTocRow 是否真的把它传下去——若有人误删 TOC 行的
    // titleMaxLines，那份 widget 测仍会绿。这里补一条源码守卫，锁住 TOC 行确实
    // 传了一个 > 2 的 titleMaxLines（仍为有限值，避免病态长标题撑爆行）。
    final String source = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();
    final int tocIndex = source.indexOf('class _InBookTocRow');
    expect(tocIndex, isNonNegative, reason: 'Missing _InBookTocRow class');
    final int nextClassIndex = source.indexOf('class ', tocIndex + 1);
    final String tocSource = nextClassIndex >= 0
        ? source.substring(tocIndex, nextClassIndex)
        : source.substring(tocIndex);

    // 2026-10 导航重做：TOC 行委托给 ReaderTocRow（reader_navigation_widgets.dart）
    // 渲染章节名，行数上限是它的 titleMaxLines 常量。
    expect(
      tocSource,
      contains('ReaderTocRow('),
      reason: 'TOC 章节行应委托 ReaderTocRow 渲染标题',
    );
    // 按语法树取 ReaderTocRow.titleMaxLines 的初值；没声明时 initializer 直接 fail
    // （ReaderTocRow 必须显式声明，否则回退默认 2 行截断长章节名）。
    final String rowSource = File(
      'lib/src/reader/reader_navigation_widgets.dart',
    ).readAsStringSync();
    final int maxLines = int.parse(
      DartSource(
        rowSource,
      ).initializer('titleMaxLines', owner: 'ReaderTocRow').toSource(),
    );
    expect(
      maxLines,
      greaterThan(kSettingsRowTitleMaxLines),
      reason: '章节名要能换行显示，titleMaxLines 必须大于默认 2 行 clamp',
    );
    expect(
      rowSource,
      contains('maxLines: titleMaxLines'),
      reason: '标题 Text 必须真的用上 titleMaxLines',
    );
  });

  test('Ctrl+F opens the sheet straight to the navigation (location) sub-page '
      '(TODO-1309①)', () {
    final String sheetSource = File(
      'lib/src/media/audiobook/reader_quick_settings_sheet.dart',
    ).readAsStringSync();

    // The sheet takes an initialSubPage entry point and seeds _subPage from it,
    // so a caller can open it already showing a chosen sub-page (窄窗直接落子页，
    // 不必先停在主菜单再点一次导航)。宽窗 selectedId 早已默认 'location'。
    expect(
      sheetSource,
      contains('final String? initialSubPage;'),
      reason: 'sheet 必须暴露 initialSubPage 入口参数',
    );
    expect(
      sheetSource,
      contains('this.initialSubPage,'),
      reason: 'initialSubPage 必须进构造函数',
    );
    expect(
      sheetSource,
      contains('late String? _subPage = widget.initialSubPage;'),
      reason: '_subPage 必须由 initialSubPage 初始化，否则窄窗仍落主菜单',
    );

    // The reader page routes the new readerOpenNavigation shortcut into
    // _showAppearanceSheet(initialSubPage: 'location') so Ctrl+F lands on the
    // navigation sub-page (search / char-jump / TOC / bookmarks / favorites).
    final String readerSource = readReaderPageSource();
    final String openAppearance = compactCode(
      methodBody(readerSource, 'Future<void> _showAppearanceSheet('),
    );
    expect(
      openAppearance,
      contains('String?initialSubPage,'),
      reason: '_showAppearanceSheet 必须接受 initialSubPage',
    );
    // 统一侧板通过 kind 分发；location 先映射到 navigation，再在内容工厂
    // 中还原为 sheet 的 initialSubPage。守真实链路，不绑定旧的单行签名。
    expect(
      openAppearance,
      contains("switch(initialSubPage){'location'=>_kReaderPanelNavigation,"),
    );
    expect(openAppearance, contains('await_openReaderPanel(kind,'));
    final String panelContent = methodBody(
      readerSource,
      'Widget _buildReaderPanelContent(',
    );
    final String navigationContent = compactCode(
      _between(
        panelContent,
        'case _kReaderPanelNavigation:',
        'case _kReaderPanelAudiobook',
      ),
    );
    expect(navigationContent, contains('return_buildQuickSettingsSheet('));
    expect(
      navigationContent,
      contains(
        'presentation:ReaderQuickSettingsPresentation.sideSheetNavigation,',
      ),
    );
    expect(navigationContent, contains("initialSubPage:'location',"));
    expect(
      compactCode(methodBody(readerSource, 'Widget _buildQuickSettingsSheet(')),
      contains('initialSubPage:initialSubPage,'),
      reason: '组装 sheet 时必须把 initialSubPage 透传下去',
    );
    final String navigationShortcut = compactCode(
      _between(
        readerSource,
        'case ShortcutAction.readerOpenNavigation:',
        'case ShortcutAction.readerOpenGallery:',
      ),
    );
    expect(
      navigationShortcut,
      contains("_showAppearanceSheet(initialSubPage:'location')"),
      reason: 'Ctrl+F 必须直达 location 导航子页',
    );
  });
}

String _withoutSharedIconButton(String source) {
  return source.replaceAll('FushiIconButton(', 'FushiSharedIconControl(');
}

String _between(String source, Object start, Object end) {
  final int startIndex = start is int ? start : source.indexOf(start as String);
  final int endIndex = end is int
      ? end
      : source.indexOf(end as String, startIndex);
  expect(startIndex, isNonNegative, reason: 'Missing source marker: $start');
  expect(endIndex, isNonNegative, reason: 'Missing source marker: $end');
  return source.substring(startIndex, endIndex);
}
