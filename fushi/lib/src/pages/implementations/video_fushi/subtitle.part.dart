// GENERATED-NOTE: extracted from video_fushi_page.dart (TODO-590 batch5).
part of '../video_fushi_page.dart';

/// subtitle (字幕源菜单/选择/导入/远端字幕/overlay loading/字幕跳转列表侧栏) domain
/// methods extracted via part-of (TODO-590 batch5); shared private scope.
/// Behaviour-preserving: bodies are verbatim copies except `setState(` is forwarded
/// through the main shell's `_rebuild(` helper (extensions cannot call the
/// @protected `State.setState`), identical to batch1/batch2. No
/// `_VideoFushiPageState` `static` member is referenced by bare name in this
/// domain (the only host-class static consts live in non-subtitle methods), so no
/// full-qualification rewrite is needed (unlike batch3). All subtitle-related
/// fields (`_subtitleMenuSources` / `_subtitleMenuLoading` / `_subtitleLoadingShown`
/// / `_subtitleImportsInFlight` / `_subtitleListVisible` / `_currentSubtitleSource`
/// / `_subtitleStyle` / `_episode.remoteSubtitlePath` / `_episode.remoteEmbeddedSubtitleTracks`),
/// the load-path subtitle restore helpers (`_restorePersistedSubtitle` /
/// `_restoreInheritedSubtitle` / `_loadChosenSubtitleForLoad` /
/// `_subtitleSourcesForMenu` / `_firstMatching` / `_detectSidecar` /
/// `_loadExternalSubtitleCues`), the episode-path helpers
/// (`_handleEmbeddedSubtitleAutoLoad` / `_prewarmNextEpisodeSubtitleCache` /
/// `remoteSubtitleTempFileName`), the audio-domain `_trackLabel`, the drag-target
/// dispatcher `_handlePlaybackDrop`, the lookup-domain `_handleSubtitleLookupTap`,
/// the subtitle-style helpers (`_persistSubtitleStyle` / `_toggleSubtitleBlur`),
/// and the parent build subtrees (`_buildVideoSidePanelChild` /
/// `_videoWithSubtitlePanel`) stay in the main shell; the parents keep calling the
/// extracted `_buildSubtitleTrackSettingsSection` (TODO-1351: subtitle-track
/// switching folded into the settings sheet's `subtitle` category) /
/// `_subtitleJumpSidePanel` through shared private scope.
/// TODO-1302：YouTube 预解析字幕（[UrlStreamVideoClient.preresolvedCues]）的合成字幕源
/// 哨兵。YouTube 字幕不是 host 外挂文件、也不是容器内嵌轨枚举，而是 resolver 预解析好的
/// cue 直接注入 overlay。用一个非空源标识它，让远端字幕菜单能渲染并高亮「YouTube 字幕」行，
/// 且「关闭」（[_currentSubtitleSource]==null 判据）不被误显选中（根因：此前不登记任何源，
/// _currentSubtitleSource 留 null → 菜单无行 + 关闭高亮 → 选不到 YouTube 字幕）。
const String _kYoutubeCaptionsSource = 'youtube:captions';

extension _VideoSubtitle on _VideoFushiPageState {
  /// 翻转字幕跳转列表面板可见性（TODO-069/TODO-314；裸 L 键 / 控制条入口按钮）。
  ///
  /// asbplayer 式 transcript 面板：右侧出现当前视频的所有字幕句子，点某句 → seek 到该
  /// 句对应画面。**走 push-aside 布局**（[_videoWithSubtitlePanel] / [_subtitleListVisible]，
  /// `Row[Expanded(video), 面板列]`）真把画面挤窄到左侧、不浮层遮挡（TODO-314 根因：此前误经
  /// `_showVideoSidePanel(subtitleList)` 进 overlay 系统，push-aside 成死代码）。与其它浮层
  /// 互斥：开字幕列表先关任何打开的浮层（[_videoSidePanel]）。打开时唤醒控制条让用户看到入口。
  /// BUG-1907：导出本视频「收藏档」里的句子。
  ///
  /// 复用既有的导出原语（[buildSentenceExport] + [saveOrShareExport]）——它们是纯函数
  /// + 平台分流，与收藏夹页完全解耦，本来就是为复用而拆的。面板只把句子交出来，
  /// 落盘/分享这类副作用留在页面层（与 [_copyCueText] / [_toggleFavoriteCueForVideo]
  /// 同一条纪律）。
  ///
  /// 格式固定 Markdown：这是个一键动作，不值得为它再弹一层格式选择框；要挑格式的
  /// 用户走收藏夹页的导出面板（那里本来就有四种格式）。
  Future<void> _exportFavoriteCues(List<AudioCue> favorites) async {
    if (favorites.isEmpty) return;
    final String title = _title ?? _activeBookUid;
    final DateTime now = DateTime.now();
    final List<ExportSentence> rows = <ExportSentence>[
      for (final AudioCue cue in favorites)
        ExportSentence(
          text: cue.text.trim(),
          bookTitle: title,
          createdAt: now,
          source: kFavoriteSentenceSourceVideo,
          bookKey: _activeBookUid,
        ),
    ];
    final String content = buildSentenceExport(
      rows,
      format: ExportFormat.markdown,
    );
    final ExportFileMeta meta = exportFileMeta(ExportFormat.markdown);
    if (!mounted) return;
    await saveOrShareExport(
      context: context,
      content: content,
      fileName: '${sanitizeExportFileName(title)}.${meta.extension}',
      mimeType: meta.mimeType,
      subject: title,
    );
  }

  /// BUG-1907：Ctrl+F —— 打开字幕列表并聚焦搜索框。
  ///
  /// 焦点在播放器上时按键由视频页整表快捷键接住，那张表**够不到**面板
  /// （面板是 media_kit controls 的兄弟节点），所以这里负责「先把列表开出来，
  /// 再通过 [_subtitleSearchRequests] 让面板自己展开搜索框并抢焦点」。
  /// 焦点已经在面板里时，面板自带的那份 activator 直接生效，走不到这里。
  ///
  /// PR#1032 审查 B1：列表还没打开时，这里开完列表就 +1，而面板要到**下一帧**才由
  /// `layout.part.dart` 的 `ListenableBuilder` 构造、initState 才 addListener ——
  /// 此刻 [_subtitleSearchRequests] 上零监听者。所以计数器的语义被定成「本次面板会话
  /// 已请求到第 N 次」的**水位线**（基线由 [_toggleSubtitleJumpList] 打开分支归零），
  /// 由面板在挂载时自己对齐，而不是「必须在我监听的瞬间刚好 +1」的边沿事件。
  void _requestSubtitleListSearch() {
    if (!_subtitleListVisible.value) {
      _toggleSubtitleJumpList();
    }
    _subtitleSearchRequests.value = _subtitleSearchRequests.value + 1;
  }

  void _toggleSubtitleJumpList() {
    // 竖屏学习版式：字幕列表常驻下半屏，按钮只把页签切回字幕（拍板台 P9AS-fvjJh）。
    if (_routeToPortraitPane(VideoPortraitTab.subtitles)) return;
    final bool next = !_subtitleListVisible.value;
    if (next) {
      // PR#1032 审查 B1：面板会话开始 = 搜索请求水位线归零。放在**打开**分支而不是关闭分支，
      // 因为关闭有一条绕过 [_closeSubtitleJumpList] 的路径（`_showVideoSidePanel` 直接
      // 置 false），而打开只有这一处，归零在这里才是无条件成立的。
      _subtitleSearchRequests.value = 0;
      _clearRailHover();
      // 与浮层互斥：开 push-aside 字幕列表前关掉任何打开的浮层（设置/音轨/倍速等）。
      _hideVideoControlEditOverlay(revealControls: false);
      // 与剧集列表互斥（TODO-638）：同一时刻右栏只占其一。
      if (_episodeListVisible.value) {
        _closeEpisodeList();
      }
      // 与聊天回放栏互斥（同为右侧推挤式侧栏）。
      if (_liveChatVisible.value) _liveChatVisible.value = false;
      _subtitleListVisible.value = true;
      if (_videoSidePanel.value != null) {
        _hideVideoSidePanel();
      }
      // TODO-566：打开字幕列表时不再异步整表重查收藏 DB。收藏缓存
      // _favoritedVideoSentences 是单一真相源：视频 load 时由收藏缓存刷新方法预填
      // 一次，之后列表行 toggle / 查词浮层 toggle 都增量维护它。原先打开面板时再异步
      // 刷新一次，让面板先以旧缓存渲染、DB 往返后才 setState 重建，已收藏行的实心星标
      // 要「等一会」才出现。改为纯读已填充缓存 → 星标随面板同帧 O(1) 渲染，无异步延迟。
      //
      // BUG-371：不再 _markControlsVisible(false)。字幕跳转列表是 push-aside 侧栏（画面
      // 挤窄到左侧、不遮控制条），开列表时控制条 / 左右浮动 rail 应继续在被挤窄的画面上
      // 可见可用（与 [_videoSidePanel] 真 overlay 不同，后者盖控制条故仍收起）。控制条本
      // 由 media_kit 真实可见性驱动（[_pokeControlsVisible] / hover），不在此强制收起。
      _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
    } else {
      _closeSubtitleJumpList();
    }
  }

  /// 关闭 push-aside 字幕跳转列表（TODO-637）。**三条关闭路径的单一真相源**：
  /// 面板头部 × 按钮（[onClose]）、Esc 键、控制条字幕按钮（后两者经
  /// [_toggleSubtitleJumpList] 的关闭分支）都调它，避免「关闭副作用各写一份」分叉。
  /// 关闭时必须：隐藏列表（[_subtitleListVisible]）、唤回控制条
  /// （[_pokeControlsVisible]）、把焦点归还视频（[_focusOwnership]，否则键盘 / 手柄
  /// 后续失焦）。
  void _closeSubtitleJumpList() {
    _subtitleListVisible.value = false;
    _pokeControlsVisible();
    _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
  }

  /// 点字幕跳转列表里某句：seek 到该 cue 起点（复用现成 [VideoPlayerController.skipToCue]）
  /// 并唤醒控制条。不关面板——用户常连点多句逐句跳，保持列表常驻（与 asbplayer 一致）。
  void _handleSubtitleJumpTap(AudioCue cue) {
    _pokeControlsVisible();
    _recordVideoCueJumpDeparture(cue, source: JumpSource.cue);
    unawaited(_controller?.skipToCue(cue));
  }

  /// 点字幕跳转列表里某句的文本 → 从点击命中的字符起查词（TODO-340，修 TODO-278 的
  /// 「恒从句首」回归）。复用底部字幕字符点击的同一条查词链路 [_lookupAt]（暂停视频 →
  /// 推与阅读器 / 词典页同款查词浮层），[graphemeIndex] 为列表项点击位置命中的 grapheme
  /// 下标（与底部字幕逐字查词同语义），[charRect] 为被点字符的屏幕矩形供浮层定位。
  /// 沉浸锁不允许查词时早返回（与字幕字符点击 [_handleSubtitleLookupTap] 同门控）。
  ///
  /// [fromHover]：本次查词是不是悬停发起的（浮层 barrier 的列表 hover 换词那条传 true）。
  /// 它决定「指针离开后自动关栈续播」对本次会话是否生效，语义与
  /// [_handleSubtitleLookupTap] 的同名参数一致。
  void _handleSubtitleListLookup(
    AudioCue cue,
    int graphemeIndex,
    Rect charRect, {
    bool fromHover = false,
  }) {
    if (!_immersiveAllowsLookup) return;
    final String sentence = cue.text;
    if (sentence.trim().isEmpty) return;
    _lookupOpenedByHover = fromHover;
    if (!fromHover) _cancelHoverLeaveResume();
    // BUG-966：把被点的列表 cue 透传给查词，作为制卡音频锚点——列表里的句可能远离播放头
    // （点列表只暂停不 seek），不透传会回落到播放位置那句、截出别的句子的声音。
    unawaited(_lookupAt(sentence, graphemeIndex, charRect, overrideCue: cue));
  }

  /// TODO-1351：字幕轨/字幕源切换区，收进设置面板「字幕」分类顶部（取代原来外面浮的
  /// 字幕轨侧栏）。用 [Builder] 让配色随设置面板自身主题解析（M3E 面板中性深色主题）；
  /// 行内容（自动获取字幕 / 打开字幕文件 / 关闭 / 本地内嵌+外挂源 / 远端 YouTube+内嵌+host
  /// / 副字幕入口）与选择逻辑与旧侧栏逐行一致，数据随视频页 `_rebuild` 重建。
  ///
  /// 字幕源枚举（[_subtitleMenu]：源列表 + 加载条）只重建本区，不经整页 `_rebuild`
  /// （BUG-5887：枚举在面板挂载那一刻跑，整页重建会卡住侧栏滑入动画）。
  Widget _buildSubtitleTrackSettingsSection(VideoPlayerController controller) {
    return ValueListenableBuilder<
      ({List<SubtitleSource> sources, bool loading})
    >(
      valueListenable: _subtitleMenu,
      builder:
          (
            BuildContext context,
            ({List<SubtitleSource> sources, bool loading}) _,
            Widget? _,
          ) => _buildSubtitleTrackRows(context, controller),
    );
  }

  /// 字幕轨行按画面来源（网页档：站点轨 + 本机导入的轨，[VideoWebSubtitleTrackRows]）。
  Widget _buildSubtitleTrackRows(
    BuildContext context,
    VideoPlayerController controller,
  ) => _driver.subtitleTrackRows(context, controller);

  /// 本机播放器的字幕轨行。
  Widget _buildPlayerSubtitleTrackRows(
    BuildContext context,
    VideoPlayerController controller,
  ) {
    // 选中行前景：M3E 交给面板列表主题（secondaryContainer 色块 +
    // onSecondaryContainer），Apple 照旧强调色。
    final Color? selectedFg = videoPanelSelectedForeground(context);
    final List<Widget> rows = <Widget>[
      if (_subtitleMenuLoading) const FushiLinearProgressIndicator(),
      if (_primaryEmbeddedFullLoad case final _EmbeddedTextFullLoad load)
        _embeddedTextFullLoadTile(load, secondary: false),
      if (_secondaryEmbeddedFullLoad case final _EmbeddedTextFullLoad load)
        _embeddedTextFullLoadTile(load, secondary: true),
      // TODO-573：「自动获取字幕(Jimaku)」对本地和远端视频都显示。Jimaku 只需要一个
      // 番名 query + 一个本地落盘目录；远端流没有本地视频文件（_currentVideoPath 恒
      // null），但有 host 下发的标题（_title / remoteInfo.title）可作 query，下载的
      // srt 文件经 _applyRemoteSubtitle 内存应用即可（与远端「本地导入字幕」同链路）。
      // 唯一前提是能算出非空 query，见 _jimakuQuery()。
      if (_jimakuQuery() != null)
        FushiListTileControl(
          leading: const FushiIcon(Icons.cloud_download_outlined),
          title: Text(t.video_subtitle_search_open),
          enabled: !_subtitleLoadingShown,
          onTap: _subtitleLoadingShown
              ? null
              : () => unawaited(_openSubtitleWorkbench(controller)),
        ),
      FushiListTileControl(
        leading: const FushiIcon(Icons.file_open_outlined),
        title: Text(t.video_subtitle_import_file),
        enabled: !_subtitleLoadingShown,
        onTap: _subtitleLoadingShown
            ? null
            : () => unawaited(
                _driver.subtitleRoute.pickAndImportPrimary(controller),
              ),
      ),
      // 反馈 0PZAhFd1RO：本系列的字幕文件夹（整季字幕放在单独文件夹时，之后各集按集号
      // 自动挂）。远端流没有本机文件夹可匹配，不显示；iOS 选出的文件夹 `dart:io` 读不了
      // （BUG-2786），露出来只会每次报「读不到」，也不显示。
      if (_driver.hasDeviceVideoFile &&
          _currentVideoPath != null &&
          canRelistPickedDirectoryInPlace)
        _subtitleFolderTile(controller),
      // 字幕工作台（反馈 E1pq561P2q）：原「生成字幕」入口改成工作台——生成字幕（管线 /
      // 本机转录分流不变，见 [_openSubtitleGeneration]）、拆出双语字幕中的日语、按每句
      // 语音逐句对轴（模型重定时）、按内嵌字幕对齐都收进去，并带画面截图与其它语言
      // 字幕的逐句对照。与上面两行同属「拿到 / 修好一份字幕」，所以并在同一组。
      if (_subtitleStudioAvailable(controller))
        FushiListTileControl(
          key: const ValueKey<String>('video-subtitle-studio'),
          leading: const FushiIcon(FushiIcons.transcribe),
          title: Text(t.video_subtitle_studio_title),
          subtitle: Text(t.video_subtitle_studio_entry_hint),
          enabled: !_subtitleLoadingShown,
          onTap: _subtitleLoadingShown
              ? null
              : () => unawaited(_openSubtitleStudio(controller)),
        ),
      const FushiDividerControl(height: 1),
      // 主字幕与副字幕同一种折叠行（拍板 3g6YdW5W91-rest 第 1 项），收起时副行写出正在
      // 用哪条。整轨抽取的进度行在上面、不收进来，收着也看得到。
      VideoSubtitleTrackSection(
        key: const ValueKey<String>('video-primary-subtitles'),
        icon: const FushiIcon(FushiIcons.subtitles),
        title: t.video_primary_subtitle_sources,
        current: _subtitleTrackSectionLabel(controller, secondary: false),
        initiallyExpanded:
            _currentSubtitleSource == null ||
            _primarySubtitleOff ||
            _prefs.get(kVideoPrimarySubtitleSectionExpandedPref),
        onExpansionChanged: (bool expanded) => unawaited(
          _prefs.set(kVideoPrimarySubtitleSectionExpandedPref, expanded),
        ),
        children: <Widget>[
          FushiListTileControl(
            key: const ValueKey<String>('video-subtitle-off'),
            leading: const FushiIcon(Icons.subtitles_off),
            title: Text(t.video_subtitle_off),
            selected: _primarySubtitleOff,
            selectedColor: selectedFg,
            enabled: !_subtitleLoadingShown,
            onTap: _subtitleLoadingShown
                ? null
                : () => unawaited(
                    _driver.subtitleRoute.turnOffPrimary(controller),
                  ),
          ),
          ..._driver.subtitleRoute.primarySourceRows(
            context,
            controller,
            selectedFg,
          ),
        ],
      ),
      // TODO-857 / TODO-1312 视频双字幕：副字幕入口。副字幕走 Flutter overlay 副层
      // cue 流（可逐字符查词）。TODO-2837：远端也支持（host sidecar / host 内嵌轨
      // 抽取 / 本地文件，见 [_buildSecondarySubtitleRows] 远端分支）。
      // TODO-1350：副字幕源改内联可展开区（ExpansionTile），在「字幕」分类里就地切换，
      // 不再点一下跳到另一个浮层窗口（用户报「副字幕打开会去到另一个窗口」）。
      ?_bilingualSplitRow(controller),
      VideoSubtitleTrackSection(
        key: const ValueKey<String>('video-secondary-subtitles'),
        icon: const FushiIcon(Icons.subtitles_outlined),
        title: t.video_secondary_subtitle_sources,
        current: _subtitleTrackSectionLabel(controller, secondary: true),
        // 竖屏工具栏「⋯ → 副字幕」开面板时直接展开（拍板台 jJt0PSb1LO）。
        initiallyExpanded:
            _expandSecondarySubtitlesOnOpen ||
            _prefs.get(kVideoSecondarySubtitleSectionExpandedPref),
        onExpansionChanged: (bool expanded) => unawaited(
          _prefs.set(kVideoSecondarySubtitleSectionExpandedPref, expanded),
        ),
        children: _buildSecondarySubtitleRows(context, controller),
      ),
    ];
    return Column(mainAxisSize: MainAxisSize.min, children: rows);
  }

  /// 主字幕此刻是关着的（TODO-818「关闭」项高亮判据）。本地用显式关闭哨兵；远端模式不
  /// 落库（关闭仅清内存 [_currentSubtitleSource]），故 null 也算关闭，覆盖两种表面。
  bool get _primarySubtitleOff =>
      SubtitleTrackRef.parse(_currentSubtitleSource) is SubtitleTrackOff ||
      (_driver.subtitleRoute.unsetPrimaryMeansOff &&
          _currentSubtitleSource == null);

  /// 副字幕「关闭」高亮：显式关闭哨兵或没选（null），且没有在显示双语主字幕拆出来的
  /// 另一行。
  bool _secondarySubtitleOff(VideoPlayerController controller) =>
      (_currentSecondarySubtitleSource == null ||
          SubtitleTrackRef.parse(_currentSecondarySubtitleSource)
              is SubtitleTrackOff) &&
      !controller.secondaryIsSplitFromPrimary;

  /// 「双语字幕拆成主副」行：只在当前主字幕认出是每句两行、两种文字时有。
  Widget? _bilingualSplitRow(VideoPlayerController controller) {
    final BilingualLineLayout? layout = controller.bilingualLayout;
    if (layout == null) return null;
    return VideoBilingualSplitRow(
      key: const ValueKey<String>('video-bilingual-split'),
      layout: layout,
      mode: controller.bilingualSplit,
      onChanged: (VideoBilingualSplitMode mode) =>
          unawaited(_selectBilingualSplit(controller, mode)),
    );
  }

  /// 选双语拆法：当场换画面上的主副，记成偏好（之后开的双语字幕照此拆）。之前把副字幕
  /// 显式关掉过的，选「拆」就是要看另一行，把那条「关闭」一并撤掉，下次打开也还在。
  Future<void> _selectBilingualSplit(
    VideoPlayerController controller,
    VideoBilingualSplitMode mode,
  ) async {
    // 写偏好的工夫可能换集：「关闭」记在哪一集名下，撤的就是哪一集的。
    final EpisodeProgressKey subKey = _currentProgressKey;
    controller.setBilingualSplit(mode);
    final bool wasOff =
        mode != VideoBilingualSplitMode.none &&
        SubtitleTrackRef.parse(_currentSecondarySubtitleSource)
            is SubtitleTrackOff;
    _rebuild(() {
      if (wasOff) _currentSecondarySubtitleSource = null;
    });
    await _prefs.set(kVideoBilingualSplitPref, mode.name);
    if (wasOff) await _saveSecondarySubtitle(subKey, null);
  }

  /// 折叠行的副行：正在用的轨名，关着写「关闭字幕」；轨表还没枚举出来 → null。
  String? _subtitleTrackSectionLabel(
    VideoPlayerController controller, {
    required bool secondary,
  }) {
    if (secondary && controller.secondaryIsSplitFromPrimary) {
      return t.video_subtitle_split_other_line;
    }
    final String? current = secondary
        ? _currentSecondarySubtitleSource
        : _currentSubtitleSource;
    if (current == null ||
        SubtitleTrackRef.parse(current) is SubtitleTrackOff) {
      return t.video_subtitle_off;
    }
    return _loadedSubtitleTrackLabel(controller, secondary: secondary);
  }

  /// 轨表（字幕面板 / 遥控同一份 [_VideoSubtitleRoute.loadedTracks]）里正在当主 / 副字幕
  /// 的那条的名字；没有 → null。
  String? _loadedSubtitleTrackLabel(
    VideoPlayerController controller, {
    required bool secondary,
  }) => _driver.subtitleRoute
      .loadedTracks(_playbackRemote, controller)
      .firstWhereOrNull(
        (VideoRemoteSubtitleTrack t) => secondary ? t.secondary : t.primary,
      )
      ?.label;

  /// 远端流主字幕轨行「关闭」之后的字幕源行（[_RemoteSubtitleRoute.primarySourceRows]）：
  /// YouTube 字幕轨、后端默认字幕与本机字幕档、host / 流内封轨（图形轨带整轨 OCR 行）。
  List<Widget> _remotePrimarySubtitleRows(
    VideoSubtitleSourceProvider sources,
    BuildContext context,
    VideoPlayerController controller,
    Color? selectedFg,
  ) => <Widget>[
    // TODO-1302 track-list-first：每条 YouTube 字幕轨一行（元数据先来、cue 懒下载 on-select）。
    // 轨列表由 [_resolveDeferredYoutubeCaptionTracks] 起播后回填 client（不依赖 cue 就绪 →
    // 修「字幕整个消失」），点某行经 [_applyYoutubeCaptionTrack] 懒下载那一轨 cue 挂 overlay，
    // 选中态由 [YoutubeCaptionTrack.trackKey] 判定；A3：人工>ASR 已在轨表排序，含母语对照变体。
    for (final YoutubeCaptionTrack track in _youtubeCaptionTracks)
      FushiListTileControl(
        leading: const FushiIcon(Icons.closed_caption_outlined),
        title: Text(_youtubeCaptionTrackLabel(track)),
        selected: _currentSubtitleSource == track.trackKey,
        selectedColor: selectedFg,
        enabled: !_subtitleLoadingShown,
        onTap: _subtitleLoadingShown
            ? null
            : () => unawaited(_applyYoutubeCaptionTrack(controller, track)),
      ),
    // Xt3RCTPKhX：后端默认字幕 + 本机字幕档，与副字幕菜单 / 手机遥控字幕列表同一份
    // 行模型（[_remoteSubtitleFileRows]）；本机档可长按删除。
    for (final RemoteSubtitleFileEntry entry in _remoteSubtitleFileRows)
      _remoteSubtitleFileTile(
        context,
        controller,
        entry,
        selected: entry.isSelectedBy(_currentSubtitleSource),
        selectedColor: selectedFg,
        onTap: _subtitleLoadingShown
            ? null
            : () => unawaited(
                _applyRemoteSubtitleFileEntry(sources, controller, entry),
              ),
      ),
    for (final RemoteVideoEmbeddedSubtitleTrack track
        in _episode.remoteEmbeddedSubtitleTracks) ...<Widget>[
      FushiListTileControl(
        leading: FushiIcon(
          !track.isText
              ? (_remoteGraphicTrackSelectable(track)
                    ? FushiIcons.image
                    : Icons.image_not_supported_outlined)
              : track.isExternalFile
              ? Icons.closed_caption_outlined
              : Icons.movie_filter_outlined,
        ),
        title: Text(_remoteEmbeddedSubtitleLabel(track)),
        subtitle: Text(
          track.isText
              ? (track.fileName ?? track.codec)
              : _remoteGraphicTrackSelectable(track)
              ? t.video_subtitle_graphic_learning_hint
              : t.video_subtitle_import_unsupported,
        ),
        enabled:
            _remoteEmbeddedTrackSelectable(track) && !_subtitleLoadingShown,
        selected:
            _currentSubtitleSource == _remoteEmbeddedSubtitleSource(track),
        selectedColor: selectedFg,
        onTap: _remoteEmbeddedTrackSelectable(track) && !_subtitleLoadingShown
            ? () => unawaited(
                _applyRemoteEmbeddedSubtitle(sources, controller, track),
              )
            : null,
      ),
      // 远端图形轨同样能整轨 OCR：互联下 host 回传整轨（client 不读整片），媒体
      // 服务器 / URL 流按流地址 + 播放会话请求头抽（[_remoteGraphicTrackOcrInput]）。
      if (_remoteGraphicTrackOcrInput(sources, controller, track) != null)
        FushiListTileControl(
          leading: const Icon(FushiIcons.ocr),
          title: Text(t.video_subtitle_graphic_ocr_track),
          subtitle: Text(t.video_subtitle_graphic_ocr_track_hint),
          contentPadding: const EdgeInsetsDirectional.only(start: 56, end: 16),
          enabled: !_subtitleLoadingShown && !_graphicSubtitleOcrRunning,
          onTap: _subtitleLoadingShown || _graphicSubtitleOcrRunning
              ? null
              : () => unawaited(
                  _generateSubtitleFromRemoteGraphicTrack(
                    sources,
                    controller,
                    track,
                  ),
                ),
        ),
    ],
  ];

  /// 本机库书 / 原盘会话 / 网页档主字幕轨行「关闭」之后的字幕源行
  /// （[_LibrarySubtitleRoute.primarySourceRows]）：枚举出的内嵌轨 + 外挂文件 + 导入档案
  /// （图形轨带整轨 OCR 行）。
  List<Widget> _libraryPrimarySubtitleRows(
    BuildContext context,
    VideoPlayerController controller,
    Color? selectedFg,
  ) => <Widget>[
    for (final SubtitleSource source in _menuSubtitleSources) ...<Widget>[
      _withSubtitleFileMenu(
        context,
        controller,
        source,
        FushiListTileControl(
          leading: FushiIcon(
            source.isGraphicEmbedded
                ? FushiIcons.image
                : (source.isEmbedded ? Icons.movie : Icons.subtitles),
          ),
          title: Text(source.label),
          subtitle: source.isGraphicEmbedded
              ? Text(t.video_subtitle_graphic_learning_hint)
              : null,
          selected: subtitleSourceMatchesPersistedForMenu(
            source,
            _currentSubtitleSource,
          ),
          selectedColor: selectedFg,
          enabled: !_subtitleLoadingShown,
          onTap: _subtitleLoadingShown
              ? null
              : () => unawaited(_selectSubtitleSource(controller, source)),
        ),
      ),
      // 图形轨（PGS / VobSub / DVB）整轨 OCR 成文字字幕：生成后播放中就能直接点字
      // 查词，不必暂停。取数与逐句时间表同一口径（本地读盘 / 网络流带请求头）。
      if (_graphicTrackOcrInput(controller, source) != null)
        FushiListTileControl(
          leading: const Icon(FushiIcons.ocr),
          title: Text(t.video_subtitle_graphic_ocr_track),
          subtitle: Text(t.video_subtitle_graphic_ocr_track_hint),
          contentPadding: const EdgeInsetsDirectional.only(start: 56, end: 16),
          enabled: !_subtitleLoadingShown && !_graphicSubtitleOcrRunning,
          onTap: _subtitleLoadingShown || _graphicSubtitleOcrRunning
              ? null
              : () => unawaited(
                  _generateSubtitleFromGraphicTrack(controller, source),
                ),
        ),
    ],
  ];

  /// 副字幕源行（TODO-857 / TODO-1312 视频双字幕）：顶部「关闭」项 + 与主字幕**同一份**
  /// 可用字幕列表 [_subtitleMenuSources]（内嵌轨 + 同目录外挂文件；BUG-900：此前只取
  /// 内嵌轨，用户下载的外挂字幕没法选为副字幕——「副字幕没办法添加」）。选择链路
  /// [_selectSecondarySubtitleSource] 走同一 [loadCuesForSource]（内嵌 ffmpeg demux、
  /// 外挂读文件）本就支持两类源；图形位图轨抽不出文本 cue，选中时返回空、诚实提示失败。
  /// 副字幕走 Flutter overlay 副层 cue 流（**可逐字符查词**），与主字幕同款。TODO-1350：
  /// 这些行以前住在一个独立浮层侧栏里（点「副字幕」跳到另一个窗口，用户报「副字幕打开
  /// 会去到另一个窗口」）；现直接内联在「字幕」分类的可展开区里就地切换。
  /// [context] 是设置面板（浅色 MD3）的构建上下文，配色随之解析（与主字幕轨行一致）。
  List<Widget> _buildSecondarySubtitleRows(
    BuildContext context,
    VideoPlayerController controller,
  ) => _driver.subtitleRoute.secondaryRows(context, controller);

  /// 远端流的副字幕行（[_RemoteSubtitleRoute.secondaryRows]）。
  List<Widget> _buildRemoteSecondarySubtitleRows(
    VideoSubtitleSourceProvider sources,
    BuildContext context,
    VideoPlayerController controller,
  ) {
    // 选中行前景：M3E 交给面板列表主题（secondaryContainer 色块 +
    // onSecondaryContainer），Apple 照旧强调色。
    final Color? selectedFg = videoPanelSelectedForeground(context);
    // TODO-2837 远端分支：可用源 = YouTube 字幕轨（在线 YouTube 视频，懒下载 cue）+
    // host sidecar（已下载在 [_episode.remoteSubtitlePath]）+ host 内嵌文本轨（抽取下载）+
    // 本地字幕文件导入；全部归一成 cue → setSecondaryCues。选中高亮按持久化编码（文件路径 / `embedded:<n>`）比对。
    return <Widget>[
      FushiListTileControl(
        leading: const FushiIcon(Icons.subtitles_off),
        title: Text(t.video_subtitle_off),
        selected: _secondarySubtitleOff(controller),
        selectedColor: selectedFg,
        enabled: !_subtitleLoadingShown,
        onTap: _subtitleLoadingShown
            ? null
            : () => unawaited(_clearRemoteSecondarySubtitle(controller)),
      ),
      const FushiDividerControl(height: 1),
      FushiListTileControl(
        leading: const FushiIcon(Icons.file_open_outlined),
        title: Text(t.video_subtitle_import_file),
        enabled: !_subtitleLoadingShown,
        onTap: _subtitleLoadingShown
            ? null
            : () =>
                  unawaited(_pickAndImportRemoteSecondarySubtitle(controller)),
      ),
      // 反馈 A41_cyNKcc：与主字幕轨行同一份 YouTube 字幕轨表（[_youtubeCaptionTracks]），
      // 同一标签；选中态按 trackKey 比对副字幕源，点选懒下载 cue 挂副层。
      for (final YoutubeCaptionTrack track in _youtubeCaptionTracks)
        FushiListTileControl(
          leading: const FushiIcon(Icons.closed_caption_outlined),
          title: Text(_youtubeCaptionTrackLabel(track)),
          selected: _currentSecondarySubtitleSource == track.trackKey,
          selectedColor: selectedFg,
          enabled: !_subtitleLoadingShown,
          onTap: _subtitleLoadingShown
              ? null
              : () => unawaited(
                  _applyYoutubeSecondaryCaptionTrack(controller, track),
                ),
        ),
      // Xt3RCTPKhX：与主字幕菜单 / 手机遥控字幕列表同一份行模型
      // （[_remoteSubtitleFileRows]）：后端默认字幕 + 本机字幕档（可长按删除）。
      for (final RemoteSubtitleFileEntry entry in _remoteSubtitleFileRows)
        _remoteSubtitleFileTile(
          context,
          controller,
          entry,
          selected: entry.isSelectedBy(_currentSecondarySubtitleSource),
          selectedColor: selectedFg,
          onTap: _subtitleLoadingShown
              ? null
              : () => unawaited(
                  _applyRemoteSecondarySubtitleFileEntry(
                    sources,
                    controller,
                    entry,
                  ),
                ),
        ),
      for (final RemoteVideoEmbeddedSubtitleTrack track
          in _episode.remoteEmbeddedSubtitleTracks)
        FushiListTileControl(
          leading: FushiIcon(
            track.isText
                ? Icons.movie_filter_outlined
                : Icons.image_not_supported_outlined,
          ),
          title: Text(_remoteEmbeddedSubtitleLabel(track)),
          subtitle: Text(
            track.isText
                ? (track.fileName ?? track.codec)
                : t.video_subtitle_import_unsupported,
          ),
          enabled: track.isText && !_subtitleLoadingShown,
          selected:
              _currentSecondarySubtitleSource ==
              _remoteEmbeddedSubtitleSource(track),
          selectedColor: selectedFg,
          onTap: track.isText && !_subtitleLoadingShown
              ? () => unawaited(
                  _applyRemoteEmbeddedSecondarySubtitle(
                    sources,
                    controller,
                    track,
                  ),
                )
              : null,
        ),
    ];
  }

  /// 本机库书 / 原盘会话 / 网页档的副字幕行（[_LibrarySubtitleRoute.secondaryRows]）。
  List<Widget> _buildLibrarySecondarySubtitleRows(
    BuildContext context,
    VideoPlayerController controller,
  ) {
    // 选中行前景：M3E 交给面板列表主题（secondaryContainer 色块 +
    // onSecondaryContainer），Apple 照旧强调色。
    final Color? selectedFg = videoPanelSelectedForeground(context);
    return <Widget>[
      if (_subtitleMenuLoading) const FushiLinearProgressIndicator(),
      FushiListTileControl(
        leading: const FushiIcon(Icons.subtitles_off),
        title: Text(t.video_subtitle_off),
        selected: _secondarySubtitleOff(controller),
        selectedColor: selectedFg,
        enabled: !_subtitleLoadingShown,
        onTap: _subtitleLoadingShown
            ? null
            : () => unawaited(_selectSecondarySubtitleOff(controller)),
      ),
      const FushiDividerControl(height: 1),
      // BUG-900：遍历完整可用列表（与主字幕轨行同一份，BUG-1861 起含本会话导入 /
      // 下载的档案），外挂字幕文件也能选为副字幕。图标与主字幕轨行一致：图形轨
      // image / 内嵌 movie / 外挂 subtitles。
      for (final SubtitleSource source in _menuSubtitleSources)
        _withSubtitleFileMenu(
          context,
          controller,
          source,
          FushiListTileControl(
            leading: FushiIcon(
              source.isGraphicEmbedded
                  ? FushiIcons.image
                  : (source.isEmbedded ? Icons.movie : Icons.subtitles),
            ),
            title: Text(source.label),
            selected: source.matchesPersisted(_currentSecondarySubtitleSource),
            selectedColor: selectedFg,
            enabled: !_subtitleLoadingShown,
            onTap: _subtitleLoadingShown
                ? null
                : () => unawaited(
                    _selectSecondarySubtitleSource(controller, source),
                  ),
          ),
        ),
    ];
  }

  /// 外挂字幕行的长按 / 右键上下文菜单包装（主字幕轨行与副字幕轨行共用）。
  ///
  /// 只有磁盘上真有档案的外挂源（[SubtitleSource.external]：视频同目录 sidecar /
  /// 导入副本 / Jimaku 下载）才挂手势；内嵌轨（`embedded:<n>`）没有任何可删除的
  /// 东西，原样返回——「不给菜单」比「给一个禁用的删除项」少一个特殊状态。
  /// 桌面右键（[ContextMenuTrigger]，按绑定表决定唤出键，默认右键）、触屏长按
  /// [GestureDetector.onLongPressStart] 都落到 [_showSubtitleFileMenu]；
  /// [ListTile.onTap] 的单击选轨路径不动。
  Widget _withSubtitleFileMenu(
    BuildContext context,
    VideoPlayerController controller,
    SubtitleSource source,
    Widget row,
  ) {
    if (source.isEmbedded) return row;
    return ContextMenuTrigger(
      // 右键菜单改由绑定表决定唤出键（默认仍是右键）；右键被别的动作占用时自动让位。
      onInvoke: (Offset position) => unawaited(
        _showSubtitleFileMenu(context, controller, source, position),
      ),
      surface: ShortcutSurface.video,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPressStart: (LongPressStartDetails d) => unawaited(
          _showSubtitleFileMenu(context, controller, source, d.globalPosition),
        ),
        child: row,
      ),
    );
  }

  /// 在 [globalPosition] 处弹外挂字幕档案的上下文菜单：目前只有「删除字幕文件」
  /// 一项（[_deleteSubtitleFile]）。走统一的右键菜单入口 [showFushiContextMenu]：
  /// [globalPosition] 是窗口坐标，换算到菜单路由所在 Overlay（界面大小≠100% 时
  /// 不偏移，BUG-781 同族）由它统一做。
  /// 字幕抽取进行中（[_subtitleLoadingShown]）不弹：与行本身 `enabled: false` 一致，
  /// 避免删掉正在抽取 / 解析的那个档案。菜单是压在本页之上的覆盖层、会夺焦，按
  /// docs/agent/focus-ownership.md 用 [PageFocusOwnership.guardOverlay] 包 `await`
  /// 点，任何退出路径（选中 / 点外部 / Esc）都归还焦点。
  Future<void> _showSubtitleFileMenu(
    BuildContext context,
    VideoPlayerController controller,
    SubtitleSource source,
    Offset globalPosition,
  ) async {
    if (_subtitleLoadingShown) return;
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final bool? delete = await _focusOwnership.guardOverlay(
      () => showFushiContextMenu<bool>(
        context: context,
        globalPosition: globalPosition,
        items: <PopupMenuEntry<bool>>[
          FushiPopupMenuItem<bool>(
            value: true,
            label: t.video_subtitle_delete,
            icon: Icons.delete_outline,
            color: scheme.error,
          ),
        ],
      ),
    );
    if (delete != true || !mounted) return;
    await _deleteSubtitleFile(controller, source);
  }

  /// 删除一个外挂字幕档案（[SubtitleSource.external]）：二次确认（显示完整路径）→
  /// 删磁盘文件 → 若它正是当前主字幕则把选择清回「无偏好」、当前副字幕则走既有
  /// 关闭路径 → 从两份列表移除。
  ///
  /// 为什么必须先清字幕再删列表项：单视频模式下 [_selectSubtitleSource] 把解析出的
  /// cue 与源指针一起落库（BUG-081），只删文件不清库，重开视频时 `loadCues` 仍命中
  /// 旧 cue、把已删字幕原样显示回来；副字幕 / 远端同理各有自己的持久化指针。
  ///
  /// 主字幕**不**复用 [_selectSubtitleOff] / [_clearRemoteSubtitle]：它们落的是
  /// `off:` 显式关闭哨兵（TODO-818），下次起播会短路 sidecar 探测 / 内嵌轨自动抽取
  /// / host 默认字幕。「删掉一个下错的字幕档」≠「我不要字幕」——用户删掉错误的
  /// Jimaku 档后，下次重开理应像从没选过一样自动挑同目录 sidecar / 内嵌轨。故走
  /// [_forgetDeletedSubtitleSelection] 清回 `null`（无偏好）。副字幕没有自动选择，
  /// `null` 与 `off:` 恢复行为相同，直接复用 [_selectSecondarySubtitleOff] /
  /// [_clearRemoteSecondarySubtitle]。判「是否当前源」用
  /// [sameExternalSubtitlePathForMenu]（大小写 / 分隔符归一），与列表高亮同一判据。
  ///
  /// 列表项从 [_subtitleMenuSources]（枚举结果）与 [_episode.importedSubtitleSources]
  /// （本会话登记）两份都移除：渲染走 [mergeImportedSubtitleSourcesForMenu] 合并，
  /// 只删一份另一份还会把它合回来。不重跑 ffmpeg 枚举——删的是本地档案，容器内封
  /// 轨的缓存仍然有效。
  ///
  /// 先删文件再清字幕不会自锁：外挂字幕只解析进内存 cue，libmpv 侧收到的是
  /// `SubtitleTrack.no()`，app 自身不持有该文件句柄。
  Future<void> _deleteSubtitleFile(
    VideoPlayerController controller,
    SubtitleSource source,
  ) async {
    final VideoEpisodeSession session = _episodeSlot.current;
    final String? path = source.externalPath;
    if (path == null) return;
    // 全 app 统一的「确认销毁」对话框（FushiDestructiveConfirmDialog）；pop null =
    // 取消。对话框是覆盖层、会夺焦，guardOverlay 在任何退出路径归还焦点。
    final FushiDestructiveConfirmResult? confirmed = await _focusOwnership
        .guardOverlay(
          () => showAppDialog<FushiDestructiveConfirmResult>(
            context: context,
            builder: (BuildContext _) => FushiDestructiveConfirmDialog(
              title: t.video_subtitle_delete,
              message: t.video_subtitle_delete_confirm(path: path),
            ),
          ),
        );
    if (confirmed == null || !mounted) return;
    // 先停止引用，再销毁文件——顺序不是风格问题。反过来写（删完再清）时，
    // `await file.delete()` 是一次真 IO await：用户在这期间退出视频页，State 就
    // 不再 mounted，后面每一道 `if (!mounted) return;` 会把**持久化清理**一起挡掉。
    // 结果是文件已经没了，而 VideoBooks.subtitleSource 仍指向那条路径、cue 也还在
    // 库里：下次打开这个视频，_loadSingle 照常 loadCues 把已删除的字幕显示回来，而
    // includeCurrentPersistedSubtitleForMenu 要求 existsSync，列表里又没有任何一行
    // 承载它——用户看得见字幕却关不掉（正是 BUG-081 那类「指针与实体脱节」）。
    // 把清理提到前面，这个窗口就不存在了，不需要再给它配守卫。
    // 反向的失败态是可恢复的：清了但没删成 → 文件还在、菜单照样列得出来，用户重选
    // 一次即可，且下面会明确报「删除失败」。
    final String? primary = _currentSubtitleSource;
    if (primary != null && sameExternalSubtitlePathForMenu(source, primary)) {
      await _forgetDeletedSubtitleSelection(controller);
    }
    if (!mounted) return;
    final String? secondary = _currentSecondarySubtitleSource;
    if (secondary != null &&
        sameExternalSubtitlePathForMenu(source, secondary)) {
      await _driver.subtitleRoute.turnOffSecondary(controller);
    }
    if (!mounted) return;
    try {
      final File file = File(path);
      if (await file.exists()) await file.delete();
    } catch (e) {
      // 占用 / 只读 / 权限各不相同，用户报「删除失败」时要能从日志判型。
      debugPrint(
        '[video-playback] delete external subtitle failed path=$path: $e',
      );
      if (!mounted) return;
      _showOsd(
        t.video_subtitle_delete_failed(label: source.label),
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted) return;
    bool notDeleted(SubtitleSource s) =>
        !sameExternalSubtitlePathForMenu(s, path);
    _rebuild(() {
      _subtitleMenuSources = _subtitleMenuSources.where(notDeleted).toList();
      session.state.importedSubtitleSources = session
          .state
          .importedSubtitleSources
          .where(notDeleted)
          .toList();
    });
    _rememberLocalSubtitleFile(_progressKeyOf(session), path, add: false);
    _showOsd(t.video_subtitle_deleted(label: source.label));
  }

  /// 当前主字幕档案已被删除：清空 overlay cue，并把持久化指针清回 `null`（无偏好）。
  ///
  /// 与 [_selectSubtitleOff] / [_clearRemoteSubtitle] 的唯一差别是落 `null` 而非
  /// `off:` 哨兵（TODO-818 三态：非空=具体源 / `off:`=显式关闭 / `null`=无偏好→
  /// 下次起播自动选默认），也**不**置 [_episode.remoteSubtitleUserDismissed]——用户没有表达
  /// 「不要字幕」。落库形状与各自的关闭路径逐项对齐：单视频 cue + 指针原子写
  /// （BUG-081）、播放列表写指针并清旧 cue、远端经 [AppModel.setRemoteSubtitleSource]。
  Future<void> _forgetDeletedSubtitleSelection(
    VideoPlayerController controller,
  ) async {
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.primarySubtitle,
    );
    controller.claimDiscTrackOwnership();
    controller.setCues(const <AudioCue>[]);
    choice.land();
    _rebuild(() {
      _primaryEmbeddedFullLoad = null;
      _currentSubtitleSource = null;
    });
    // BUG-3490：这是清理不是偏好——卡片片段回看中照样立即执行；回看中暂存的主字幕
    // 选择正指向这份已删文件，一并作废，继续观看时不能再把它补存回去。
    // 落库在等原生之前就开始：等的时候退页也要清掉，另选了一条则由它随后写的为准。
    _reviewDeferredChoiceWrites.discard(_ReviewChoiceKind.primarySubtitle);
    final Future<void> saved = _subtitleStore.savePrimary(
      _progressKeyOf(choice.session),
      null,
    );
    await controller.selectSubtitleTrack(SubtitleTrack.no());
    await saved;
  }

  /// 弹「字幕源」菜单：枚举当前视频的全部字幕源（内嵌轨 + 同目录外挂文件）+
  /// 顶部「关闭字幕」项。选某源 → 解析成 cue → 切 overlay + 持久化 + SnackBar。
  ///
  /// 这是运行时覆盖；默认 load 行为（自动 sidecar 优先 + 内嵌兜底）不变。
  Future<void> _showSubtitleSourceMenu(
    VideoPlayerController controller, {
    VideoControlSlot? sourceSlot,
  }) async {
    // BUG-939：控制条「字幕轨」按钮不再自己枚举字幕源。枚举的单一真相源是
    // [_ensureSubtitleMenuSourcesLoaded]——它由设置面板「字幕」分类被打开这一事件驱动
    // （[VideoQuickSettingsSheet.onSubtitleCategoryShown]，initState / didUpdateWidget /
    // 手动切分类三条路径都会触发），并按视频路径缓存。此前这里额外清空 `_subtitleMenuSources`
    // 再重跑 ffprobe，导致每次点按钮已枚举的字幕轨先消失、且与面板回调重复枚举显加载条。
    // 现在退化为纯粹打开面板即可；无本地路径时顺手清掉可能残留的旧枚举缓存。
    if (!_driver.hasDeviceVideoFile || _currentVideoPath == null) {
      if (_subtitleMenuSources.isNotEmpty ||
          _subtitleMenuLoading ||
          _subtitleMenuSourcesPath != null) {
        // 只动字幕轨区的 notifier，不整页重建（BUG-5887，见 [_subtitleMenu]）。
        _subtitleMenu.value = (
          sources: const <SubtitleSource>[],
          loading: false,
        );
        _subtitleMenuSourcesPath = null;
      }
    }
    // TODO-1351：字幕轨切换收进设置面板「字幕」分类顶部（取代外面浮的字幕轨侧栏）。
    _showPlayerSettings(sourceSlot: sourceSlot, initialCategory: 'subtitle');
  }

  /// TODO-1350（字幕轨即时加载）：进入设置面板「字幕」分类时（重新）枚举当前视频的字幕源
  /// 填 [_subtitleMenuSources]（主字幕轨行 + 内联副字幕轨行都读它）。此前 [_subtitleMenuSources]
  /// 只由「字幕轨」控制按钮的 [_showSubtitleSourceMenu] 预填——用户经设置齿轮进面板再点
  /// 「字幕」分类 chip / 导航行时不走那条路径，字幕轨列表就空着，得关掉重开才加载（用户报
  /// 「字幕轨不即时加载」）。改由「字幕分类被打开」事件
  /// （[VideoQuickSettingsSheet.onSubtitleCategoryShown]）驱动，两个入口统一：
  ///  - 远端 / 无本地视频路径：字幕轨走 [_youtubeCaptionTracks] / [_episode.remoteEmbeddedSubtitleTracks]，
  ///    本地源列表清空即可（[_buildSubtitleTrackRows] 远端分支不读 [_subtitleMenuSources]）。
  ///  - 本地视频：ffprobe 枚举内嵌轨 + 同目录外挂（[_subtitleSourcesForMenu]，只探测轨元数据、
  ///    非全量 demux，开销小），loading 期间字幕轨区顶部显 [LinearProgressIndicator]。
  /// 已在枚举中（[_subtitleMenuLoading]）则跳过，避免与 [_showSubtitleSourceMenu] 的加载重复。
  Future<void> _ensureSubtitleMenuSourcesLoaded() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    final VideoEpisodeSession generation = _episodeSlot.current;
    final int tracksRevision = _discSubtitleTracksRevision;
    final String? videoPath = _currentVideoPath;
    if (!_driver.hasDeviceVideoFile || videoPath == null) {
      if (_subtitleMenuSources.isNotEmpty ||
          _subtitleMenuLoading ||
          _subtitleMenuSourcesPath != null) {
        // 只动字幕轨区的 notifier，不整页重建（BUG-5887，见 [_subtitleMenu]）。
        _subtitleMenu.value = (
          sources: const <SubtitleSource>[],
          loading: false,
        );
        _subtitleMenuSourcesPath = null;
      }
      return;
    }
    // BUG-939：已为当前视频枚举过就直接用缓存，不再重跑 ffprobe、不再显加载条。
    // 修「每次进字幕分类都要加载、明明没可加载的地方」——无内嵌轨/外挂的视频枚举结果
    // 恒空，但只跑一次；有轨的视频重开时也不再把已枚举的字幕轨先清空重来。缓存只在换视频
    // （路径变）时失效；导入/下载新字幕档不再作废整份缓存，而是就地并入
    // （BUG-1329 [_registerImportedSubtitleSource]），省掉一整趟无谓的容器重探。
    if (_subtitleMenuSourcesPath == videoPath) return;
    if (_subtitleMenuLoading) return;
    // 不走 `_rebuild`：这里正是字幕面板挂载后的第一帧，整页重建会把侧栏与 media_kit
    // 控件层整块重建、卡住滑入动画（BUG-5887）。加载条只在字幕轨区里，它监听
    // [_subtitleMenu] 自己重建。
    _subtitleMenuLoading = true;
    // 枚举失败（ffmpeg 偶发失败 / 缺失）用 null 表达，与「枚举出空列表」区分：前者不写
    // 缓存 key（下次打开重试，不被缓存成「已加载空」），后者是有效结果。单出口收敛加载
    // 态，[_subtitleMenuLoading] 不存在任何提前 return 把它留在 true 的分支。
    List<SubtitleSource>? enumerated;
    try {
      enumerated = await _subtitleSourcesForMenu(
        videoPath: videoPath,
        currentSubtitleSource: _currentSubtitleSource,
        currentCues: controller.wholePrimaryCues,
        currentSecondarySubtitleSource: _currentSecondarySubtitleSource,
        currentSecondaryCues: controller.secondaryCues,
      );
    } on Exception catch (_) {
      enumerated = null;
    }
    if (!mounted ||
        tracksRevision != _discSubtitleTracksRevision ||
        !generation.isEpisodeCurrent ||
        !identical(controller, _controller) ||
        videoPath != _currentVideoPath) {
      return;
    }
    final List<SubtitleSource>? sources = enumerated;
    if (sources != null) _subtitleMenuSourcesPath = videoPath;
    _subtitleMenu.value = (
      sources: sources ?? _subtitleMenuSources,
      loading: false,
    );
  }

  /// BUG-1329：把刚落盘的外挂字幕档（[_importExternalSubtitleInner] 导入 / Jimaku 下载）
  /// **当场**并入字幕轨枚举结果，让它立刻出现在「字幕」分类的字幕轨列表里。
  ///
  /// 取代旧的「清掉 [_subtitleMenuSourcesPath]、等下次进入字幕分类重新枚举」（BUG-939
  /// 留下的缓存作废式刷新）。旧做法有两个真实症状：
  ///  1. **列表不刷新**：下载/导入几乎总是**从已经打开的「字幕」分类里发起**的，而重新
  ///     枚举的唯一驱动事件是「进入字幕分类」
  ///     （[VideoQuickSettingsSheet.onSubtitleCategoryShown]）——面板不关、分类不切，它
  ///     永远不会再触发，列表就停在旧结果，用户看不到自己刚下载的字幕。
  ///  2. **长时间加载条**：真去重新枚举时又要对整个容器重跑一遍 `ffmpeg -i`（超时预算按
  ///     文件体积放大），字幕轨区顶部的 [LinearProgressIndicator] 一直转——而这趟探测
  ///     带来的唯一新信息，就是我们手里这个已知路径的外挂文件。
  ///
  /// 新档是本 app 刚写下的外挂文件，路径与标签都在手里，没有任何需要向 ffmpeg 求证的
  /// 东西：直接记进 [_episode.importedSubtitleSources]，渲染时经
  /// [mergeImportedSubtitleSourcesForMenu] 排到列表首位（与
  /// [includeCurrentPersistedSubtitleForMenu] 的「当前导入排最前」约定一致），内嵌轨枚举
  /// 缓存保持有效、不重探。
  ///
  /// BUG-1861：**登记不再有任何前置条件**。BUG-1329 的实现把新档直接写进
  /// `_subtitleMenuSources`，因而必须先确认「枚举缓存对当前视频有效」
  /// （`_subtitleMenuSourcesPath == videoPath`），否则就丢弃；并且远端模式整个跳过。
  /// 这三种情况下用户都会看到「字幕应用上了、列表里却没有它」：
  ///  1. **枚举尚在途**：用户一进「字幕」分类就点获取字幕，而大容器的 `ffmpeg -i` 探测要
  ///     数秒到数十秒。缓存 key 此刻还没写，新档被丢；等枚举回来又用**它启动时抓的**
  ///     `_currentSubtitleSource` 快照整体覆盖列表，新档也进不了
  ///     [includeCurrentPersistedSubtitleForMenu]。
  ///  2. **枚举失败**：ffmpeg 缺失 / 超时 / 路径不可枚举（网络流）时 `enumerated == null`，
  ///     缓存 key 永远不写，此后每次登记都静默 return。
  ///  3. **换集后未再进字幕分类**：缓存 key 还是上一集的路径。
  /// 而「这个档案就在盘上、刚刚被应用」是**不依赖枚举的既成事实**，不该被枚举缓存的
  /// 有效性 gate 掉。现在两份列表各自独立、渲染时合并（见
  /// [mergeImportedSubtitleSourcesForMenu]）。
  ///
  /// 只收**外挂字幕档案路径**（[SubtitleTrackFile]：非内封轨指针、非关闭哨兵、非
  /// host 外挂编码、非空）；远端内封轨抽取出来的临时档由 `embedded:<n>` 源指针
  /// 自己的行承载，不进这里。**刻意不按扩展名过滤**——Jimaku / OpenSubtitles 给的
  /// `fileName` 不受白名单约束，拿扩展名当门会让 `.sup` / `.smi` / `.ttml` 下完之后在
  /// 列表里彻底消失，与本函数两个调用点「坏档也该列出来、不按应用成功门控」的约定矛盾
  /// （BUG-1861）。
  ///
  /// 首行判 [mounted]：四个调用点全在 FilePicker / 网络下载 / `File.copy` 等 await 之后，
  /// 而 `_rebuild` 就是裸 `setState`。BUG-1861 去掉 `_isRemote` 早退之后，远端两条导入
  /// 路径首次成为可达的 setState 路径，用户在拷贝期间退出视频页就会 setState-after-dispose。
  void _registerImportedSubtitleSource(String path) {
    if (!mounted) return;
    if (SubtitleTrackRef.parse(path) is! SubtitleTrackFile) return;
    final bool alreadyListed = _episode.importedSubtitleSources.any(
      (SubtitleSource source) => sameExternalSubtitlePathForMenu(source, path),
    );
    if (alreadyListed) return;
    final SubtitleSource added = SubtitleSource.external(
      externalPath: path,
      label: p.basename(path),
    );
    _rebuild(() {
      _episode.importedSubtitleSources = <SubtitleSource>[
        added,
        ..._episode.importedSubtitleSources,
      ];
    });
    // Xt3RCTPKhX：远端没有本地视频文件可枚举，本机档按集持久化，换集 / 重进时据此
    // 重建列表（见 [_loadRemoteEpisode]）。
    _rememberLocalSubtitleFile(_currentProgressKey, path, add: true);
  }

  /// 远端：[path] 是不是本机落盘的字幕档（[session] 那一集的列表里登记过，或位于本机
  /// 字幕目录）。后端默认字幕下载到的临时档不算。
  Future<bool> _isRemoteLocalSubtitleFile(
    VideoEpisodeSession session,
    String path,
  ) async {
    if (session.state.importedSubtitleSources.any(
      (SubtitleSource s) => sameExternalSubtitlePathForMenu(s, path),
    )) {
      return true;
    }
    final Directory dir = await AppPaths.videoSubtitlesDirectory();
    return p.isWithin(p.normalize(dir.path), p.normalize(path));
  }

  /// 后端默认外挂字幕的来源（行文案按它给，Xt3RCTPKhX）。
  RemoteDefaultSubtitleOrigin get _remoteDefaultSubtitleOrigin {
    if (_backend.capability<InterconnectSyncBackend>() != null) {
      return RemoteDefaultSubtitleOrigin.interconnect;
    }
    if (_backend.capability<MediaServerBrowser>() != null) {
      return RemoteDefaultSubtitleOrigin.mediaServer;
    }
    if (_backend.capability<RemoteVideoOnlineSourceOrigin>() != null) {
      return RemoteDefaultSubtitleOrigin.onlineSource;
    }
    return RemoteDefaultSubtitleOrigin.stream;
  }

  /// 后端默认外挂字幕行的标题。
  String get _remoteDefaultSubtitleTitle =>
      switch (_remoteDefaultSubtitleOrigin) {
        RemoteDefaultSubtitleOrigin.interconnect =>
          t.video_subtitle_remote_host,
        RemoteDefaultSubtitleOrigin.mediaServer =>
          t.video_subtitle_remote_default_media_server,
        RemoteDefaultSubtitleOrigin.onlineSource =>
          t.video_subtitle_remote_default_online_source,
        RemoteDefaultSubtitleOrigin.stream =>
          t.video_subtitle_remote_default_stream,
      };

  /// 远端字幕**文件**行（后端默认 + 本机档）：主 / 副字幕菜单与手机遥控字幕列表
  /// 共用同一份，见 [remoteSubtitleFileEntries]。
  List<RemoteSubtitleFileEntry> get _remoteSubtitleFileRows =>
      remoteSubtitleFileEntries(
        backendDefaultPath: _episode.remoteSubtitlePath,
        localFiles: _episode.importedSubtitleSources,
        hostSidecars: _episode.remoteSidecarSubtitles,
      );

  /// 主字幕选中远端字幕文件行：host 外挂字幕行（反馈 -CaVsioFhG）按文件名懒下载，
  /// 其余行（已下好的后端默认字幕 / 本机档）直接按路径挂。主字幕菜单与手机遥控共用。
  Future<void> _applyRemoteSubtitleFileEntry(
    VideoSubtitleSourceProvider sources,
    VideoPlayerController controller,
    RemoteSubtitleFileEntry entry, {
    VideoSubtitlePickOrigin origin = VideoSubtitlePickOrigin.player,
  }) async {
    final RemoteVideoSidecarSubtitle? sidecar =
        entry.kind == RemoteSubtitleFileKind.hostSidecar
        ? entry.hostSidecar
        : null;
    if (sidecar != null) {
      await _applyRemoteHostSidecarSubtitle(
        sources,
        controller,
        sidecar,
        origin: origin,
      );
      return;
    }
    await _applyRemoteSubtitle(
      controller,
      entry.path,
      label: entry.local == null ? null : entry.label,
      origin: origin,
    );
  }

  /// [_applyRemoteSubtitleFileEntry] 的副字幕版。
  Future<void> _applyRemoteSecondarySubtitleFileEntry(
    VideoSubtitleSourceProvider sources,
    VideoPlayerController controller,
    RemoteSubtitleFileEntry entry,
  ) async {
    final RemoteVideoSidecarSubtitle? sidecar =
        entry.kind == RemoteSubtitleFileKind.hostSidecar
        ? entry.hostSidecar
        : null;
    if (sidecar != null) {
      await _applyRemoteHostSidecarSecondarySubtitle(
        sources,
        controller,
        sidecar,
      );
      return;
    }
    await _applyRemoteSecondarySubtitle(
      controller,
      entry.path,
      label: entry.local == null ? null : entry.label,
    );
  }

  /// 按文件名下载当前集 host 上的外挂字幕 [sidecar]（失败记日志并提示），返回本地档；
  /// 失败 / 页面已卸载返回 null。
  Future<File?> _fetchRemoteHostSidecarSubtitle(
    VideoSubtitleSourceProvider sources,
    RemoteVideoSidecarSubtitle sidecar,
  ) async {
    // 用户在菜单里点了这一条：下载属于此刻这一程（host 集序号取这一程的身份）。
    final VideoEpisodeSession session = _episodeSlot.current;
    try {
      return await sources.downloadHostSidecar(sidecar, session: session);
    } catch (e, stack) {
      ErrorLogService.instance.log('VideoFushi.remoteSubtitle', e, stack);
      if (mounted && session.isEpisodeCurrent) {
        _showOsd(
          t.video_subtitle_load_failed(label: sidecar.fileName),
          severity: ToastSeverity.error,
        );
      }
      return null;
    }
  }

  /// 主字幕选中互联 host 上的某一条外挂字幕（反馈 -CaVsioFhG）：按需下载后与其它远端
  /// 字幕文件同一条挂载链路，选择按 `hostsidecar:<文件名>` 持久化（重进按名重下）。
  Future<void> _applyRemoteHostSidecarSubtitle(
    VideoSubtitleSourceProvider sources,
    VideoPlayerController controller,
    RemoteVideoSidecarSubtitle sidecar, {
    VideoSubtitlePickOrigin origin = VideoSubtitlePickOrigin.player,
  }) async {
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.primarySubtitle,
    );
    final File? subtitle = await _fetchRemoteHostSidecarSubtitle(
      sources,
      sidecar,
    );
    if (subtitle == null || !mounted || !choice.isCurrent) return;
    await _applyRemoteSubtitle(
      controller,
      subtitle.path,
      choice: choice,
      selectedSource: SubtitleTrackHostSidecar(sidecar.fileName).persisted,
      label: sidecar.fileName,
      origin: origin,
    );
  }

  /// [_applyRemoteHostSidecarSubtitle] 的副字幕版。
  Future<void> _applyRemoteHostSidecarSecondarySubtitle(
    VideoSubtitleSourceProvider sources,
    VideoPlayerController controller,
    RemoteVideoSidecarSubtitle sidecar,
  ) async {
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.secondarySubtitle,
    );
    final File? subtitle = await _fetchRemoteHostSidecarSubtitle(
      sources,
      sidecar,
    );
    if (subtitle == null || !mounted || !choice.isCurrent) return;
    await _applyRemoteSecondarySubtitle(
      controller,
      subtitle.path,
      choice: choice,
      selectedSource: SubtitleTrackHostSidecar(sidecar.fileName).persisted,
      label: sidecar.fileName,
    );
  }

  /// 远端字幕文件行 → 字幕菜单里的一行。本机档包删除菜单（长按 / 右键删除），
  /// 后端默认字幕不可删。[selected] / [onTap] 由主、副字幕各自给。
  Widget _remoteSubtitleFileTile(
    BuildContext context,
    VideoPlayerController controller,
    RemoteSubtitleFileEntry entry, {
    required bool selected,
    required Color? selectedColor,
    required VoidCallback? onTap,
  }) {
    final SubtitleSource? local = entry.local;
    if (local == null) {
      // 后端来的行（默认字幕 + 互联 host 的其余外挂字幕，反馈 -CaVsioFhG）一律按后端
      // 来源标注标题、文件名作副标题；还没下到本地的 host 外挂字幕用「待下载」图标。
      return FushiListTileControl(
        leading: FushiIcon(
          entry.kind == RemoteSubtitleFileKind.hostSidecar
              ? Icons.cloud_download_outlined
              : Icons.cloud_done_outlined,
        ),
        title: Text(_remoteDefaultSubtitleTitle),
        subtitle: Text(entry.label),
        selected: selected,
        selectedColor: selectedColor,
        enabled: onTap != null,
        onTap: onTap,
      );
    }
    return _withSubtitleFileMenu(
      context,
      controller,
      local,
      FushiListTileControl(
        leading: const FushiIcon(Icons.subtitles),
        title: Text(entry.label),
        selected: selected,
        selectedColor: selectedColor,
        enabled: onTap != null,
        onTap: onTap,
      ),
    );
  }

  /// 字幕轨 / 副字幕轨行共用的**最终可选列表**：枚举结果（内封轨 + 视频同目录 sidecar）
  /// 与本会话导入 / 下载的档案合并（BUG-1861）。本地视频专用；远端各类轨各自成行。
  List<SubtitleSource> get _menuSubtitleSources =>
      _menuSubtitleSourcesOf(_episodeSlot.current);

  /// 同 [_menuSubtitleSources]，导入档取 [session] 那一程的（异步路径 await 之后用）。
  List<SubtitleSource> _menuSubtitleSourcesOf(VideoEpisodeSession session) =>
      mergeImportedSubtitleSourcesForMenu(
        _subtitleMenuSources,
        session.state.importedSubtitleSources,
      );

  /// **纯映射**：把 [SubtitleCueLoadFailure] 翻成给用户看的一句话。
  ///
  /// BUG-1490：原来五种失败共用一句「可能是图形或不支持的字幕轨」，用户拿一个
  /// 明明是文本 ASS 的文件看到「不支持」，会去换字幕而不是查真正的问题。
  /// 现在只有**真的**跟轨类型/格式有关的两种才这么说，「读不出 / 解不出」另给一句。
  String _subtitleFailureMessage(SubtitleCueLoadFailure failure, String label) {
    switch (failure) {
      case SubtitleCueLoadFailure.unsupportedFormat:
      case SubtitleCueLoadFailure.extractionFailed:
      // 取消来自退页 / 换集（结果按世代丢弃）或用户点了「停止读取」（调用方不提示），
      // 都到不了这里；列出只为穷尽 switch。
      case SubtitleCueLoadFailure.extractionCancelled:
        return t.video_subtitle_load_failed(label: label);
      // 轨没问题、是读视频文件卡住（BUG-4838）：不能说成「图形或不支持的轨」。
      case SubtitleCueLoadFailure.extractionStalled:
        return t.video_subtitle_extract_stalled(label: label);
      case SubtitleCueLoadFailure.fileUnreadable:
      case SubtitleCueLoadFailure.parseFailed:
        return t.video_subtitle_read_failed(label: label);
    }
  }

  /// 选中某副字幕源（TODO-857 / TODO-1312）：抽 cue → [VideoPlayerController.setSecondaryCues]
  /// 交给 Flutter overlay 副层渲染（**不再** libmpv `secondary-sid` 自渲染）→ 持久化
  /// `embedded:<n>` / 外挂路径 → setState。副字幕因此与主字幕同款可逐字符查词。与主字幕
  /// 复用同一 [loadCuesForSource]（内嵌走 ffmpeg demux、外挂读文件）；空 cue（图形位图轨 /
  /// 抽取失败 / 坏轨）诚实提示失败、不切换、不持久化（不覆盖当前副字幕）。
  Future<bool> _selectSecondarySubtitleSource(
    VideoPlayerController controller,
    SubtitleSource source,
  ) async {
    if (_discLearningBlocked) return false;
    final String bookUid = _activeBookUid;
    final VideoEpisodeSession generation = _episodeSlot.current;
    final EpisodeProgressKey key = _progressKeyOf(generation);
    bool current() =>
        mounted &&
        generation.isEpisodeCurrent &&
        bookUid == _activeBookUid &&
        identical(_controller, controller);
    if (source.isEmbedded && !_discExtractionAllowed(controller)) return false;

    final String? videoPath = _currentVideoPath;
    if (videoPath == null) return false;
    // 本次选择的世代：内封整轨抽取很慢、期间菜单不锁，结束时用户已另选就作废。
    final VideoTrackChoice selectSeq = _episodeSlot.chooseTrack(
      VideoTrackLine.secondarySubtitle,
    );
    bool stillChosen() => current() && selectSeq.isCurrent;
    if (_secondaryEmbeddedFullLoad != null) {
      _rebuild(() => _secondaryEmbeddedFullLoad = null);
    }
    final SubtitleCueLoadResult result;
    if (source.isEmbedded) {
      // 内封轨缓存未命中要整轨抽取（慢盘上一分钟以上）：不上锁菜单的加载遮罩，改在字幕
      // 面板顶部显示「正在读取完整字幕」+ 停止入口（[_EmbeddedTextFullLoad]）。
      try {
        result = await loadSubtitleCueResult(
          source,
          videoPath,
          bookUid,
          cancel: _embeddedSubtitleExtractCancelFor(videoPath),
          onExtractionStarted: () {
            if (!stillChosen()) return;
            _rebuild(
              () => _secondaryEmbeddedFullLoad = _EmbeddedTextFullLoad(
                label: source.label,
                videoPath: videoPath,
                selectSeq: selectSeq,
              ),
            );
          },
        );
      } finally {
        // 任何返回 / 异常路径都撤下读取行，不留一行永远在转的「正在读取」。
        if (mounted && _secondaryEmbeddedFullLoad?.selectSeq == selectSeq) {
          _rebuild(() => _secondaryEmbeddedFullLoad = null);
        }
      }
    } else {
      // 副字幕只在播放器侧（设置面板 / 遥控 / CLI）选，第二屏面板没有副字幕入口。
      _showSubtitleLoadingOverlay(origin: VideoSubtitlePickOrigin.player);
      try {
        result = await loadSubtitleCueResult(source, videoPath, bookUid);
      } finally {
        _hideSubtitleLoadingOverlay();
      }
    }
    if (!stillChosen()) return false;
    if (result.isFailure) {
      // 用户点了「停止读取」：不当失败提示。
      if (result.failure == SubtitleCueLoadFailure.extractionCancelled) {
        return false;
      }
      _showOsd(
        _subtitleFailureMessage(result.failure!, source.label),
        severity: ToastSeverity.error,
      );
      return false;
    }
    final List<AudioCue> cues = result.cues;
    controller.claimDiscTrackOwnership();
    controller.setSecondaryCues(cues);
    selectSeq.land();
    final String persisted = source.toPersistedValue();
    _rebuild(() => _currentSecondarySubtitleSource = persisted);
    // 卡片片段回看中暂存、继续观看时补存（BUG-3490）。值与戳同行写进逐条播放设置：
    // 本机播放与互联 LWW 读的是同一份，对端能跟随本机选择。
    await _saveSecondarySubtitle(key, SubtitleTrackRef.parse(persisted));
    if (!current() || !selectSeq.holds) return false;
    _showOsd(t.video_subtitle_switched(label: source.label));
    return true;
  }

  /// 关闭副字幕（TODO-857 / TODO-1312）：清副字幕 cue 流 + 持久化「显式关闭」哨兵。
  /// 与主字幕「关闭」对称（哨兵区分「无偏好 null」与「显式关闭」，恢复时不自动重选）。
  Future<void> _selectSecondarySubtitleOff(
    VideoPlayerController controller,
  ) async {
    if (_discLearningBlocked) return;
    // 在途的内封副字幕读取随开工作废（结束时不再挂上来）。
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.secondarySubtitle,
    );
    controller.claimDiscTrackOwnership();
    controller.clearSecondaryCues();
    choice.land();
    _rebuild(() {
      _secondaryEmbeddedFullLoad = null;
      _currentSecondarySubtitleSource = const SubtitleTrackOff().persisted;
    });
    // 卡片片段回看中暂存、继续观看时补存（BUG-3490）。显式关闭同样带戳写，跨设备传播
    // （off 哨兵原样入通道）。
    await _saveSecondarySubtitle(
      _progressKeyOf(choice.session),
      const SubtitleTrackOff(),
    );
  }

  /// 视频就绪后恢复用户选过的副字幕轨（TODO-857 / TODO-1312）。支持内嵌轨（`embedded:<n>`）
  /// 与外挂字幕文件绝对路径（BUG-900：与主字幕同一份可用列表后，副字幕也能选外挂，恢复
  /// 须对称支持外挂——否则重开视频副字幕丢失）：
  ///  - 内嵌：解析 streamIndex → [SubtitleSource.embedded]。
  ///  - 外挂：绝对路径存在 → [SubtitleSource.external]（文件不在则跳过，与主字幕
  ///    [_restorePersistedSubtitle] 同判据）。
  /// 再 [loadCuesForSource] 抽 cue → [VideoPlayerController.setSecondaryCues]。
  /// null=无偏好 / `off:`=显式关闭 都不加载，保持无副字幕。空 cue（图形轨 / 抽取失败 /
  /// 坏文件）静默跳过（不弹失败——恢复是后台行为，不打扰用户）。
  ///
  /// [restore] 是这次载入的恢复票；换流后把此刻选着的那条接回去时没有票，给 null。
  Future<void> _restoreSecondarySubtitle(
    VideoPlayerController controller,
    VideoEpisodeSession generation, {
    required VideoTrackRestore? restore,
  }) async {
    if (controller.isBlurayNavigationSession) return;
    if (restore != null && !restore.isCurrent) return;
    final String? persisted = _currentSecondarySubtitleSource;
    final SubtitleTrackRef? ref = SubtitleTrackRef.parse(persisted);
    if (ref is SubtitleTrackOff) {
      // 这一集关过副字幕：双语主字幕拆出来的另一行也不显示。
      controller.clearSecondaryCues();
      return;
    }
    if (persisted == null || ref == null) return;
    // 来源按路线解析：远端无本地视频文件，`embedded:<n>` 向 host 重新抽取（TODO-2837）；
    // 本机按枚举结果 / 外挂路径读。
    await _driver.subtitleRoute.restoreSecondary(
      controller,
      generation,
      persisted: persisted,
      ref: ref,
      restore: restore,
    );
  }

  /// 副字幕恢复 / 接回的让位：[restore] 见 [_restoreSecondarySubtitle]。
  SubtitleTrackPick _secondaryRestorePick(
    String persisted,
    VideoTrackRestore? restore,
  ) => restore != null
      ? SubtitleTrackPick.ticketed(restore)
      : SubtitleTrackPick.background(
          stillSelected: () => _currentSecondarySubtitleSource == persisted,
        );

  bool _secondaryRestoreWanted(
    VideoPlayerController controller,
    VideoEpisodeSession generation,
    String persisted,
    VideoTrackRestore? restore,
  ) =>
      mounted &&
      identical(_controller, controller) &&
      generation.isEpisodeCurrent &&
      (restore?.isCurrent ?? true) &&
      _currentSecondarySubtitleSource == persisted;

  /// 本机库书 / 原盘会话 / 网页档的副字幕恢复（[_LibrarySubtitleRoute.restoreSecondary]）。
  Future<void> _restoreLibrarySecondarySubtitle(
    VideoPlayerController controller,
    VideoEpisodeSession generation, {
    required String persisted,
    required SubtitleTrackRef ref,
    required VideoTrackRestore? restore,
  }) async {
    final String bookUid = _activeBookUid;
    final String? videoPath = _currentVideoPath;
    if (videoPath == null) return;
    final SubtitleSource? source;
    if (ref is SubtitleTrackEmbedded) {
      // 内嵌轨必须从真实枚举结果里取（与主字幕 [_restorePersistedSubtitle] 同一
      // 匹配），不能凭 `embedded:<n>` 自己拼一个 SubtitleSource：拼出来的没有
      // codec，[loadCuesForSource] 按 codec 选解析器，codec 为空恒判「格式不支持」
      // 返回空 cue → 重开视频副字幕静默丢失（菜单仍高亮该轨，用户得重选一遍）。
      final SubtitleSource? listed = _firstMatching(
        await listAllSubtitleSources(videoPath, langCode: _subtitleLanguageTag),
        persisted,
      );
      // 轨不在了 / 图形位图轨（无文本 cue，副字幕层画不了）：保持无副字幕。
      if (listed == null || listed.isGraphicEmbedded) return;
      source = listed;
    } else if (ref is SubtitleTrackFile && await File(ref.path).exists()) {
      // 外挂源持久化值即其绝对路径（[SubtitleSource.toPersistedValue]）。
      // async：外挂字幕常是视频同目录 sidecar，可能在网络盘上（BUG-3756）。
      source = SubtitleSource.external(
        externalPath: ref.path,
        label: p.basename(ref.path),
      );
    } else {
      // 文件已不在 / host 外挂编码（本机播放不认）/ 畸形值：保持无副字幕。
      return;
    }
    if (!mounted || _controller != controller || !generation.isEpisodeCurrent) {
      return;
    }
    if (source.isEmbedded &&
        controller.isBlurayNavigationSession &&
        !controller.discMiningAvailable) {
      return;
    }
    final List<AudioCue> cues = await loadCuesForSource(
      source,
      videoPath,
      bookUid,
      cancel: _embeddedSubtitleExtractCancelFor(videoPath),
    );
    if (cues.isEmpty ||
        !_secondaryRestoreWanted(controller, generation, persisted, restore)) {
      return;
    }
    controller.setSecondaryCues(cues);
    restore?.land();
  }

  /// 视频内嵌字体加载（对齐 mpv/libass 的 attachment 字体）：本地视频 + 开「尊重 .ass
  /// 自带样式」时，抽 MKV 内嵌字体附件注册进 Flutter 引擎，字幕 overlay 的
  /// `_styleForGrapheme` 用 `cue.fontName` 即可命中真实字体（无需改 overlay）。加载完成若
  /// 有 family 注册成功，[_rebuild] 触发 overlay 重渲染以套用新字体。
  ///
  /// 门控 [AppModel.videoRespectAssStyle]：关时字幕走 App 统一样式、不认 ASS 字体名，抽字体
  /// 无意义（省一次 ffmpeg）。降级链在 [SubtitleEmbeddedFontLoader] 内：远端/无本地文件/无
  /// ffmpeg/无附件/解析失败一律返回空集，overlay 继续走 [_kSubtitleCjkFallback]，不崩不阻塞
  /// 播放（fire-and-forget）。
  Future<void> _maybeLoadEmbeddedSubtitleFonts(String videoPath) async {
    if (!_driver.hasDeviceVideoFile) return;
    if (!appModel.prefsRepo.videoRespectAssStyle) return;
    final Set<String> families = await _embeddedFontLoader.loadForVideo(
      videoPath,
    );
    if (!mounted || families.isEmpty) return;
    // 字体已进引擎；重建让字幕 overlay 按 cue.fontName 重解析并命中新注册的 family。
    _rebuild(() {});
  }

  /// Jimaku 搜索用的番名 query。能算出非空 query 时返回它，否则返回 null
  /// （= 字幕菜单不显示「自动获取字幕」入口）。
  ///
  /// - 本地视频（[_currentVideoPath] 非空）：用文件名解析出的 series（番名）。
  /// - 远端视频（[VideoPlaybackBackend.remote]，无本地文件名）：用 host 下发的标题
  ///   `_title ?? remoteInfo.title`（= host 库里的 VideoBook.title，本身就是番名/
  ///   系列名）。再过一道 [parseVideoFilename]，标题里带集数/扩展名时也能收敛成 series。
  String? _jimakuQuery() => _driver.subtitleRoute.searchQuery();

  /// 本机视频的 [_jimakuQuery]：文件名解析出的 series（番名）。
  String? _librarySubtitleSearchQuery() {
    final String? videoPath = _currentVideoPath;
    if (videoPath != null && videoPath.trim().isNotEmpty) {
      final String series = parseVideoFilename(
        p.basename(videoPath),
      ).series.trim();
      return series.isEmpty ? null : series;
    }
    return null;
  }

  /// 远端视频的 [_jimakuQuery]（无本地文件名）：host 下发的标题。
  String? _remoteSubtitleSearchQuery(RemoteVideoPlaybackBackend remote) {
    // BUG-2626：远端**合集**里的一集，标题是**分集**标题——在线视频源扩展给的就是
    // `Episode 1`（`AnimeSourceVideoClient._infoFor` 用 `episode.name`），番名在合集
    // 名里。之前一律拿标题去 [parseVideoFilename]，而它的裸集号规则只认两位数字，
    // `Episode 1` 收敛不掉就被整串当成番名搜，Jimaku 必然空手；`Episode 12` 更糟，
    // 会变成番名 `Episode`。
    //
    // 合集名只在来源声明「合集 = 作品」（[RemoteVideoCollectionIsWork]：在线源 /
    // 媒体服务器）时参与；互联 host 的合集是用户库里的任意合集（「待看」），host
    // 那边 `VideoBook.title` 本身就是番名，仍走标题路径。选词规则本身是纯函数
    // [remoteSubtitleSeriesQuery]（可单测）。
    //
    // 标题用后端的当前条目（[RemoteVideoPlaybackBackend.info]）而非 `widget.remoteInfo`——后者是首播那一集，
    // 换集后已陈旧。
    return remoteSubtitleSeriesQuery(
      collectionName: remote.info.collection?.collectionName,
      collectionIsWork:
          _backend.capability<RemoteVideoCollectionIsWork>() != null,
      title: _title ?? remote.info.title,
      parseFallbackSeries: (String title) => parseVideoFilename(title).series,
    );
  }

  /// 字幕检索要预填的集号；算不出来返回 null（= 输入框留空 = 列出全部版本，旧行为）。
  ///
  /// BUG-2626：这个值此前**没有任何注入口**，两条来路都恒空——本地视频的集号被
  /// [_jimakuQuery] 解析出来后整个丢掉，远端则连集号字段都没往下传。用户每次都得自己
  /// 数到第几集再手填。
  ///
  /// 取值按可靠度降序：
  /// 1. 远端来源自己报的集号（[RemoteVideoEpisodeNumber]，在线视频源扩展的
  ///    `episode_number`）——来源权威，不猜。
  /// 2. 本地文件名解析（[parseVideoFilename]，与剧集面板角标同一套规则）。
  ///
  /// 刻意**不**拿合集内的播放序（`sortIndex` / `_currentEpisode`）兜底：有特别篇/OVA
  /// 或不从第 1 集开始的季度时它与集号不等，填错的集号比留空更坏——留空只是多几条
  /// 候选，填错会把用户引到另一集的字幕上去。
  int? _jimakuEpisodeNumber() => _driver.subtitleRoute.searchEpisodeNumber();

  /// 远端视频的 [_jimakuEpisodeNumber]：来源自己报的集号，没有就不猜。
  int? _remoteSubtitleSearchEpisode(RemoteVideoPlaybackBackend remote) =>
      _backend.capability<RemoteVideoEpisodeNumber>()?.remoteVideoEpisodeNumber(
        remote.info.id,
      );

  /// 本机视频的 [_jimakuEpisodeNumber]：文件名解析。
  int? _librarySubtitleSearchEpisode() {
    final String? videoPath = _currentVideoPath;
    if (videoPath == null || videoPath.trim().isEmpty) return null;
    final int? episode = parseVideoFilename(p.basename(videoPath)).episode;
    return episode != null && episode > 0 ? episode : null;
  }

  /// 本机视频 [videoPath] 检索用的番名与季号：文件名写着季号（`S04E18` / `4th season -
  /// 18`）的照用，番名末尾的裸数字按刮削绑定核对。季号解析不出为 null——面板会再从番名/合集
  /// 名里的季度记号推断，这里不猜。
  Future<VideoSubtitleTerms> _librarySubtitleTerms(String videoPath) async {
    final LibrarySubtitleSeasonFacts facts =
        await _librarySubtitleSeasonFacts();
    return videoSubtitleTerms(
      videoPath,
      directorySeason: facts.directorySeason,
      bound: facts.bound,
    );
  }

  /// 本机视频在库里的目录季号与刮削绑定。读不到只是少了核对，照旧按文件名来（不挡住搜索）。
  Future<LibrarySubtitleSeasonFacts> _librarySubtitleSeasonFacts() =>
      librarySubtitleSeasonFacts(
        appModel.database,
        _activeBookUid,
        onReadFailed: (Exception error) => ErrorLogService.instance
            .logDiagnostic('VideoFushiPage._librarySubtitleSeasonFacts', error),
      );

  /// 远端视频的检索番名与季号：季号看来源给的标题（Jellyfin/Emby 单集标题拼了 `剧名 S04E18
  /// 集名`）。
  VideoSubtitleTerms? _remoteSubtitleTerms(RemoteVideoPlaybackBackend remote) {
    final String? query = _remoteSubtitleSearchQuery(remote);
    if (query == null) return null;
    final String title = remote.info.title;
    final VideoSubtitleTerms terms = videoSubtitleTermsOfTitle(title);
    return (
      series: query == parseVideoFilename(title).series ? terms.series : query,
      season: terms.season,
    );
  }

  /// 组装在线字幕检索的**身份种子**：优先用刮削早就存下的外部 ID 与日文原名，而不是
  /// 界面上的显示名（BUG-1842）。
  ///
  /// 根因背景：库里的显示名可能是中文译名（如「Re：从零开始的异世界生活 第四季 丧失篇」），
  /// 而 Jimaku 的条目名只有罗马音/英文/日文，AniList 也匹配不上这种「中文译名 + 季度 +
  /// 篇名」的长串——于是搜索必然空手而归，**尽管这个视频刮削过、库里明明存着它的 AniList
  /// ID 和日文原名**。有身份就别再去猜名字。
  ///
  /// 归属规则（`video_metadata_works` 的 CHECK 约束）：合集里的一集，元数据挂在**合集**上
  /// 而不是该集的 bookUid 上，故有 [VideoFushiPage.playlistCollectionId] 时必须走合集口，
  /// 否则恒查不到。读不到元数据一律降级为纯文本检索（= 旧行为），绝不因此挡住搜索。
  Future<SubtitleSearchSeed> _buildJimakuSeed(String fallbackTitle) async {
    // BUG-3199：媒体服务器的条目自带原名与外部 ID，显示名是服务器的译名。远端视频
    // 没有本地 DB 作品行，身份向服务器要。
    final RemoteVideoTitleIdentityFetch? remoteClient = _backend
        .capability<RemoteVideoTitleIdentityFetch>();
    final String? remoteId = _driver.sourceItemId;
    if (remoteClient != null && remoteId != null) {
      try {
        final RemoteVideoTitleIdentity? identity = await remoteClient
            .remoteVideoTitleIdentity(remoteId);
        if (identity != null) {
          return buildSubtitleSearchSeed(
            originalTitle: identity.originalTitle,
            metadataTitle: identity.title,
            displayTitle: fallbackTitle,
            collectionTitle: _playlistTitle,
            externalIds: identity.externalIds,
            isMovie: identity.isMovie,
          );
        }
      } on Object catch (error) {
        // 身份拿不到只是少了捷径，照旧按显示名搜（不挡住搜索）。
        ErrorLogService.instance.logDiagnostic(
          'VideoFushiPage._buildJimakuSeed.remote',
          error,
        );
      }
    }
    try {
      final FushiDatabase db = appModel.database;
      final int? collectionId = widget.playlistCollectionId;
      final VideoMetadataWorkRow? work = collectionId != null
          ? await db.resolveVideoMetadataWorkForCollection(collectionId)
          : await db.getVideoMetadataWorkByBook(_activeBookUid);
      final Map<String, String> externalIds = <String, String>{};
      if (work != null) {
        final List<VideoMetadataProviderIdentityRow> identities = await db
            .getVideoMetadataProviderIdentities(workId: work.id);
        for (final VideoMetadataProviderIdentityRow row in identities) {
          externalIds[row.provider.trim().toLowerCase()] = row.externalId;
        }
      }
      return buildSubtitleSearchSeed(
        originalTitle: work?.originalTitle,
        metadataTitle: work?.title,
        displayTitle: fallbackTitle,
        collectionTitle: _playlistTitle,
        externalIds: externalIds,
        isMovie: work?.mediaType == 'movie',
      );
    } on Object catch (error) {
      ErrorLogService.instance.logDiagnostic(
        'VideoFushiPage._buildJimakuSeed',
        error,
      );
      return buildSubtitleSearchSeed(
        displayTitle: fallbackTitle,
        collectionTitle: _playlistTitle,
      );
    }
  }

  /// 打开「自动获取字幕（Jimaku）」对话框：用番名（[_jimakuQuery]）搜 → 下载到
  /// `<appDocs>/video_subtitles/` → 应用。
  ///
  /// - 本地视频：构造外挂 [SubtitleSource] 经 [_selectSubtitleSource] 持久化链路应用。
  /// - 远端视频（[VideoPlaybackBackend.remote]）：没有本地 DB 行，按远端契约只在内存里应用，经
  ///   [_applyRemoteSubtitle]（与远端「本地导入字幕」同一不落 DB 的链路）。
  ///
  /// 真实拉取需有效 Jimaku API key + 联网（验证待用户）。
  /// 本集所属合集的成员（有序）；不在合集里 / 读不到 → null（工作台只给「本集」）。
  Future<SubtitleCollectionSpec?> _subtitleCollectionSpec() async {
    final int? collectionId = widget.playlistCollectionId;
    if (collectionId == null) return null;
    try {
      final MediaCollectionRow? collection = await widget.repo
          .getMediaCollectionById(collectionId);
      if (collection == null) return null;
      final List<VideoBookRow> members = await widget.repo.getCollectionVideos(
        collectionId,
      );
      if (members.isEmpty) return null;
      // 「当前季」= 正在播的这一集在面板分季里的季，与合集详情页季 tab 同口径；
      // 不用 [_librarySubtitleTerms]：它只认文件名里的显式季号，`Season 2/01.mkv`
      // 这类父目录写季号的集会被当成「不知道」。
      // 正在播的文件按逻辑路径认（列值解析成本机文本再比，本机解析不了的读成「没有」）。
      final StoredPath? playingPath = rootRegistry.toStoredNullable(
        _currentVideoPath,
      );
      VideoBookRow? playing;
      for (final VideoBookRow row in members) {
        if (row.bookUid == _activeBookUid ||
            (playingPath != null && row.videoPath == playingPath)) {
          playing = row;
          break;
        }
      }
      // 分季与合集详情页同口径（手动分栏 / 手动季集指定优先）。
      final Map<String, String> sectionKeys =
          await loadCollectionSubtitleSectionKeys(appModel.database, members);
      return SubtitleCollectionSpec(
        collection: collection,
        members: members,
        sectionKeys: sectionKeys,
        directorySeasons: await assignedDirectorySeasonsOf(
          appModel.database,
          members,
        ),
        initialSeason: playing == null
            ? null
            : subtitleCollectionSeasonOfMember(
                playing,
                sectionKeys: sectionKeys,
              ),
      );
    } on NativeLibraryUnavailableError {
      rethrow;
    } on Object catch (error) {
      ErrorLogService.instance.logDiagnostic(
        'VideoFushiPage._subtitleCollectionSpec',
        error,
      );
      return null;
    }
  }

  /// 打开全屏字幕工作台（本集作用域；本集在合集里时可切到「整个合集」批量配字幕）。
  /// 「本集」下载成功后把路径带回来当场应用。
  Future<void> _openSubtitleWorkbench(VideoPlayerController controller) async {
    final String? query = _jimakuQuery();
    if (query == null) return;
    // TODO-1236：经 AppPaths 解析（跟随桌面自定义数据根 → `<dataRoot>/documents/`
    // `video_subtitles`；默认根仍是平台 Documents），与 TODO-1226 迁移白名单一致。
    final String saveDir = (await AppPaths.videoSubtitlesDirectory()).path;
    if (!context.mounted) return;
    // 语言记忆按系列（番名）粒度：seriesKey = query 归一（小写 + trim），与
    // PreferencesRepository 的 map key 约定一致。打开时读上次语言、选中时写回。
    // 身份种子（外部 ID + 日文原名）；seriesKey 仍按原 query 算，免得预填词一换就把
    // 用户此前的语言记忆全对不上。
    final VideoSubtitleTerms? terms = await _driver.subtitleRoute.searchTerms();
    final String series = terms?.series ?? query;
    final SubtitleSearchSeed seed = await _buildJimakuSeed(series);
    final SubtitleCollectionSpec? collection = await _subtitleCollectionSpec();
    if (!context.mounted) return;
    // BUG-4496：「整个合集」批量下载只把字幕写进存储（本地 DB / 远端 prefs），本页
    // 的字幕列表与 cue 是开视频时读进内存的，不会自己变——当前集下好了字幕，列表
    // 仍是空的，要重开视频才有。工作台盖着本页期间不会换集，按打开时的当前集收下
    // 落到它的那条，关闭后与「本集」下载同一条链路登记并应用。批量途中关掉工作台
    // 时批量不取消、之后才落盘，那条按事件到达时直接应用（仍在同一集才应用）。
    final String workbenchBookUid = _activeBookUid;
    final WorkbenchCollectionPersistRouter collectionRouter =
        WorkbenchCollectionPersistRouter(
          workbenchBookUid: workbenchBookUid,
          applyLate: (String path) {
            if (!mounted ||
                _activeBookUid != workbenchBookUid ||
                !identical(_controller, controller)) {
              return;
            }
            unawaited(_applyDownloadedSubtitles(controller, <String>[path]));
          },
        );
    final List<String>? downloadedPaths = await SubtitleWorkbenchPage.open(
      context,
      host: AppSubtitleWorkbenchHost(appModel),
      saveDirectory: saveDir,
      episode: SubtitleEpisodeSearchSpec(
        initialQuery: seed.primaryQuery.isEmpty ? series : seed.primaryQuery,
        seriesKey: query.trim().toLowerCase(),
        seed: seed,
        // BUG-2626：预填当前集号（算不出就留空 = 列出全部，旧行为）。刮成电影的
        // 不预填：「Doraemon Movie 25」里的 25 是系列序号，不是集号。
        episode: seed.isMovie ? null : _jimakuEpisodeNumber(),
        season: terms?.season,
        // 本地视频才有指纹可算（远端流恒 null），OpenSubtitles 据此按文件哈希精确匹配。
        videoPath: _driver.onlineSubtitleVideoPath,
      ),
      collection: collection,
      onCollectionSubtitlePersisted: collectionRouter.onPersisted,
    );
    final String? collectionPathForCurrent = collectionRouter.close();
    // 工作台内含联网搜索/下载，会夺焦；关闭后把焦点还给 Video。
    _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
    final List<String> toApply = workbenchPathsToApply(
      episodePaths: downloadedPaths,
      collectionPathForCurrent: collectionPathForCurrent,
    );
    if (toApply.isEmpty || !context.mounted) return;
    await _applyDownloadedSubtitles(controller, toApply);
  }

  /// 在线下载的字幕落盘后：登记进字幕轨列表并把第一条应用为主字幕。字幕工作台
  /// 「本集」与手机遥控「在线搜索字幕」共用这一处。
  Future<void> _applyDownloadedSubtitles(
    VideoPlayerController controller,
    List<String> downloadedPaths,
  ) async {
    // 多选下载：**全部**登记进字幕轨列表，只把第一条（用户最先勾的那条）应用为
    // 当前字幕。其余就在轨列表里等着切——一次下 5 条却只有 1 条能找得到，等于
    // 另外 4 条白下了。
    for (final String extra in downloadedPaths.skip(1)) {
      _registerImportedSubtitleSource(extra);
    }
    await _driver.subtitleRoute.applyDownloaded(
      controller,
      downloadedPaths.first,
    );
  }

  /// 远端：在线下载的字幕档 [downloaded] 内存应用成主字幕（[_applyDownloadedSubtitles]）。
  Future<void> _applyDownloadedRemoteSubtitle(
    VideoPlayerController controller,
    String downloaded,
  ) async {
    // 远端：内存应用，不写本地 DB（_applyRemoteSubtitle 自带 cue 为空时的失败提示
    // + 成功 OSD），不叠加额外提示。
    // BUG-1861：先登记再应用——远端字幕轨列表原本没有承载本机档案的行，下完只改了
    // `_currentSubtitleSource`，用户看到字幕生效却在列表里找不到它（也就切不回来）。
    // 与本地分支一样**不**按应用成功门控：文件已经在盘上了，坏档也该列出来。
    _registerImportedSubtitleSource(downloaded);
    await _applyRemoteSubtitle(controller, downloaded);
  }

  /// 本机：在线下载的字幕档 [downloaded] 选成主字幕（[_applyDownloadedSubtitles]）。
  Future<void> _applyDownloadedLibrarySubtitle(
    VideoPlayerController controller,
    String downloaded,
  ) async {
    final SubtitleSource source = SubtitleSource.external(
      externalPath: downloaded,
      label: p.basename(downloaded),
    );
    final bool applied = await _selectSubtitleSource(controller, source);
    // BUG-1329：下载的新档当场并入字幕轨列表（用户就站在「字幕」分类里看着它）。**不**按
    // applied 门控：文件已经在盘上了，即使这次解析不出 cue（坏档/编码问题）也该列出来，
    // 否则用户下载完看不到任何东西、只能猜自己有没有下成功。
    _registerImportedSubtitleSource(downloaded);
    // 仅在字幕真被应用（解析出 cue）时报「已下载并应用」；cue 为空时
    // _selectSubtitleSource 已弹失败提示，不再叠加误导性的成功提示。
    if (applied && mounted) {
      _showOsd(t.video_jimaku_downloaded, severity: ToastSeverity.success);
    }
  }

  /// 弹系统文件选择器挑一个字幕文件（srt/ass/ssa/vtt）→ 经 [_importExternalSubtitle]
  /// 落盘并应用。FilePicker 会夺走视频键盘焦点，关闭后 [_focusOwnership] 归还。
  ///
  /// 反馈 0PZAhFd1RO：选到的是用户原始位置的文件（出处见 [PickedFilePath.isRealPath]）
  /// 时，顺带判断它所在文件夹是不是整季字幕文件夹，是就为本系列记住（见
  /// [_rememberSubtitleFolderFromPick]）。安卓 / iOS 系统选择器交回的是缓存副本，
  /// 不记——那边用字幕面板里的「字幕文件夹」入口直接指定文件夹。
  Future<void> _pickAndImportSubtitle(VideoPlayerController controller) async {
    final PickedFilePath? picked = await pickSystemFilePathDetailed(
      context: context,
      allowedExtensions: const <String>{'srt', 'vtt', 'ass', 'ssa'},
    );
    _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
    if (picked == null) return;
    final String? videoPath = _currentVideoPath;
    await _importExternalSubtitle(controller, picked.path);
    if (!picked.isRealPath || videoPath == null || !mounted) return;
    await _rememberSubtitleFolderFromPick(videoPath, picked.path);
  }

  /// 本集所属系列的字幕文件夹记忆键（合集优先，否则视频所在目录）。
  String _subtitleFolderSeriesKey(String videoPath) =>
      videoSubtitleFolderSeriesKey(
        collectionId: widget.playlistCollectionId,
        videoPath: videoPath,
      );

  /// 列出 [folder] 里的文件，按集号给 [videoPath] 挑字幕。文件夹读不到（被删 / 外接盘
  /// 没插 / 无权限）返回 null 并记诊断——本集照常走别的字幕来源，记忆不删（盘插回来
  /// 就又能用）。
  Future<SubtitleDirectoryMatch?> _matchSubtitleFolder(
    VideoSubtitleFolder folder,
    String videoPath,
  ) async {
    final List<String>? names = await _listSubtitleFolderNames(
      folder.directory,
    );
    if (names == null) return null;
    final LibrarySubtitleSeasonFacts facts =
        await _librarySubtitleSeasonFacts();
    return matchEpisodeSubtitleInDirectory(
      videoPath: videoPath,
      videoSeason: videoSubtitleTerms(
        videoPath,
        directorySeason: facts.directorySeason,
        bound: facts.bound,
      ).season,
      directorySeason: facts.directorySeason,
      fileNames: names,
      langCode: _subtitleLanguageTag,
      templateFileName: folder.templateFileName,
    );
  }

  /// [directory] 下的文件名（不递归）；读不到返回 null 并记诊断。async 列目录：字幕
  /// 文件夹常在网络盘 / 外接盘上，同步 stat 会冻结 UI isolate（BUG-3756 同理）。
  Future<List<String>?> _listSubtitleFolderNames(String directory) async {
    final List<String> names = <String>[];
    try {
      await for (final FileSystemEntity e in Directory(
        directory,
      ).list(followLinks: false)) {
        if (e is File) names.add(p.basename(e.path));
      }
    } on FileSystemException catch (error) {
      ErrorLogService.instance.logDiagnostic(
        'VideoFushiPage._listSubtitleFolderNames',
        error,
      );
      return null;
    }
    return names;
  }

  /// 用户从原始位置手选了字幕 [pickedPath] 后：它所在文件夹里有不止一集的字幕、且按
  /// 集号给本集挑出来的正是这一份，就为本系列记住这个文件夹（以这份为命名模板）。
  /// 两条都要成立——只有一集字幕的文件夹（下载目录里随手一份）、或集号对不上的文件夹
  /// 都不记，免得之后各集被误配。
  Future<void> _rememberSubtitleFolderFromPick(
    String videoPath,
    String pickedPath,
  ) async {
    final String directory = p.dirname(pickedPath);
    final String fileName = p.basename(pickedPath);
    final List<String>? names = await _listSubtitleFolderNames(directory);
    if (names == null || subtitleDirectoryEpisodeCount(names) < 2) return;
    final VideoSubtitleFolder folder = VideoSubtitleFolder(
      directory: directory,
      templateFileName: fileName,
    );
    final LibrarySubtitleSeasonFacts facts =
        await _librarySubtitleSeasonFacts();
    final SubtitleDirectoryMatch match = matchEpisodeSubtitleInDirectory(
      videoPath: videoPath,
      videoSeason: videoSubtitleTerms(
        videoPath,
        directorySeason: facts.directorySeason,
        bound: facts.bound,
      ).season,
      directorySeason: facts.directorySeason,
      fileNames: names,
      langCode: _subtitleLanguageTag,
      templateFileName: fileName,
    );
    if (match.fileName != fileName) return;
    final String key = _subtitleFolderSeriesKey(videoPath);
    final VideoSubtitleFolder? previous = appModel.prefsRepo
        .videoSubtitleFolder(key);
    await appModel.prefsRepo.setVideoSubtitleFolder(key, folder);
    if (!mounted) return;
    _rebuild(() {});
    if (previous?.directory != directory) {
      _showOsd(t.video_subtitle_folder_remembered);
    }
  }

  /// 字幕面板「字幕文件夹」入口：选一个文件夹 → 为本系列记住 → 当场按集号给本集挑
  /// 字幕并应用。安卓走 SAF 解析出真实路径（需全文件访问，见 [pickRealDirectoryPath]）。
  Future<void> _pickSubtitleFolder(VideoPlayerController controller) async {
    final String? videoPath = _currentVideoPath;
    if (videoPath == null) return;
    final String key = _subtitleFolderSeriesKey(videoPath);
    final VideoSubtitleFolder? previous = appModel.prefsRepo
        .videoSubtitleFolder(key);
    final String? directory = await pickRealDirectoryPath(
      context: context,
      appModel: appModel,
      dialogTitle: t.video_subtitle_folder_title,
      initialDirectory: previous?.directory,
    );
    _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
    if (directory == null || !mounted || _currentVideoPath != videoPath) return;
    // 换了文件夹，旧模板（上一个文件夹里的命名）不再适用。
    final VideoSubtitleFolder folder =
        previous != null && p.equals(previous.directory, directory)
        ? previous
        : VideoSubtitleFolder(directory: directory);
    await appModel.prefsRepo.setVideoSubtitleFolder(key, folder);
    if (!mounted) return;
    _rebuild(() {});
    await _applySubtitleFolderMatch(controller, folder, videoPath);
  }

  /// 按集号在 [folder] 里给本集挑字幕并应用；挑不出时如实说明原因（字幕仍可手选）。
  Future<void> _applySubtitleFolderMatch(
    VideoPlayerController controller,
    VideoSubtitleFolder folder,
    String videoPath,
  ) async {
    // 扫目录期间只记着用户最后一次开工，不领票：领票就作废了起播的自动字幕，没匹配到时它
    // 不会再回来。途中用户改选 / 关字幕，以他后来的为准。
    final VideoEpisodeSession session = _episodeSlot.current;
    final Object? lastChoice = session.choiceMark(
      VideoTrackLine.primarySubtitle,
    );
    final SubtitleDirectoryMatch? match = await _matchSubtitleFolder(
      folder,
      videoPath,
    );
    if (!mounted || _currentVideoPath != videoPath) return;
    final String? name = match?.fileName;
    if (name == null) {
      _showOsd(switch (match?.status) {
        null => t.video_subtitle_folder_unreadable,
        SubtitleDirectoryMatchStatus.noEpisodeNumber =>
          t.video_subtitle_folder_no_episode,
        SubtitleDirectoryMatchStatus.ambiguous =>
          t.video_subtitle_folder_ambiguous,
        SubtitleDirectoryMatchStatus.notFound ||
        SubtitleDirectoryMatchStatus.matched =>
          t.video_subtitle_folder_not_found,
      }, severity: ToastSeverity.warning);
      return;
    }
    if (!session.isEpisodeCurrent ||
        !identical(
          session.choiceMark(VideoTrackLine.primarySubtitle),
          lastChoice,
        )) {
      return;
    }
    final String path = p.join(folder.directory, name);
    final SubtitleSource source = SubtitleSource.external(
      externalPath: path,
      label: name,
    );
    await _selectSubtitleSource(controller, source);
    if (!mounted) return;
    _registerImportedSubtitleSource(path);
  }

  /// 忘掉本系列的字幕文件夹（已挂上的字幕不动）。
  Future<void> _clearSubtitleFolder() async {
    final String? videoPath = _currentVideoPath;
    if (videoPath == null) return;
    await appModel.prefsRepo.setVideoSubtitleFolder(
      _subtitleFolderSeriesKey(videoPath),
      null,
    );
    if (!mounted) return;
    _rebuild(() {});
    _showOsd(t.video_subtitle_folder_cleared);
  }

  /// 字幕面板里的「字幕文件夹」行：没记时提示用途，记了显示路径并给「清除」按钮；点行
  /// 选择 / 更改文件夹。只对本机视频（远端流没有本机文件夹可匹配）。
  Widget _subtitleFolderTile(VideoPlayerController controller) {
    final String? videoPath = _currentVideoPath;
    final VideoSubtitleFolder? folder = videoPath == null
        ? null
        : appModel.prefsRepo.videoSubtitleFolder(
            _subtitleFolderSeriesKey(videoPath),
          );
    return FushiListTileControl(
      key: const ValueKey<String>('video-subtitle-folder'),
      leading: const FushiIcon(Icons.folder_open_outlined),
      title: Text(
        folder == null
            ? t.video_subtitle_folder_title
            : t.video_subtitle_folder_change,
      ),
      subtitle: Text(
        folder?.directory ?? t.video_subtitle_folder_hint,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: folder == null
          ? null
          : FushiIconButtonControl(
              key: const ValueKey<String>('video-subtitle-folder-clear'),
              tooltip: t.video_subtitle_folder_clear,
              icon: const FushiIcon(Icons.close),
              onPressed: _subtitleLoadingShown
                  ? null
                  : () => unawaited(_clearSubtitleFolder()),
            ),
      enabled: !_subtitleLoadingShown,
      onTap: _subtitleLoadingShown
          ? null
          : () => unawaited(_pickSubtitleFolder(controller)),
    );
  }

  /// 远端模式：弹文件选择器挑字幕 → 直接在内存里应用到当前流（不拷盘、不持久化）。
  Future<void> _pickAndImportRemoteSubtitle(
    VideoPlayerController controller,
  ) async {
    final String? path = await pickSystemFilePath(
      context: context,
      allowedExtensions: const <String>{'srt', 'vtt', 'ass', 'ssa'},
    );
    _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
    if (path == null) return;
    await _importRemoteSubtitleFile(controller, path);
  }

  /// 远端模式按路径导入主字幕（文件选择器与桌面 CLI `video sub-import` 共用）：
  /// 拷进字幕目录 → 并入字幕轨列表 → 内存应用并按集持久化 → 同步到互联 host。
  /// 返回是否真的应用上了。
  Future<bool> _importRemoteSubtitleFile(
    VideoPlayerController controller,
    String path,
  ) async {
    if (subtitleFormatForPath(path) == null) {
      _showOsd(
        t.video_subtitle_import_unsupported,
        severity: ToastSeverity.error,
      );
      return false;
    }
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.primarySubtitle,
    );
    // 复制到 video_subtitles/ 持久目录再应用：远端选择按文件路径持久化（见
    // _applyRemoteSubtitle），见 [_copyImportedSubtitleIntoLibrary]。
    final ImportedVideoSubtitle? imported =
        await _copyImportedSubtitleIntoLibrary(
          path,
          inUse: _subtitleFilesOf(_currentSecondarySubtitleSource),
        );
    if (imported == null) return false;
    final String applyPath = imported.path!;
    // BUG-1861：与远端 Jimaku 下载同理，导入的档案要在字幕轨列表里有自己的行。
    _registerImportedSubtitleSource(applyPath);
    final bool applied = await _applyRemoteSubtitle(
      controller,
      applyPath,
      choice: choice,
      importedCues: imported.result.cues,
    );
    // 用户给远端视频导入的字幕同步到 host，成为这一集在所有设备上的默认字幕。
    if (applied) await _uploadRemoteSubtitleToHost(applyPath);
    return applied;
  }

  /// 互联 host 上当前远端视频的定位：`(后端, 视频 id, host 集下标)`。合集连播的成员各是
  /// 独立单视频（集下标恒 0，与 [_loadRemoteEpisode] 同口径）；非互联远端（媒体服务器 /
  /// 在线源 / 直链）返回 null——那些后端没有「host 本地裁音频」「收字幕」的端点。
  /// 同步路径用（读当前一程）；异步路径 await 之后用 [_remoteHostVideoTargetOf]。
  InterconnectHostVideoTarget? _remoteHostVideoTarget() =>
      _remoteHostVideoTargetOf(_episodeSlot.current);

  /// [session] 这一程在 host 上的定位（同 [_remoteHostVideoTarget]，钉在这一程上）。
  /// host 集序号只有一处来源：这一程的身份（与取流同一份）。
  InterconnectHostVideoTarget? _remoteHostVideoTargetOf(
    VideoEpisodeSession session,
  ) => _driver.hostVideoTargetOf(session);

  /// 远端原盘会话（盘在互联 host 上，本机没有文件）里当前 title 在 host 上的定位
  /// （[RemoteDiscMenuSource.hostTitleFor]：host 库里有这条 title 的行就是它，没有就用
  /// 同盘一行当锚点、带相对盘根的 title 路径）。不在远端原盘会话、title 还没就绪（盘菜单
  /// 在前台 / 还没绑定）、或定位不到（共享里没有同类行可当锚点）时为 null。DVD title 也走
  /// 这里：host 经 `dvdvideo` demuxer 按 title 读（[RemoteDiscHostTitle.readsDvd]）。
  RemoteDiscHostTitle? _remoteDiscHostTitle() {
    final RemoteDiscMenuSource? source = _driver.discSource;
    final VideoPlayerController? controller = _controller;
    if (source == null ||
        controller == null ||
        !controller.isRemoteDiscSession ||
        _discLearningBlocked) {
      return null;
    }
    final String? path = controller.selectedDiscPlaylistPath;
    if (path == null) return null;
    final bool dvd = isDvdTitlePath(path);
    if (!dvd && !isBlurayPlaylistPath(path)) return null;
    // 多角度 title 按正在播的角度交给 host（角度成员路径：蓝光 `00001.a2.mpls`、DVD
    // `TITLE_03.a2.dvdtitle`）；角度还没报上来时与本机抽取同口径，不定位。
    final String? member = discExtractionPathForAngle(
      path,
      angle: controller.discNavigationState?.angle ?? -1,
      dvd: dvd,
    );
    return member == null ? null : source.hostTitleFor(member);
  }

  /// 把远端视频上用户导入 / 重定时得到的字幕 [path] 上传到互联 host，设为该集默认
  /// 字幕（host 让位旧 sidecar，见 `VideoSubtitleDefaultHost`）。本机的应用与持久化
  /// 已经完成，上传失败只提示、不回滚。host 播放列表的第 N 集带集下标，host 落到那一集
  /// 文件旁；老 host 不认集下标时 backend 不上传（见 `putRemoteVideoSubtitleAsDefault`）。
  ///
  /// 设置「导入的字幕自动上传到服务端」（`video_subtitle_auto_upload_to_host`）关掉
  /// 时直接返回：不发请求、不提示，字幕只在本机生效——上传会改掉所有 peer 在这一
  /// 集看到的默认字幕。
  Future<void> _uploadRemoteSubtitleToHost(String path) async {
    if (!appModel.prefsRepo.videoSubtitleAutoUploadToHost) return;
    final InterconnectHostVideoTarget? target = _remoteHostVideoTarget();
    if (target == null) return;
    final (
      InterconnectSyncBackend backend,
      String id,
      HostEpisodeIndex episode,
    ) = target;
    final String? suffix = defaultSidecarSubtitleSuffix(
      p.extension(path),
      langCode: _subtitleLanguageTag,
    );
    if (suffix == null) return;
    // BUG-2728：老 host 不认「设为默认」，会按 [suffix] 覆盖它同名的旧字幕且不留
    // 备份——backend 先看 host 能力位，不支持就不上传，字幕只留本机。只有 host 确认
    // 按新语义落盘（回了实际后缀）才提示「已设为默认」。
    RemoteSubtitleDefaultUpload? result;
    try {
      result = await backend.putRemoteVideoSubtitleAsDefault(
        id,
        File(path),
        suffix: suffix,
        episodeIndex: episode,
      );
    } catch (e, st) {
      ErrorLogService.instance.log('video.uploadRemoteSubtitle', e, st);
      result = null;
    }
    if (!mounted) return;
    switch (result) {
      case RemoteSubtitleDefaultUpload.applied:
        _showOsd(
          t.video_subtitle_host_upload_done,
          severity: ToastSeverity.success,
        );
      case RemoteSubtitleDefaultUpload.hostUnsupported:
        _showOsd(
          t.video_subtitle_host_upload_unsupported,
          severity: ToastSeverity.warning,
        );
      case null:
        _showOsd(
          t.video_subtitle_host_upload_failed,
          severity: ToastSeverity.warning,
        );
    }
  }

  /// 远端模式：把 [path] 字幕文件解析成 cue 并切到 overlay（仅内存，不写本地 DB）。
  /// 解析空 cue（坏字幕 / 图形轨）时诚实告知失败、不切换。返回是否真的切换了。
  ///
  /// [choice] 是这次选择的票：先要下载 / 复制才有 [path] 的入口在开工时领，期间用户另选 /
  /// 关字幕就作废；缺省此刻领。它跨同一集的重载有效，断流恢复途中选的照样算数。
  Future<bool> _applyRemoteSubtitle(
    VideoPlayerController controller,
    String path, {
    VideoTrackChoice? choice,
    List<AudioCue>? importedCues,
    String? selectedSource,
    String? label,
    Future<bool> Function()? onEmptyCues,
    VideoSubtitlePickOrigin origin = VideoSubtitlePickOrigin.player,
  }) async {
    final VideoTrackChoice selection =
        choice ?? _episodeSlot.chooseTrack(VideoTrackLine.primarySubtitle);
    final VideoEpisodeSession loadSeq = selection.session;
    final String displayLabel = label ?? p.basename(path);
    _showSubtitleLoadingOverlay(origin: origin);
    final List<AudioCue> cues;
    try {
      cues =
          importedCues ?? await _loadExternalSubtitleCues(path, _activeBookUid);
    } finally {
      _hideSubtitleLoadingOverlay();
    }
    // 解析期间断流恢复续了一程仍是这一集：用户的选择照样算数；期间另选了别的就作废。
    if (!mounted ||
        !identical(_controller, controller) ||
        !selection.isCurrent) {
      return false;
    }
    if (cues.isEmpty) {
      if (onEmptyCues != null && await onEmptyCues()) return true;
      if (!mounted || !selection.isCurrent) return false;
      _showOsd(
        t.video_subtitle_load_failed(label: displayLabel),
        severity: ToastSeverity.error,
      );
      return false;
    }
    // 原盘会话（远端原盘）：Fushi 的字幕接管这一 title 的字幕选择，盘的 VM 不再改它。
    controller.claimDiscTrackOwnership();
    controller.setCues(cues);
    final String source = selectedSource ?? path;
    // 占槽、选择态、记忆同一刻落定，再等原生：正在进行的换流重绑据它让位
    // （[_rebindPlayerPrimarySubtitle]），原生往返途中另选 / 换集也不会漏记或记错。
    selection.land();
    loadSeq.state.playerBoundPrimarySource = null;
    _rebuild(() => _currentSubtitleSource = source);
    // 持久化用户为该集的字幕选择（根因修复：远端字幕原本只进内存、退出即丢；远端原盘
    // 会话的 title 没有可记忆的集身份，它的存取策略只在内存）。本地已下载/导入的字幕文件
    // 路径（Jimaku 落 video_subtitles/、导入亦复制到该目录）可在重进时按路径重放；
    // embedded:<n> 等非文件源退出后落回 host 默认，不阻塞当前应用。合集连播下按当前成员
    // id 记忆字幕选择（键 = (成员 id, 0)），与 _loadRemoteEpisode 读取端同源；
    // 单视频/host-playlist 沿用 (_activeBookUid, _currentEpisode)。
    _rememberPrimarySubtitle(
      _progressKeyOf(loadSeq),
      SubtitleTrackRef.parse(source),
    );
    await controller.selectSubtitleTrack(SubtitleTrack.no());
    if (!mounted || !identical(_controller, controller) || !selection.holds) {
      return false;
    }
    _showOsd(t.video_subtitle_switched(label: displayLabel));
    return true;
  }

  String _remoteEmbeddedSubtitleSource(
    RemoteVideoEmbeddedSubtitleTrack track,
  ) => SubtitleTrackEmbedded(track.streamIndex).persisted;

  String _remoteEmbeddedSubtitleLabel(RemoteVideoEmbeddedSubtitleTrack track) {
    final List<String> parts = <String>[
      if ((track.language ?? '').isNotEmpty) track.language!,
      if ((track.title ?? '').isNotEmpty) track.title!,
      track.codec,
    ];
    // 外挂文件轨（在线源扩展的字幕链接、媒体服务器的外挂字幕）不在容器里，冠
    // 「Embedded N」是误导；一集常有七八条轨，语言标签本身就是用户要挑的东西。
    if (track.isExternalFile) return parts.join(' / ');
    return 'Embedded ${track.streamIndex}: ${parts.join(' / ')}';
  }

  /// 远端图形轨（PGS / VobSub / DVB）能不能选：它得在 libmpv 正在 demux 的流里——
  /// 原始容器直出（转码 HLS 不带轨）、且不是外挂文件。选中后交给 libmpv 自绘，逐句
  /// 时间表照样有（边播边记 + host 整轨 / 网络流抽取，见
  /// [VideoPlayerController.selectEmbeddedGraphicTrack]）。
  bool _remoteGraphicTrackSelectable(RemoteVideoEmbeddedSubtitleTrack track) =>
      !track.isText &&
      !track.isExternalFile &&
      _episode.remoteStreamIsOriginalContainer;

  bool _remoteEmbeddedTrackSelectable(RemoteVideoEmbeddedSubtitleTrack track) =>
      track.isText || _remoteGraphicTrackSelectable(track);

  Future<void> _applyRemoteEmbeddedSubtitle(
    VideoSubtitleSourceProvider sources,
    VideoPlayerController controller,
    RemoteVideoEmbeddedSubtitleTrack track, {
    VideoSubtitlePickOrigin origin = VideoSubtitlePickOrigin.player,
  }) async {
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.primarySubtitle,
    );
    final VideoEpisodeSession session = choice.session;
    if (!track.isText) {
      // 图形轨没有文字可下：直接交给 libmpv 渲染（流里就有这条轨）。
      final bool shown = await _showRemoteGraphicTrackViaPlayer(
        sources,
        controller,
        track,
        ticket: choice,
        source: _remoteEmbeddedSubtitleSource(track),
        label: _remoteEmbeddedSubtitleLabel(track),
      );
      if (shown || !mounted || !choice.isCurrent) return;
      _showOsd(
        t.video_subtitle_import_unsupported,
        severity: ToastSeverity.error,
      );
      return;
    }
    // 必须是**当前集**（合集连播切集后 widget.remoteInfo 仍是打开播放页时那一集）：
    // 此前这里用 widget.remoteInfo，切到第 2 集再选内嵌轨，下载的是第 1 集的同号轨
    // ——字幕与画面对不上，用户看到的就是「选了 srt 轨没反应 / 不对」。副字幕的同款
    // 函数早已按当前集取，主字幕漏改。
    final String label = _remoteEmbeddedSubtitleLabel(track);
    final String source = _remoteEmbeddedSubtitleSource(track);
    // 下载失败（服务器 404 / 500、兼容层不支持字幕端点、断网）此前直接从
    // `unawaited` 里逃逸：没有 OSD、没有日志，用户只看到「点了没反应」。
    final File subtitle;
    try {
      subtitle = await sources.extractEmbeddedTrack(
        session.identity,
        streamIndex: track.streamIndex,
        tag: '',
        fileName: track.fileName,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('VideoFushi.remoteSubtitle', e, stack);
      if (!mounted || !choice.isCurrent) return;
      // BUG-2590：服务器抽不出该轨（兼容层没有字幕端点 → 404）但直出的是原始
      // 容器，这条轨就在 libmpv 正在 demux 的流里：让 libmpv 只解码、把文本回流成
      // 可点 cue（BUG-2648）；流不是原始容器 / 轨未就绪才按下载失败提示。
      final bool shown = await _showRemoteEmbeddedTrackViaPlayer(
        controller,
        track,
        ticket: choice,
        source: source,
        label: label,
      );
      if (shown || !mounted || !choice.isCurrent) return;
      _showOsd(
        t.video_subtitle_load_failed(label: label),
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted || !choice.isCurrent) return;
    await _applyRemoteSubtitle(
      controller,
      subtitle.path,
      choice: choice,
      selectedSource: source,
      label: label,
      origin: origin,
      // 外挂文件轨下载到了却解析不出 cue：先别报失败，交给 libmpv 原格式再读一次。
      // 读的是刚下好的本地文件（BUG-3260）：下载可能是 DeliveryUrl 失效后回落到手拼
      // 端点才成功的，轨的 url 仍是那条失效的 DeliveryUrl。
      onEmptyCues: track.isExternalFile
          ? () => _showRemoteEmbeddedTrackViaPlayer(
              controller,
              track.copyWith(url: subtitle.path),
              ticket: choice,
              source: source,
              label: label,
            )
          : null,
    );
  }

  // ── BUG-2590 / 2648 远端直出容器的内嵌文本轨：libmpv 解码回流 ────────────────
  //
  // 媒体服务器兼容层（飞牛、「UHD Media Server」等自研 Emby 兼容层）没有
  // `/Videos/…/Subtitles/…/Stream` 抽取端点（nginx 404），PlaybackInfo 也如实标
  // `SupportsExternalStream=false`；但 DirectPlay 送来的就是原始 mkv，文本轨在流里。
  // 把轨交给 libmpv 解码但不画（BUG-2648）：它本来就在 demux 这条流，`sub-text`
  // 回流成 cue 进可点 overlay——瞬时、零额外流量、可逐字查词，字幕列表边播边累积。
  // 此前是 libmpv 自绘（与图形轨 BUG-122 同一降级），字画进画面、点不了、列表为空。
  // 有意**不**在后台用 ffmpeg 把流再读一遍抽成 cue：那等于把整集流量翻倍（用户
  // 2026-09-19 拍板不要）。

  /// 按流号找 [session] 那一集的远端内嵌轨（恢复路径只持久化了 `embedded:<n>` 的 n）。
  RemoteVideoEmbeddedSubtitleTrack? _remoteEmbeddedTrackByStreamIndex(
    VideoEpisodeSession session,
    int streamIndex,
  ) {
    for (final RemoteVideoEmbeddedSubtitleTrack track
        in session.state.remoteEmbeddedSubtitleTracks) {
      if (track.streamIndex == streamIndex) return track;
    }
    return null;
  }

  /// 把远端直出容器里的文本轨交给 libmpv 解码、文本回流成可点 cue
  /// （[VideoPlayerController.selectEmbeddedTextTrackViaPlayer]），选中即持久化选择、
  /// OSD 说明字幕随播放逐句出现（没播到的句子不会预先出现在列表里）。
  ///
  /// 返回 false = 流不是原始容器（转码 HLS 不带轨）/ 轨本来就是外挂文件、不在流里
  /// （[RemoteVideoEmbeddedSubtitleTrack.isExternalFile]）/ 轨未就绪 / 序号越界，调用方
  /// 按下载失败提示。
  ///
  /// [ticket] 是谁在选：用户那次选择的票，或这次载入的恢复票；null = 换流后把原来的接
  /// 回去。只有用户的选择才写记忆——起播按「app 偏好 > 服务器默认标记」自动挑中的轨（反馈
  /// wCQIR4Pvz9）写了就固化成「用户选择」，之后改偏好也不再生效；恢复记住的选择则本来就
  /// 在记忆里。
  Future<bool> _showRemoteEmbeddedTrackViaPlayer(
    VideoPlayerController controller,
    RemoteVideoEmbeddedSubtitleTrack track, {
    required VideoTrackTicket? ticket,
    required String source,
    required String label,
  }) async {
    // 外挂文件轨（BUG-3191，Emby 的外挂 ASS 等）不在流里，但它有自己的取流地址：本端下载 /
    // 解析不出时把原格式交给 libmpv 读（libass 认的写法比本仓解析器宽得多），文本照样回流成
    // 可点 cue。
    final String url = track.url ?? '';
    if (track.isExternalFile && url.isEmpty) return false;
    final VideoEpisodeSession seq = ticket?.session ?? _episodeSlot.current;
    Future<bool> select(SubtitleTrackPick pick) async {
      if (track.isExternalFile) {
        return controller.selectExternalTextSubtitleViaPlayer(url, pick: pick);
      }
      if (!seq.state.remoteStreamIsOriginalContainer) return false;
      return controller.selectEmbeddedTextTrackViaPlayer(
        track.containerTrackOrdinal ?? track.streamIndex,
        pick: pick,
      );
    }

    if (ticket == null) return select(_rebindPick(source));
    if (!await _selectOnLiveStream(controller, ticket, select)) return false;
    if (!_settlePlayerSubtitle(ticket, source)) return true;
    // 记下实际读成的地址：断流热恢复要重绑这条轨时照用。
    if (track.isExternalFile) seq.state.notePlayerBoundSubtitle(track);
    if (ticket is VideoTrackChoice) {
      _rememberPrimarySubtitle(
        _progressKeyOf(seq),
        SubtitleTrackRef.parse(source),
      );
    }
    _showOsd(t.video_subtitle_remote_player_decoded(label: label));
    return true;
  }

  /// 远端直出容器里的**图形**轨（PGS / VobSub / DVB）交给 libmpv 自绘
  /// （[VideoPlayerController.selectEmbeddedGraphicTrack]），用户选中即持久化选择
  /// （[ticket] 见 [_showRemoteEmbeddedTrackViaPlayer]；起播沿用兄弟成员来的轨不记，
  /// BUG-5464）。
  ///
  /// 逐句时间表照样有：边播边记恒开；整轨来源——互联 host 回传它抽好的整轨（client
  /// 不读整片，[buildRemoteGraphicSubtitleTimingInput]），其它来源（媒体服务器 / URL
  /// 流）由播放器按当前流地址 + 请求头抽取。暂停 OCR 查词 / 制卡据此锚句。
  ///
  /// 返回 false = 轨不可选（[_remoteGraphicTrackSelectable]）/ 轨未就绪 / 序号越界。
  Future<bool> _showRemoteGraphicTrackViaPlayer(
    VideoSubtitleSourceProvider sources,
    VideoPlayerController controller,
    RemoteVideoEmbeddedSubtitleTrack track, {
    required VideoTrackTicket? ticket,
    required String source,
    required String label,
  }) async {
    if (!_remoteGraphicTrackSelectable(track)) return false;
    final VideoEpisodeSession seq = ticket?.session ?? _episodeSlot.current;
    final int ordinal = track.containerTrackOrdinal ?? track.streamIndex;
    Future<bool> select(SubtitleTrackPick pick) async =>
        seq.state.remoteStreamIsOriginalContainer &&
        await controller.selectEmbeddedGraphicTrack(
          ordinal,
          pick: pick,
          timingInput: sources.graphicTrackTiming(
            seq.identity,
            track,
            containerOrdinal: ordinal,
          ),
        );
    if (ticket == null) return select(_rebindPick(source));
    if (!await _selectOnLiveStream(controller, ticket, select)) return false;
    if (!_settlePlayerSubtitle(ticket, source)) return true;
    if (ticket is VideoTrackChoice) {
      _rememberPrimarySubtitle(
        _progressKeyOf(seq),
        SubtitleTrackRef.parse(source),
      );
    }
    // 图形轨只能当画面渲染、逐字查词要暂停 OCR——是降级而非成功，配色与本地一致。
    _showOsd(
      t.video_subtitle_graphic_shown(label: label),
      severity: ToastSeverity.warning,
    );
    return true;
  }

  /// 换流后把原来的主字幕 [source] 接回去的让位判据：此刻选着的还是它才接。
  SubtitleTrackPick _rebindPick(String source) => SubtitleTrackPick.background(
    stillSelected: () => _currentSubtitleSource == source,
  );

  /// 按有票的选择 [ticket]（用户的，或起播恢复）把一条轨交给播放器，返回真选上了没有。
  ///
  /// 这一集还没有哪条流打开过（换集的载入途中）时先等它打开：播放器里还是上一集的流。
  ///
  /// [select] 说「没选上」时，那条流可能只是在等轨表的途中被同一集的换流（断流恢复 / 切档）
  /// 顶掉了、或新流还没打开：在新流上再选一次，以那次的结果为准。期间另选 / 关了字幕、换了
  /// 集就不再选。
  Future<bool> _selectOnLiveStream(
    VideoPlayerController controller,
    VideoTrackTicket ticket,
    Future<bool> Function(SubtitleTrackPick pick) select,
  ) async {
    final VideoEpisodeState episode = ticket.session.state;
    final Future<bool>? opening = episode.streamOpened
        ? null
        : episode.streamSwapped;
    if (opening != null && (!await opening || !mounted || !ticket.isCurrent)) {
      return false;
    }
    while (true) {
      final int load = controller.loadGeneration;
      if (await select(SubtitleTrackPick.ticketed(ticket))) return true;
      if (!mounted || !ticket.isCurrent) return false;
      final Future<bool>? swapped = episode.streamSwapped;
      if (swapped != null) {
        if (!await swapped || !mounted || !ticket.isCurrent) return false;
      } else if (controller.loadGeneration == load) {
        return false;
      }
    }
  }

  /// 主字幕已由 libmpv 的轨 [source] 承担：落定选择态，返回调用方是否接着记忆 / 提示。
  /// 选上之后别的选择又占了槽、换了集则以后一次为准。
  bool _settlePlayerSubtitle(VideoTrackTicket ticket, String source) {
    if (!mounted || !ticket.holds) return false;
    ticket.session.state.playerBoundPrimarySource = source;
    _rebuild(() => _currentSubtitleSource = source);
    return true;
  }

  /// 同一集保留字幕地换了一条流（断流恢复 / 切画质档）：旧容器里的 libmpv 选轨随旧流没了，
  /// 把**此刻选着的**主字幕重新交给它。本端 cue 的字幕留在控制器里，不用动。
  ///
  /// 这不是用户在选字幕：不弹 OSD、不改也不重写记住的选择；期间用户换 / 关字幕就让位。
  /// 图形轨一律重绑：它没有自己的 cue，不在 libmpv 渲染只可能是整轨转文字正把半截识别结果
  /// 喂进 overlay，而那个任务换流时已取消。外挂文件轨沿用上次读成的本地档，服务器给的 url
  /// 可能是失效的 DeliveryUrl（BUG-3260）。
  Future<void> _rebindPlayerPrimarySubtitle(
    VideoPlayerController controller,
    VideoEpisodeSession session,
  ) async {
    final VideoEpisodeState episode = session.state;
    final String? source = _currentSubtitleSource;
    final SubtitleTrackRef? ref = SubtitleTrackRef.parse(source);
    final VideoPlaybackBackend backend = _backend;
    if (source == null ||
        ref is! SubtitleTrackEmbedded ||
        backend is! RemoteVideoPlaybackBackend) {
      return;
    }
    final RemoteVideoEmbeddedSubtitleTrack? listed =
        _remoteEmbeddedTrackByStreamIndex(session, ref.streamIndex);
    if (listed == null ||
        (listed.isText && source != episode.playerBoundPrimarySource)) {
      return;
    }
    final RemoteVideoEmbeddedSubtitleTrack track = episode
        .playerBoundSubtitleTrack(listed);
    final String label = _remoteEmbeddedSubtitleLabel(track);
    if (track.isText) {
      await _showRemoteEmbeddedTrackViaPlayer(
        controller,
        track,
        ticket: null,
        source: source,
        label: label,
      );
    } else {
      await _showRemoteGraphicTrackViaPlayer(
        backend.subtitleSources,
        controller,
        track,
        ticket: null,
        source: source,
        label: label,
      );
    }
  }

  /// 远端模式：关闭字幕（清空 cue overlay + 关 libmpv 字幕轨；仅内存，不写本地 DB）。
  Future<void> _clearRemoteSubtitle(VideoPlayerController controller) async {
    // 还在下载 / 复制的那次选择随开工作废（完成时不再把字幕挂回来）。
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.primarySubtitle,
    );
    final VideoEpisodeSession session = choice.session;
    controller.setCues(const <AudioCue>[]);
    choice.land();
    // TODO-1307：用户显式关字幕后，字幕后置解析完成也不再自动抢占应用（尊重用户选择，
    // 见 [_resolveDeferredYoutubeCaptions]）；仍回填 cue 使「YouTube 字幕」行可再手选。
    session.state.remoteSubtitleUserDismissed = true;
    session.state.playerBoundPrimarySource = null;
    // 选择先落定再等原生：正在进行的换流重绑据它让位（[_rebindPlayerPrimarySubtitle]）。
    _rebuild(() => _currentSubtitleSource = null);
    // 持久化「显式关闭」（off: 哨兵）：重进 _loadRemoteEpisode 时保持关闭，不再自动加载
    // host 默认字幕（否则用户每次进影片都要重新关一遍）。
    _rememberPrimarySubtitle(_progressKeyOf(session), const SubtitleTrackOff());
    await controller.selectSubtitleTrack(SubtitleTrack.no());
  }

  // ── TODO-2837 远端副字幕（互联完整支持批次）────────────────────────────────
  // 副字幕是 Flutter overlay 副层纯 cue 流（TODO-1312，不依赖本地 mpv 轨），远端
  // 完全可支持：host sidecar / host 内嵌轨（抽取下载）/ 本地字幕文件三类源，全部
  // 归一成「本地字幕文件 → cue → setSecondaryCues」。来源与独立调轴按远端 uid 落
  // 本地 prefs（副字幕轨是本机自选的，host 不参与同步）。

  /// 远端模式：把 [path] 字幕文件解析成 cue 挂**副字幕** overlay 副层，并按远端
  /// uid 持久化来源（与主字幕 [_applyRemoteSubtitle] 同款链路，仅落点不同）。
  Future<void> _applyRemoteSecondarySubtitle(
    VideoPlayerController controller,
    String path, {
    VideoTrackChoice? choice,
    List<AudioCue>? importedCues,
    String? selectedSource,
    String? label,
  }) async {
    final VideoTrackChoice selection =
        choice ?? _episodeSlot.chooseTrack(VideoTrackLine.secondarySubtitle);
    final String displayLabel = label ?? p.basename(path);
    // 副字幕只在播放器侧选（见 [_selectSecondarySubtitleSource]）。
    _showSubtitleLoadingOverlay(origin: VideoSubtitlePickOrigin.player);
    final List<AudioCue> cues;
    try {
      cues =
          importedCues ?? await _loadExternalSubtitleCues(path, _activeBookUid);
    } finally {
      _hideSubtitleLoadingOverlay();
    }
    if (!mounted ||
        !identical(_controller, controller) ||
        !selection.isCurrent) {
      return;
    }
    if (cues.isEmpty) {
      _showOsd(
        t.video_subtitle_load_failed(label: displayLabel),
        severity: ToastSeverity.error,
      );
      return;
    }
    controller.setSecondaryCues(cues);
    selection.land();
    final String source = selectedSource ?? path;
    _rebuild(() => _currentSecondarySubtitleSource = source);
    // 带戳值 + 上报 host（播放偏好同步泛化批，落点见后端的字幕存取策略）：
    // `embedded:<n>` 对端可直接重放；本地文件路径对端文件不存在时恢复侧自然跳过。
    _rememberSecondarySubtitle(
      _progressKeyOf(selection.session),
      SubtitleTrackRef.parse(source),
    );
    _showOsd(t.video_subtitle_switched(label: displayLabel));
  }

  /// 远端模式：host 内嵌轨作**副字幕**——向 host 抽取下载后挂副层（与主字幕
  /// [_applyRemoteEmbeddedSubtitle] 同端点）。
  Future<void> _applyRemoteEmbeddedSecondarySubtitle(
    VideoSubtitleSourceProvider sources,
    VideoPlayerController controller,
    RemoteVideoEmbeddedSubtitleTrack track,
  ) async {
    if (!track.isText) {
      _showOsd(
        t.video_subtitle_import_unsupported,
        severity: ToastSeverity.error,
      );
      return;
    }
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.secondarySubtitle,
    );
    final VideoEpisodeSession session = choice.session;
    final String label = _remoteEmbeddedSubtitleLabel(track);
    final File subtitle;
    try {
      subtitle = await sources.extractEmbeddedTrack(
        session.identity,
        streamIndex: track.streamIndex,
        tag: '_sec${track.streamIndex}',
        fileName: track.fileName,
      );
    } catch (e, stack) {
      ErrorLogService.instance.log('VideoFushi.remoteSubtitle', e, stack);
      if (!mounted || !choice.isCurrent) return;
      // 与主字幕同一条回落（BUG-2590 / 2648）：兼容层 Emby 没有字幕抽取端点，但直出的
      // 原始容器里就有这条轨——交给 libmpv 副轨槽只解码不画、回流成副 cue。此前副字幕
      // 没有这条回落，主字幕能用、副字幕一选就「加载失败」。
      final bool shown = await _showRemoteEmbeddedSecondaryTrackViaPlayer(
        controller,
        track,
        choice: choice,
        label: label,
      );
      if (shown || !mounted || !choice.isCurrent) return;
      _showOsd(
        t.video_subtitle_load_failed(label: label),
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!mounted || !choice.isCurrent) return;
    await _applyRemoteSecondarySubtitle(
      controller,
      subtitle.path,
      choice: choice,
      selectedSource: _remoteEmbeddedSubtitleSource(track),
      label: label,
    );
  }

  /// [_showRemoteEmbeddedTrackViaPlayer] 的**副字幕**版：服务器抽不出的内嵌文本轨交给
  /// libmpv `secondary-sid` 解码、回流成副 cue
  /// （[VideoPlayerController.selectEmbeddedSecondaryTextTrackViaPlayer]），选中即按远端
  /// uid 持久化 `embedded:<n>`（重进由 [_restoreRemoteSecondarySubtitle] 走同一回落）。
  ///
  /// 返回 false 的条件与主字幕版相同（转码流不带轨 / 外挂文件轨 / 轨未就绪 / 越界）。
  Future<bool> _showRemoteEmbeddedSecondaryTrackViaPlayer(
    VideoPlayerController controller,
    RemoteVideoEmbeddedSubtitleTrack track, {
    required VideoTrackChoice choice,
    required String label,
  }) async {
    final VideoEpisodeSession seq = choice.session;
    if (!seq.state.remoteStreamIsOriginalContainer || track.isExternalFile) {
      return false;
    }
    final bool shown = await _selectOnLiveStream(
      controller,
      choice,
      (SubtitleTrackPick pick) async =>
          seq.state.remoteStreamIsOriginalContainer &&
          await controller.selectEmbeddedSecondaryTextTrackViaPlayer(
            track.containerTrackOrdinal ?? track.streamIndex,
            pick: pick,
          ),
    );
    if (!shown) return false;
    if (!mounted || !choice.holds) return true;
    final String source = _remoteEmbeddedSubtitleSource(track);
    _rebuild(() => _currentSecondarySubtitleSource = source);
    _rememberSecondarySubtitle(
      _progressKeyOf(seq),
      SubtitleTrackRef.parse(source),
    );
    _showOsd(t.video_subtitle_remote_player_decoded(label: label));
    return true;
  }

  /// 远端模式：文件选择器挑字幕作**副字幕**。复制到 video_subtitles/ 持久目录再
  /// 应用（与主字幕 [_pickAndImportRemoteSubtitle] 同款考量：SAF 临时缓存退出后
  /// 失效，复制到 app 拥有的目录才能重进时按路径重放）。
  Future<void> _pickAndImportRemoteSecondarySubtitle(
    VideoPlayerController controller,
  ) async {
    final String? path = await pickSystemFilePath(
      context: context,
      allowedExtensions: const <String>{'srt', 'vtt', 'ass', 'ssa'},
    );
    _focusOwnership.reclaim(FocusReclaimCause.overlayClosed);
    if (path == null) return;
    await _importRemoteSecondarySubtitleFile(controller, path);
  }

  /// 远端模式按路径导入副字幕（文件选择器与桌面 CLI 共用）。
  Future<void> _importRemoteSecondarySubtitleFile(
    VideoPlayerController controller,
    String path,
  ) async {
    if (subtitleFormatForPath(path) == null) {
      _showOsd(
        t.video_subtitle_import_unsupported,
        severity: ToastSeverity.error,
      );
      return;
    }
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.secondarySubtitle,
    );
    final ImportedVideoSubtitle? imported =
        await _copyImportedSubtitleIntoLibrary(
          path,
          inUse: _subtitleFilesOf(_currentSubtitleSource),
        );
    if (imported == null) return;
    final String applyPath = imported.path!;
    // BUG-1861：与远端主字幕导入同理，档案要在**副**字幕轨列表里有自己的行。
    _registerImportedSubtitleSource(applyPath);
    await _applyRemoteSecondarySubtitle(
      controller,
      applyPath,
      choice: choice,
      importedCues: imported.result.cues,
    );
  }

  /// 一层字幕的选择 [source] 指着的本机文件；没选 / 选的不是文件时为空。
  static Set<String> _subtitleFilesOf(String? source) =>
      switch (SubtitleTrackRef.parse(source)) {
        SubtitleTrackFile(:final String path) => <String>{path},
        _ => const <String>{},
      };

  /// 校验并发布独立的受管副本，直接交给播放器已解析的同一份 cue。
  ///
  /// [inUse] 是**另一层**字幕正用着的文件，发布时绕开。受管目录按当前这一程的
  /// [EpisodeProgressKey] 分（远端条目换集不换 bookUid，合集连播的成员另有 uid）；网页档
  /// 站点书一本装很多视频，由调用方给 [storageKey]。
  Future<ImportedVideoSubtitle?> _copyImportedSubtitleIntoLibrary(
    String path, {
    required Set<String> inUse,
    String? storageKey,
  }) async {
    final VideoEpisodeSession session = _episodeSlot.current;
    final EpisodeProgressKey episode = _progressKeyOf(session);
    try {
      final ImportedVideoSubtitle imported = await importVideoSubtitleCopy(
        path,
        _activeBookUid,
        storageKey:
            storageKey ??
            videoSubtitleStorageKey(
              episode.uid,
              episodeIndex: episode.episodeIndex,
            ),
        inUse: inUse,
      );
      if (!mounted || !session.isEpisodeCurrent) return null;
      if (imported.path != null) return imported;
      _showOsd(
        _subtitleFailureMessage(imported.result.failure!, p.basename(path)),
        severity: ToastSeverity.error,
      );
    } on FileSystemException catch (e) {
      debugPrint('[video-playback] subtitle import failed: $e');
      if (mounted && session.isEpisodeCurrent) {
        _showOsd(t.video_subtitle_import_failed, severity: ToastSeverity.error);
      }
    }
    return null;
  }

  /// 远端模式：关闭副字幕（清副层 + 带戳「显式清除」）。清除也走带戳写（值空 +
  /// at=now），因此跨设备同样收敛——对端下次起播 LWW 采纳「已关」。
  Future<void> _clearRemoteSecondarySubtitle(
    VideoPlayerController controller,
  ) async {
    // 还在下载 / 复制的那次选择随开工作废（完成时不再把字幕挂回来）。
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.secondarySubtitle,
    );
    controller.clearSecondaryCues();
    choice.land();
    if (!mounted) return;
    _rebuild(() => _currentSecondarySubtitleSource = null);
    _rememberSecondarySubtitle(_progressKeyOf(choice.session), null);
  }

  /// 远端模式：恢复远端副字幕来源（[_restoreSecondarySubtitle] 远端分支）。
  /// 静默 best-effort：文件已删 / 抽取失败 / 空 cue 都不打扰用户（恢复是后台行为）。
  Future<void> _restoreRemoteSecondarySubtitle(
    VideoSubtitleSourceProvider sources,
    VideoPlayerController controller,
    String persisted,
    VideoEpisodeSession session,
    SubtitleTrackRef ref, {
    required VideoTrackRestore? restore,
  }) async {
    // 恢复要下载 / 抽取，期间用户改选 / 关掉副字幕、换了集都以新的为准。
    bool stillWanted() =>
        _secondaryRestoreWanted(controller, session, persisted, restore);
    List<AudioCue> cues = const <AudioCue>[];
    if (ref is SubtitleTrackEmbedded) {
      final int streamIndex = ref.streamIndex;
      try {
        final File subtitle = await sources.extractEmbeddedTrack(
          session.identity,
          streamIndex: streamIndex,
          tag: '_sec$streamIndex',
        );
        cues = await _loadExternalSubtitleCues(subtitle.path, _activeBookUid);
      } catch (e) {
        debugPrint('[VideoFushiPage] secondary embedded replay failed: $e');
        // 兼容层抽不出（BUG-2590 同款）：恢复也走 libmpv 副轨解码回落，静默。
        final RemoteVideoEmbeddedSubtitleTrack? track =
            _remoteEmbeddedTrackByStreamIndex(session, streamIndex);
        if (track == null ||
            !track.isText ||
            !session.state.remoteStreamIsOriginalContainer ||
            track.isExternalFile ||
            !stillWanted()) {
          return;
        }
        await controller.selectEmbeddedSecondaryTextTrackViaPlayer(
          track.containerTrackOrdinal ?? track.streamIndex,
          pick: _secondaryRestorePick(persisted, restore),
        );
        return;
      }
    } else if (ref is SubtitleTrackHostSidecar) {
      // 互联 host 上的某一条外挂字幕（反馈 -CaVsioFhG）：按文件名重新下载；host
      // 这一集已没有它 / 下载失败 → 静默保持无副字幕。
      final RemoteVideoSidecarSubtitle? sidecar = remoteHostSidecarForSource(
        persisted,
        session.state.remoteSidecarSubtitles,
      );
      if (sidecar == null) return;
      try {
        final File subtitle = await sources.downloadHostSidecar(
          sidecar,
          session: session,
        );
        cues = await _loadExternalSubtitleCues(subtitle.path, _activeBookUid);
      } catch (e) {
        debugPrint('[VideoFushiPage] secondary host sidecar replay failed: $e');
        return;
      }
    } else if (ref is SubtitleTrackFile && await File(ref.path).exists()) {
      cues = await _loadExternalSubtitleCues(ref.path, _activeBookUid);
    } else {
      return;
    }
    if (!stillWanted() || cues.isEmpty) return;
    controller.setSecondaryCues(cues);
    restore?.land();
  }

  /// TODO-1302 track-list-first：当前有效远端客户端已解析好的 YouTube 字幕轨列表
  /// （[UrlStreamVideoClient.youtubeCaptionTracks]，元数据，无 cue 正文）。字幕轨选择器据此每
  /// 轨渲染一行；派生自真实客户端，无独立可失步状态。非 YouTube 客户端返回空表。
  List<YoutubeCaptionTrack> get _youtubeCaptionTracks {
    return _backend.capability<UrlStreamVideoClient>()?.youtubeCaptionTracks ??
        const <YoutubeCaptionTrack>[];
  }

  /// TODO-1302 track-list-first：字幕轨选择器行的显示名。
  ///
  /// BUG-1289：语言名走 [youtubeCaptionLanguageLabel]（而非直接读
  /// [YoutubeCaptionTrack.languageName]），并**显式标注自动生成轨**。旧实现依赖两条在
  /// androidVr 路径上不成立的假设，两条都会让用户「选不出哪条是哪条」：
  ///  1. 「YouTube 会给本地化名」——实测 androidVr player response 的 `languageName` 恒 null，
  ///     退化成裸语言码，列表显示 `en` / `es-419` 这种机器码；
  ///  2. 「ASR 轨自带 (auto-generated) 标注、人工/ASR 由排序区分」——名字既然是 null 兜底出来的
  ///     语言码，同一语言的人工轨与 ASR 轨标签**完全相同**（两行都叫 `en`），排序上下相邻却
  ///     无任何可见差异，用户无从分辨。
  /// 故标签改由 [youtubeCaptionTrackLabel] 合成（可读语言名 + ASR 标注 + 翻译标注），
  /// 本方法只负责注入 i18n 文案——合成规则连同「不同轨标签必不同」的不变式一起留在数据层
  /// 纯函数里可离线单测。
  String _youtubeCaptionTrackLabel(YoutubeCaptionTrack track) =>
      youtubeCaptionTrackLabel(
        track,
        translated: (String lang) =>
            t.video_subtitle_youtube_translated(lang: lang),
        autoGenerated: (String lang) =>
            t.video_subtitle_youtube_auto_generated(lang: lang),
      );

  /// TODO-1302 track-list-first 的 on-select：懒下载 [track] 的 cue（缓存命中直接用）→ 灌
  /// overlay + 关 libmpv 画面字幕 + 登记 [YoutubeCaptionTrack.trackKey] 为当前源。用户从菜单点
  /// 某轨、或 [_resolveDeferredYoutubeCaptionTracks] 自动应用最佳轨时调；后者给
  /// [autoStillWanted]（正文下完时还要不要自动应用），全程静默、也不作废用户在途的选择。
  /// 手选的跨同一集的重载有效，期间换了集 / 另选了别的就作废。best-effort：cue 空时手选提示
  /// 无字幕、不改当前源。
  Future<void> _applyYoutubeCaptionTrack(
    VideoPlayerController controller,
    YoutubeCaptionTrack track, {
    bool Function()? autoStillWanted,
  }) async {
    final bool Function() stillWanted;
    final VideoTrackChoice? ticket;
    if (autoStillWanted != null) {
      ticket = null;
      stillWanted = autoStillWanted;
    } else {
      final VideoTrackChoice choice = _episodeSlot.chooseTrack(
        VideoTrackLine.primarySubtitle,
      );
      ticket = choice;
      stillWanted = () => choice.isCurrent;
    }
    final List<AudioCue>? cues = await _resolveYoutubeTrackCues(
      track,
      stillWanted: () => identical(_controller, controller) && stillWanted(),
    );
    if (cues == null) return;
    if (cues.isEmpty) {
      // 手选到空轨（机翻失败 / 该轨无文字）：提示；自动应用静默不打扰。
      if (autoStillWanted == null) {
        _showOsd(t.video_subtitle_youtube_empty, severity: ToastSeverity.error);
      }
      return;
    }
    controller.setCues(cues);
    ticket?.land();
    // 选择与 cue 同一刻落定，再等原生。
    _rebuild(() => _currentSubtitleSource = track.trackKey);
    await controller.selectSubtitleTrack(SubtitleTrack.no());
    if (mounted && (ticket?.holds ?? false)) {
      _showOsd(
        t.video_subtitle_switched(label: _youtubeCaptionTrackLabel(track)),
      );
    }
  }

  /// YouTube 字幕轨的取 cue（主 / 副字幕共用，反馈 A41_cyNKcc）：缓存命中直接用，否则
  /// [resolveYoutubeCaptionCues] 懒下载并写回 per-track 缓存。返回 null = 结果作废
  /// （非 YouTube 客户端 / 页面已卸载 / 下完时 [stillWanted] 已不成立），调用方什么都不做；
  /// 返回空表 = 该轨确实没有文字，由调用方决定是否提示。
  Future<List<AudioCue>?> _resolveYoutubeTrackCues(
    YoutubeCaptionTrack track, {
    required bool Function() stillWanted,
  }) async {
    final UrlStreamVideoClient? client = _backend
        .capability<UrlStreamVideoClient>();
    if (client == null) return null;
    List<AudioCue> cues = client.cachedCaptionCues(track.trackKey);
    if (cues.isNotEmpty) return cues;
    if (mounted) _subtitleMenuLoading = true;
    try {
      cues = await resolveYoutubeCaptionCues(
        track,
        bookKey: 'yt:$_activeBookUid',
      );
    } finally {
      // BUG-1329：cue 解析抛错（网络/解析异常）时也必须收掉加载态。原来靠三条各自
      // 复位的 return 路径，抛错那条谁也没走到，[_subtitleMenuLoading] 就永久留在
      // true——字幕轨区顶部的进度条从此一直转，且再没有任何入口能把它关掉。
      if (mounted) _subtitleMenuLoading = false;
    }
    if (!mounted) return null;
    if (cues.isNotEmpty) client.cacheCaptionCues(track.trackKey, cues);
    if (!stillWanted()) return null;
    return cues;
  }

  /// 把 YouTube 字幕轨 [track] 选为**副字幕**（反馈 A41_cyNKcc：此前远端副字幕区只列 host
  /// 外挂 / 内封轨 / 本地导入，在线 YouTube 视频的副字幕一条 YouTube 轨都选不到，与「副字幕
  /// 与主字幕同一份可选来源」的双字幕设计矛盾）。取 cue 与主字幕同一条
  /// [_resolveYoutubeTrackCues]，落点是 overlay 副层 [VideoPlayerController.setSecondaryCues]，
  /// 登记 [YoutubeCaptionTrack.trackKey] 为当前副字幕源。与主字幕的 YouTube 轨一样只记内存、
  /// 不落库（轨表是每次起播现取的，trackKey 跨会话无从重放）。下载期间切集则作废。
  Future<void> _applyYoutubeSecondaryCaptionTrack(
    VideoPlayerController controller,
    YoutubeCaptionTrack track,
  ) async {
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.secondarySubtitle,
    );
    final List<AudioCue>? cues = await _resolveYoutubeTrackCues(
      track,
      stillWanted: () => choice.isCurrent,
    );
    if (cues == null || _controller != controller) return;
    if (cues.isEmpty) {
      _showOsd(t.video_subtitle_youtube_empty, severity: ToastSeverity.error);
      return;
    }
    controller.setSecondaryCues(cues);
    choice.land();
    _rebuild(() => _currentSecondarySubtitleSource = track.trackKey);
    _showOsd(
      t.video_subtitle_switched(label: _youtubeCaptionTrackLabel(track)),
    );
  }

  /// 本地 / 本机媒体库条目（含网络流书）的图形轨整轨取数输入：与控制器取逐句时间表
  /// 同一个口径（[VideoPlayerController.graphicSubtitleTimingInputForTrack]：本地文件读盘、
  /// 网络流带播放会话请求头）。推导不出 / 编码解不了返回 null（菜单不出整轨 OCR 入口）。
  GraphicSubtitleTimingInput? _graphicTrackOcrInput(
    VideoPlayerController controller,
    SubtitleSource source,
  ) {
    final int? streamIndex = source.streamIndex;
    if (!source.isGraphicEmbedded || streamIndex == null) return null;
    if (!graphicSubtitleTrackOcrSupportsCodec(source.codec)) return null;
    return controller.graphicSubtitleTimingInputForTrack(
      streamIndex: streamIndex,
      codec: source.codec,
    );
  }

  /// 远端图形轨的整轨取数输入：互联 host 回传它抽好的整轨（client **不读**整片流，
  /// [buildRemoteGraphicSubtitleTimingInput]；这条轨正当图形轨显示时用控制器手里那份，
  /// 与逐句时间表 / 遮蔽层共用一次下载）；媒体服务器 / URL 流按当前流地址 + 播放
  /// 会话请求头抽（与控制器的逐句时间表同一口径）。轨不在 libmpv 正 demux 的原始容器里
  /// （[_remoteGraphicTrackSelectable]）/ 编码解不了 / 推导不出返回 null。
  GraphicSubtitleTimingInput? _remoteGraphicTrackOcrInput(
    VideoSubtitleSourceProvider sources,
    VideoPlayerController controller,
    RemoteVideoEmbeddedSubtitleTrack track,
  ) {
    if (!_remoteGraphicTrackSelectable(track)) return null;
    if (!graphicSubtitleTrackOcrSupportsCodec(track.codec)) return null;
    final int ordinal = track.containerTrackOrdinal ?? track.streamIndex;
    if (sources.fetchesGraphicTracksFromHost) {
      final GraphicSubtitleTimingInput? active = controller
          .graphicSubtitleTimingInputForTrack(
            streamIndex: ordinal,
            codec: track.codec,
          );
      if (active is GraphicSubtitleTimingHostTrack) return active;
      return sources.graphicTrackTiming(
        _episodeSlot.current.identity,
        track,
        containerOrdinal: ordinal,
      );
    }
    return controller.graphicSubtitleTimingInputForTrack(
      streamIndex: ordinal,
      codec: track.codec,
    );
  }

  /// 本地图形轨整轨 OCR（取数见 [_graphicTrackOcrInput]，流程见 [_runGraphicTrackOcr]）。
  Future<void> _generateSubtitleFromGraphicTrack(
    VideoPlayerController controller,
    SubtitleSource source, {
    bool startConfirmed = false,
    _GraphicOcrConsentGates? consent,
  }) async {
    final int? streamIndex = source.streamIndex;
    final GraphicSubtitleTimingInput? input = _graphicTrackOcrInput(
      controller,
      source,
    );
    if (streamIndex == null || input == null) return;
    await _runGraphicTrackOcr(
      controller,
      input: input,
      streamIndex: streamIndex,
      language: source.language,
      applyResult: (String target) =>
          _importExternalSubtitle(controller, target),
      // 后台接回，不算用户又选了一次：不作废他在途的选择，也不重写记忆。
      restoreGraphic: () => controller.selectEmbeddedGraphicTrack(
        streamIndex,
        pick: _rebindPick(source.toPersistedValue()),
      ),
      startConfirmed: startConfirmed,
      consent: consent,
    );
  }

  /// 远端图形轨整轨 OCR（取数见 [_remoteGraphicTrackOcrInput]：互联下 host 整轨、
  /// 媒体服务器 / URL 流按流地址 + 请求头）。产物落本机字幕目录，按远端字幕选择持久化。
  Future<void> _generateSubtitleFromRemoteGraphicTrack(
    VideoSubtitleSourceProvider sources,
    VideoPlayerController controller,
    RemoteVideoEmbeddedSubtitleTrack track, {
    bool startConfirmed = false,
    _GraphicOcrConsentGates? consent,
  }) async {
    final GraphicSubtitleTimingInput? input = _remoteGraphicTrackOcrInput(
      sources,
      controller,
      track,
    );
    if (input == null) return;
    await _runGraphicTrackOcr(
      controller,
      input: input,
      streamIndex: track.streamIndex,
      language: track.language,
      applyResult: (String target) async {
        _registerImportedSubtitleSource(target);
        await _applyRemoteSubtitle(controller, target);
      },
      restoreGraphic: () => _showRemoteGraphicTrackViaPlayer(
        sources,
        controller,
        track,
        ticket: null,
        source: _remoteEmbeddedSubtitleSource(track),
        label: _remoteEmbeddedSubtitleLabel(track),
      ),
      startConfirmed: startConfirmed,
      consent: consent,
    );
  }

  /// 把图形字幕轨（PGS / VobSub / DVB）整轨 OCR 成文字 SRT 并当外挂字幕加载：确认引擎 →
  /// 解析引擎 → 取整轨载荷（[materializeGraphicSubtitleTrack]：本地 / 网络流抽轨，互联下
  /// host 整轨）→ 解码位图 → 逐条识别（低置信度交 AI，与漫画同一开关）→ 合并相邻同文。
  /// 产物落字幕目录，与 ASR 产物同口径（[applyResult] 加载），之后播放中直接点字查词。
  ///
  /// 全程挂一张进度卡（[_graphicSubtitleOcrJob]）：阶段 + 百分比 + 实际引擎 / AI 重读来源
  /// + 取消。引擎与模型复用漫画 OCR 设置（开始前的确认框可直达），不另起一套。
  /// 实时补进的半截文字没落成产物（取消 / 失败）时经 [restoreGraphic] 还原图形字幕。
  ///
  /// [startConfirmed]：调用方已经替用户确认过开始（桌面 CLI 的 `--yes`），跳过开始
  /// 前的确认框。[consent] 给出「默认交给 LLM」与 Lens 上传两个一次性同意的无头答案
  /// （桌面 CLI 的 `--consent-llm` / `--consent-upload`），缺省在 app 内弹框询问。
  Future<void> _runGraphicTrackOcr(
    VideoPlayerController controller, {
    required GraphicSubtitleTimingInput input,
    required int streamIndex,
    required Future<void> Function(String target) applyResult,
    required Future<void> Function() restoreGraphic,
    String? language,
    bool startConfirmed = false,
    _GraphicOcrConsentGates? consent,
  }) async {
    final String? videoPath = _currentVideoPath;
    if (_graphicSubtitleOcrRunning) return;
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    // 按「这一程」判：它读的是这一条流，换流时本来就要停（[_loadRemoteStream] 开头的
    // [_cancelGraphicSubtitleOcr]），图形轨由 [_rebindPlayerPrimarySubtitle] 接回新流。
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        loadSeq.isCurrent &&
        _currentVideoPath == videoPath;

    _rebuild(() => _graphicSubtitleOcrRunning = true);
    final Completer<void> cancel = Completer<void>();
    _graphicSubtitleOcrCancel = cancel;
    bool cancelled() => cancel.isCompleted;
    final GraphicSubtitleOcrSession session = GraphicSubtitleOcrSession(
      prepare: (String dir) =>
          _prepareGraphicSubtitleOcr(dir, language: language, consent: consent),
    );
    Directory? work;
    Future<bool>? extraction;
    // 网络 / 本地流抽轨走共享表：模糊遮蔽 / 制卡时间表正在抽同一条轨时直接加入，
    // 不再让 ffmpeg 把整个视频读第二遍。
    GraphicSubtitleTrackLease? lease;
    void Function()? stopProgress;
    Timer? livePublishTimer;
    bool livePublished = false;
    bool succeeded = false;
    final String? startSource = _currentSubtitleSource;
    final Object? startChoice = loadSeq.choiceMark(
      VideoTrackLine.primarySubtitle,
    );
    // 用户中途自己换了字幕轨（含还在下载的）就不再往播放器里塞 OCR 结果。
    bool userKeepsSource() =>
        _currentSubtitleSource == startSource &&
        identical(
          loadSeq.choiceMark(VideoTrackLine.primarySubtitle),
          startChoice,
        );
    // 偏好在下面的 catch-all 之外读：进度卡的引擎标签在同步回调里用它，不让「没装载」被当成 OCR 失败吞掉。
    final String localModelKey = appModel.prefsRepo.mangaOcrLocalModel;
    try {
      if (!startConfirmed && !await _confirmGraphicSubtitleOcrStart()) return;
      if (!isCurrent()) return;
      final int durationMs = controller.durationMs ?? 0;
      _graphicSubtitleOcrJob.value = GraphicSubtitleOcrJobState(
        phase: GraphicSubtitleOcrJobPhase.preparing,
        duration: durationMs > 0 ? Duration(milliseconds: durationMs) : null,
      );
      // 先解析引擎（含 Lens 上传同意）再读整个文件：引擎不可用时几秒内就告诉用户，
      // 不必先白读几分钟磁盘；解析出的引擎 / AI 来源同时写进进度卡。
      final GraphicSubtitleOcrEngineInfo engine = await session.resolveEngine();
      if (!isCurrent() || cancelled()) return;
      _updateGraphicSubtitleOcrJob(
        (GraphicSubtitleOcrJobState job) => job.copyWith(
          phase: GraphicSubtitleOcrJobPhase.extracting,
          engineLabel: graphicSubtitleOcrEngineLabel(
            engine.engine,
            localModelKey: localModelKey,
          ),
          aiLabel: engine.aiProvider,
        ),
      );
      // 载荷格式随编码（PGS 段流 / VobSub、DVB 单轨 TS + 轨头），读取一律按轨头解码。
      final String payloadPath;
      // 边抽边识别（边看边 OCR）：抽轨进程写载荷的同时反复读出已落盘的 cue，
      // 播放头附近的先识别，识别一条就补进可点字幕；不必等整个文件读完。
      bool extractDone = false;
      void reportProgress(Duration processed) => _updateGraphicSubtitleOcrJob(
        (GraphicSubtitleOcrJobState job) => job.copyWith(processed: processed),
      );
      void reportFailure(String summary) => ErrorLogService.instance.log(
        'video.graphicSubtitleOcr.extract',
        summary,
        StackTrace.current,
      );
      if (input case GraphicSubtitleTimingStream(input: final source)) {
        final GraphicSubtitleTrackLease shared = lease =
            GraphicSubtitleTrackExtractionHub.shared.acquire(
              input: source,
              streamIndex: input.streamIndex,
              codec: input.codec,
            );
        payloadPath = shared.payloadPath;
        stopProgress = shared.listenProgress(reportProgress);
        // 取消只结束这边的等待；租约在 finally 里交回，别的使用方还在用时抽轨照跑。
        extraction = Future.any(<Future<bool>>[
          shared.outcome.then((GraphicSubtitleTrackExtractOutcome outcome) {
            if (outcome.failure case final String summary) {
              reportFailure(summary);
            }
            return outcome.ok;
          }),
          cancel.future.then((_) => false),
        ]).whenComplete(() => extractDone = true);
      } else {
        final Directory dir = work = await createScratchTemp(
          'fushi_graphic_sub_track_',
        );
        payloadPath = p.join(dir.path, 'track.bin');
        extraction = materializeGraphicSubtitleTrack(
          input: input,
          outputPath: payloadPath,
          cancel: cancel.future,
          onProgress: reportProgress,
          onFailure: reportFailure,
        ).whenComplete(() => extractDone = true);
      }
      final Future<bool> extractionResult = extraction;
      List<GraphicSubtitleTextCue> pending = const <GraphicSubtitleTextCue>[];
      // 单条识别失败只跳过那一条（整轨不作废），收尾时告诉用户跳过了几条。
      int failedCues = 0;
      DateTime? lastPublishAt;
      Future<void> publishLive() async {
        livePublishTimer?.cancel();
        livePublishTimer = null;
        if (!isCurrent() || cancelled() || !userKeepsSource()) return;
        final List<AudioCue> live = graphicSubtitleAudioCues(pending);
        if (live.isEmpty) return;
        lastPublishAt = DateTime.now();
        if (!livePublished) {
          livePublished = true;
          // 先离开图形渲染再喂文本 cue（顺序反了控制器会漏掉图形轨的 seek 预读还原）。
          // 每次等完都再问一次：用户恰好在这中间占了槽，不能拿半截识别结果盖掉。
          await controller.selectSubtitleTrack(SubtitleTrack.no());
          if (!isCurrent() || !userKeepsSource()) return;
          await _setDelayMs(0);
          if (!isCurrent() || !userKeepsSource()) return;
          // 首次发布：图形轨 → OCR 文本，算换源。
          controller.setCues(live);
          return;
        }
        // 之后每次只是同一份 OCR 结果多识别了几句：时间轴不变，不能让期间跑着的
        // 自动对轴把结果当成「字幕源已换」丢掉。
        controller.updateCuesInSameSource(live);
      }

      final List<GraphicSubtitleTextCue>? texts =
          await recognizeGraphicSubtitleCuesLive(
            snapshot: () => readGraphicSubtitleTrackInBackground(
              payloadPath,
              complete: extractDone,
            ),
            sourceComplete: () => extractDone,
            sourceDone: extractionResult.then((_) {}),
            session: session,
            positionMs: () => controller.positionMs ?? 0,
            isCancelled: () => !isCurrent() || cancelled(),
            onRecognized: (List<GraphicSubtitleTextCue> recognized) {
              pending = recognized;
              final DateTime? last = lastPublishAt;
              final Duration since = last == null
                  ? kGraphicSubtitleLivePublishInterval
                  : DateTime.now().difference(last);
              if (since >= kGraphicSubtitleLivePublishInterval) {
                unawaited(publishLive());
              } else {
                livePublishTimer ??= Timer(
                  kGraphicSubtitleLivePublishInterval - since,
                  () => unawaited(publishLive()),
                );
              }
            },
            onProgress: (int done, int known) {
              final ({int done, int total}) ai = session.subtitleAiProgress;
              _updateGraphicSubtitleOcrJob(
                (GraphicSubtitleOcrJobState job) => job.copyWith(
                  phase: extractDone
                      ? GraphicSubtitleOcrJobPhase.recognizing
                      : GraphicSubtitleOcrJobPhase.extracting,
                  done: done,
                  total: known,
                  aiDone: ai.done,
                  aiTotal: ai.total,
                ),
              );
            },
            // 本地识别完后等大模型重读收尾：进度卡上的 AI 行跟着走。
            onAiProgress: (int done, int total) => _updateGraphicSubtitleOcrJob(
              (GraphicSubtitleOcrJobState job) =>
                  job.copyWith(aiDone: done, aiTotal: total),
            ),
            onRefineError: (Object error, StackTrace stack) => ErrorLogService
                .instance
                .log('video.graphicSubtitleOcr.refine', error, stack),
            onCueError: (Object error, StackTrace stack) {
              failedCues++;
              ErrorLogService.instance.log(
                'video.graphicSubtitleOcr.cue',
                error,
                stack,
              );
            },
          );
      livePublishTimer?.cancel();
      livePublishTimer = null;
      if (!isCurrent()) return;
      final bool extracted = await extractionResult;
      if (!isCurrent()) return;
      if (cancelled()) {
        _showOsd(t.video_subtitle_graphic_ocr_job_cancelled);
        return;
      }
      if (!extracted) {
        _showOsd(t.video_subtitle_import_failed, severity: ToastSeverity.error);
        return;
      }
      if (texts == null) return;
      final List<SrtBlock> recognized = graphicSubtitleSrtBlocks(texts);
      if (recognized.isEmpty) {
        _showOsd(t.video_subtitle_graphic_ocr_empty);
        return;
      }
      final Directory directory = await AppPaths.videoSubtitlesDirectory();
      final String videoKey = sha256
          .convert(
            utf8.encode(
              '${widget.bookUid}|${videoPath ?? _activeBookUid}|$_currentEpisode',
            ),
          )
          .toString()
          .substring(0, 12);
      final String target = (await ImageSubtitleTranscript.create(
        subtitlesDirectory: directory,
        id:
            '$kImageSubtitleFilePrefix$videoKey-s$streamIndex-'
            '${DateTime.now().microsecondsSinceEpoch}',
        cues: recognized,
        bookUid: videoPath == null ? null : _activeBookUid,
        videoPath: videoPath,
        streamIndex: streamIndex,
      )).subtitlePath;
      if (!isCurrent()) return;
      _graphicSubtitleOcrJob.value = null;
      if (!userKeepsSource()) {
        // 用户中途换了别的字幕：产物只进轨道列表，不抢当前选择。他那次还没占槽（可能失败）
        // 时，槽里是半截识别结果，由下面的 finally 接回图形字幕。
        _registerImportedSubtitleSource(target);
      } else {
        succeeded = true;
        await applyResult(target);
        if (!isCurrent()) return;
        if (controller.cues.isNotEmpty && _currentSubtitleSource == target) {
          await _setDelayMs(0);
        }
      }
      if (failedCues > 0) {
        _showOsd(
          t.video_subtitle_graphic_ocr_cues_skipped(count: failedCues),
          severity: ToastSeverity.warning,
        );
      }
    } on GraphicSubtitleOcrUnavailable catch (error) {
      if (isCurrent()) _reportGraphicSubtitleOcrUnavailable(error.reason);
    } catch (error, stack) {
      ErrorLogService.instance.log('video.graphicSubtitleOcr', error, stack);
      if (isCurrent()) {
        _showOsd(t.video_subtitle_import_failed, severity: ToastSeverity.error);
      }
    } finally {
      if (identical(_graphicSubtitleOcrCancel, cancel)) {
        _graphicSubtitleOcrCancel = null;
      }
      livePublishTimer?.cancel();
      // 识别中途出错 / 退出时抽轨进程可能还在跑：强杀并等它退出再删临时目录。
      if (!cancel.isCompleted) cancel.complete();
      try {
        await extraction;
      } catch (_) {
        // 抽轨失败已在上面报过。
      }
      if (mounted) _graphicSubtitleOcrJob.value = null;
      await session.close();
      // 实时补进的半截文字字幕没有换成产物（取消 / 失败 / 让给了用户）：还原成原来的图形字幕。
      if (livePublished &&
          !succeeded &&
          isCurrent() &&
          _currentSubtitleSource == startSource) {
        // 用户在途的那次选择可能失败，图形字幕照样接回去；它占槽时自会顶掉。
        await restoreGraphic();
      }
      try {
        stopProgress?.call();
        await lease?.release();
        await work?.delete(recursive: true);
      } on FileSystemException {
        // 临时目录，删不掉留给系统清理。
      }
      if (mounted) _rebuild(() => _graphicSubtitleOcrRunning = false);
    }
  }

  /// 进度卡的增量更新（任务已结束 / 已取消时为 no-op）。
  void _updateGraphicSubtitleOcrJob(
    GraphicSubtitleOcrJobState Function(GraphicSubtitleOcrJobState job) update,
  ) {
    final GraphicSubtitleOcrJobState? job = _graphicSubtitleOcrJob.value;
    if (job == null || !mounted) return;
    _graphicSubtitleOcrJob.value = update(job);
  }

  /// 进度卡 ✕：强杀在途的抽轨进程 / 停止逐条识别。产物不落盘。
  void _cancelGraphicSubtitleOcr() {
    final Completer<void>? cancel = _graphicSubtitleOcrCancel;
    if (cancel == null || cancel.isCompleted) return;
    cancel.complete();
  }

  /// [videoPath] 的内封文本字幕抽取取消信号（BUG-4838，见
  /// [_VideoFushiPageState._embeddedSubtitleExtractCancels]）。
  Future<void> _embeddedSubtitleExtractCancelFor(String videoPath) =>
      (_embeddedSubtitleExtractCancels[videoPath] ??= Completer<void>()).future;

  /// 撤掉本页对内封文本字幕抽取的等待：[keepVideoPath] 的那份保留，其余全撤。
  /// 还在排队、没开始的下一集预热随之撤掉（`prewarmEmbeddedSubtitleCache` 的
  /// background 排队）。调用方紧接着会重建（换源）或页面已在销毁，这里不单独 setState。
  void _cancelEmbeddedSubtitleExtracts([String? keepVideoPath]) {
    final List<String> stale = <String>[
      for (final String path in _embeddedSubtitleExtractCancels.keys)
        if (path != keepVideoPath) path,
    ];
    for (final String path in stale) {
      _cancelEmbeddedSubtitleExtractFor(path);
    }
    if (_primaryEmbeddedFullLoad?.videoPath != keepVideoPath) {
      _primaryEmbeddedFullLoad = null;
    }
    if (_secondaryEmbeddedFullLoad?.videoPath != keepVideoPath) {
      _secondaryEmbeddedFullLoad = null;
    }
  }

  void _cancelEmbeddedSubtitleExtractFor(String videoPath) {
    final Completer<void>? cancel = _embeddedSubtitleExtractCancels.remove(
      videoPath,
    );
    if (cancel != null && !cancel.isCompleted) cancel.complete();
    // 被撤掉的若正是预热过（或排着队）的下一集，忘掉「已预热」记号：之后再回到它的
    // 上一集时要重新预热，否则那一集换过去时字幕又得现读。
    if (_lastPrewarmedEpisodePath == videoPath) {
      _lastPrewarmedEpisodePath = null;
    }
  }

  /// 字幕面板上「正在读取完整字幕」行的「停止」：撤掉本页（当前集预热 / 菜单切轨）与
  /// 播放器自动加载对这个视频整轨抽取的全部等待——没有别的等待方时 ffmpeg 被强杀，
  /// 不再占着盘。播放器已在解码的那条轨照常显示（停的只是「补全列表」），字幕列表
  /// 之后只随播放累积；用户之后再选一条需要抽取的轨会重新开始读取。
  void _cancelEmbeddedTextFullLoad() {
    final String? videoPath =
        _primaryEmbeddedFullLoad?.videoPath ??
        _secondaryEmbeddedFullLoad?.videoPath;
    if (videoPath == null) return;
    _cancelEmbeddedSubtitleExtractFor(videoPath);
    _controller?.cancelEmbeddedTextAutoLoadExtract();
    final bool live = _controller?.isPlayerDecodedTextSubtitleActive ?? false;
    _rebuild(() {
      _primaryEmbeddedFullLoad = null;
      _secondaryEmbeddedFullLoad = null;
    });
    _showOsd(
      live
          ? t.video_subtitle_full_load_stopped_live
          : t.video_subtitle_full_load_stopped,
    );
  }

  /// 「正在读取完整字幕」行：转圈 + 哪条轨 + 说明 + 停止按钮。不禁用任何别的行。
  Widget _embeddedTextFullLoadTile(
    _EmbeddedTextFullLoad load, {
    required bool secondary,
  }) {
    return FushiListTileControl(
      key: ValueKey<String>(
        secondary
            ? 'video-subtitle-full-load-secondary'
            : 'video-subtitle-full-load',
      ),
      leading: const SizedBox.square(
        dimension: 24,
        child: FushiCircularProgressIndicator(strokeWidth: 2.5),
      ),
      title: Text(t.video_subtitle_full_load_title(label: load.label)),
      subtitle: Text(
        secondary
            ? t.video_subtitle_full_load_hint_secondary
            : t.video_subtitle_full_load_hint,
      ),
      trailing: FushiIconButtonControl(
        key: ValueKey<String>(
          secondary
              ? 'video-subtitle-full-load-secondary-cancel'
              : 'video-subtitle-full-load-cancel',
        ),
        tooltip: t.video_subtitle_full_load_stop,
        icon: const FushiIcon(FushiIcons.stop),
        onPressed: _cancelEmbeddedTextFullLoad,
      ),
    );
  }

  /// 开始整轨转文字前的确认框：说明会用哪个识别引擎（漫画 OCR 设置里的引擎偏好 /
  /// 本机模型）与 AI 重读是否开启，「OCR 设置」直达同一个设置页改模型 / 引擎 /
  /// AI 档位，回来后确认框按新设置重绘。返回是否开始。
  Future<bool> _confirmGraphicSubtitleOcrStart() async {
    if (!mounted) return false;
    // 档位还没选过：先问一次「默认交给 LLM」，下面的确认框才能如实写 AI 开没开。
    await _focusOwnership.guardOverlay(
      () => ensureMangaAiOcrDefaultDecided(context, appModel),
    );
    if (!mounted) return false;
    final bool? start = await _focusOwnership.guardOverlay(
      () => showAppDialog<bool>(
        context: context,
        builder: (BuildContext ctx) => StatefulBuilder(
          builder: (BuildContext ctx, StateSetter setDialogState) {
            final ThemeData theme = Theme.of(ctx);
            final String engine = graphicSubtitleOcrPreferenceLabel(
              MangaOcrEnginePreferenceKey.fromKey(
                appModel.prefsRepo.mangaOcrEnginePreference,
              ),
              localModelKey: appModel.prefsRepo.mangaOcrLocalModel,
            );
            final MangaAiOcrRefiner? ai = createMangaAiOcrRefiner(appModel);
            final String model = ai?.provider.model.trim() ?? '';
            final String? aiLabel = ai == null
                ? null
                : model.isEmpty
                ? ai.provider.name
                : '${ai.provider.name} · $model';
            return FushiAlertDialog(
              key: const ValueKey<String>('graphic_subtitle_ocr_start_dialog'),
              title: Text(t.video_subtitle_graphic_ocr_track),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(t.video_subtitle_graphic_ocr_start_body),
                  const SizedBox(height: 12),
                  Text(
                    t.video_subtitle_graphic_ocr_job_engine(engine: engine),
                    style: theme.textTheme.bodyMedium,
                  ),
                  Text(
                    aiLabel == null
                        ? t.video_subtitle_graphic_ocr_job_ai_off
                        : t.video_subtitle_graphic_ocr_job_ai_on(
                            provider: aiLabel,
                          ),
                    style: theme.textTheme.bodyMedium,
                  ),
                ],
              ),
              actions: <Widget>[
                FushiTextButton(
                  onPressed: () async {
                    await MangaOcrSettingsPage.push(ctx);
                    if (ctx.mounted) setDialogState(() {});
                  },
                  child: Text(t.video_subtitle_graphic_ocr_open_settings),
                ),
                FushiTextButton(
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: Text(t.dialog_cancel),
                ),
                FushiFilledButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: Text(t.video_subtitle_graphic_ocr_start_action),
                ),
              ],
            );
          },
        ),
      ),
    );
    return start ?? false;
  }

  /// 本机转录当前音轨（转录弹层）：本地视频直接用文件，互联远端视频由 host 在本地
  /// 裁出整集音轨回传，其它远端流（在线源 / 媒体服务器 / 云盘流）把整集音频拉到本机
  /// （[_resolveSubtitleTimingAudio]）。蓝光盘也能走（抽当前音轨）。
  bool get _canTranscribeVideoSpeech =>
      _canTranscribeVideoSpeechOf(_episodeSlot.current);

  /// [session] 这一程的 [_canTranscribeVideoSpeech]（异步路径 await 之后用）。
  bool _canTranscribeVideoSpeechOf(VideoEpisodeSession session) =>
      _canResolveSubtitleTimingAudioOf(session) && isAsrSupported;

  /// 生成字幕管线（ASR + 可选专名表 AI 校对，字幕写在视频旁 `<视频名>.<语言>.srt`；
  /// 原盘写进 app 自有目录，见 `videoSubtitleDiscExportDir`）：本机读得到媒体的视频在
  /// 本机跑——含蓝光原盘会话（当前 title 的 `.mpls` 由 ffmpeg 按播放列表读），判据只看
  /// 原盘 VM 给的可抽取性（[canRunLocalVideoSubtitlePipeline]）；互联远端视频在放视频的
  /// 那台 host 上跑（host 任务 `video_subtitle`，老 host 面板里说明不支持），取回 SRT
  /// 当本机外挂字幕加载；其它远端流把整集音频拉到本机后在本机跑
  /// （[_canRunStreamSubtitlePipeline]）；网页档（站点自己的播放器）从页面取媒体地址、
  /// 同样把整集音频拉到本机后在本机跑（[_canRunWebSubtitlePipeline]）；互联远端的
  /// 蓝光原盘会话（本机没有文件）由放盘的 host 跑，title 按（盘, title）定位
  /// （[_remoteDiscHostTitle]）。
  bool get _canRunSubtitlePipeline =>
      canRunLocalVideoSubtitlePipeline(
        videoPath: _localPipelineMediaPath,
        isRemote: !_driver.hasDeviceVideoFile,
        asrSupported: isAsrSupported,
        discSession: _controller?.isBlurayNavigationSession ?? false,
        discExtractionAvailable:
            (_controller?.discMiningAvailable ?? false) &&
            !_discLearningBlocked,
      ) ||
      _remoteHostVideoTarget() != null ||
      _remoteDiscHostTitle() != null ||
      _canRunStreamSubtitlePipeline ||
      _driver.canRunPageSubtitlePipeline;

  /// 本机管线（与它的参考画面）读媒体的路径（[localVideoSubtitlePipelineMediaPath]）：
  /// 原盘会话是原盘 VM 给的抽取路径——多角度 title 带着正在播的角度
  /// （`discExtractionPathForAngle`），抽不了时为 null；其余就是当前这一集的路径。
  String? get _localPipelineMediaPath => localVideoSubtitlePipelineMediaPath(
    currentVideoPath: _currentVideoPath,
    discSession: _controller?.isBlurayNavigationSession ?? false,
    discExtractionPath: _controller?.videoPath,
  );

  /// 非互联的远端流（在线视频源、粘贴的流 / YouTube、音乐 MV、媒体服务器、云盘流）：
  /// 整集音频拉到本机（[appVideoStreamSubtitleAudioStager]）后在本机跑同一条管线
  /// （[AppVideoSubtitleService.resolveStream]），产物落 app 字幕目录。
  bool get _canRunStreamSubtitlePipeline =>
      _streamWholeAudioAvailable && isAsrSupported;

  /// 字幕工作台里至少有一项能用：能生成（有音轨 / 能跑管线）、能对内嵌轨（本机文件）、
  /// 或已经有一条文本字幕可拆分 / 对照。
  bool _subtitleStudioAvailable(VideoPlayerController controller) =>
      _canTranscribeVideoSpeech ||
      _canRunSubtitlePipeline ||
      _currentVideoPath != null ||
      controller.cues.isNotEmpty;

  /// 「交给 AI 的参考」区（[VideoSubtitleStudioAiReference]）：只有本机能跑带 AI 校对的
  /// 生成管线时才有（互联远端的管线在 host 上跑，用 host 自己的文件与指派；在线流在
  /// 本机跑，画面从播放中的流里抽）。「参考画面」是与生成面板共用的偏好；发不出去的
  /// 原因现读（提供商指派 / 图片输入可能在面板开着时被改掉）。
  Future<VideoSubtitleStudioAiReference?> _subtitleStudioAiReference() async {
    final String? videoPath = _localPipelineMediaPath;
    final bool stream = _canRunStreamSubtitlePipeline;
    final bool web = _driver.canRunPageSubtitlePipeline;
    if (!_canRunSubtitlePipeline) return null;
    if (!stream && !web && (videoPath == null || !_driver.hasDeviceVideoFile)) {
      return null;
    }
    final PrefsRepoVideoSubtitleGeneratePrefs prefs =
        PrefsRepoVideoSubtitleGeneratePrefs(appModel.prefsRepo);
    final AppVideoSubtitleService service = appVideoSubtitleService(appModel);
    // 异步 stat：视频在网络盘上时同步 stat 会冻结 UI isolate（BUG-3756）。在线流的
    // 画面从播放中的流里抽（[videoStreamSubtitleFrameSource]），不看本机文件；网页档
    // 从页面给的视频地址抽，YouTube 现取的是纯音频流、没有画面（[_webSubtitleFrameInput]）。
    final bool localFile =
        stream ||
        (web && await _driver.hasPageSubtitleFrameInput()) ||
        (videoPath != null &&
            !isNetworkMediaPath(videoPath) &&
            await hasLocalMediaFile(videoPath));
    return VideoSubtitleStudioAiReference(
      framesEnabled: () => prefs.frames,
      setFramesEnabled: (BuildContext context, bool value) async {
        if (value && !await confirmVideoSubtitleAiFrames(context, prefs)) {
          return;
        }
        await prefs.setFrames(value);
      },
      framesProblem: () => !localFile
          ? VideoSubtitleStudioFramesProblem.notLocalFile
          : service.proofreadProvider == null
          ? VideoSubtitleStudioFramesProblem.noProvider
          : !service.proofreadAcceptsImages
          ? VideoSubtitleStudioFramesProblem.providerRejectsImages
          : null,
    );
  }

  /// 播放器里正显示的主 / 副字幕 → 交给 AI 校对的参考轨（视频路径 → 轨），各自按
  /// 当前的调轴偏移摆到视频时间上。与目标语言相同的轨由管线丢掉（只收其它语言）。
  Map<String, List<SubtitleEvidenceTrack>> _playerSubtitleEvidence(
    VideoPlayerController controller,
    String videoPath,
  ) {
    final List<SubtitleEvidenceTrack> tracks = <SubtitleEvidenceTrack>[
      ?videoSubtitleStudioEvidenceTrack(
        cues: controller.secondaryCues,
        delayMs: controller.effectiveSecondaryDelayMs,
        label: 'player-secondary',
      ),
      ?videoSubtitleStudioEvidenceTrack(
        cues: controller.cues,
        delayMs: controller.delayMs,
        label: 'player-primary',
      ),
    ];
    return tracks.isEmpty
        ? const <String, List<SubtitleEvidenceTrack>>{}
        : <String, List<SubtitleEvidenceTrack>>{videoPath: tracks};
  }

  /// 「生成字幕」嵌进工作台工具栏的选项面板（[VideoSubtitleStudioActions.generatePanel]）：
  /// 与 [_openJapaneseSubtitlePipeline] / [_openRemoteJapaneseSubtitlePipeline] 同一个
  /// 面板、同一套参数，只是不另起弹层——本机视频嵌本机管线面板，互联远端视频（含 host
  /// 播放列表的任意一集，以及可抽取的蓝光原盘 title）嵌 host / 本机管线面板。管线认不到
  /// 这一集时返回 null（原盘当前 title 不可抽取）：工作台退回「生成字幕」那一行按钮走
  /// [_openSubtitleGeneration]，由它说明原因或走本机转录。非互联的远端流嵌「先拉整集
  /// 音频」的前置面板，拉好后原地换成同一个本机管线面板（[_streamSubtitleStudioPanel]）。
  Future<WidgetBuilder?> _subtitleStudioGeneratePanel(
    VideoPlayerController controller, {
    bool autoFetchAudio = false,
  }) async {
    if (!_canRunSubtitlePipeline) return null;
    final VideoSubtitleInAppTranscribe? inApp = _canTranscribeVideoSpeech
        ? ({required bool proofread}) => unawaited(
            _generateSubtitleWithSpeechModel(
              controller,
              autoProofread: proofread,
            ),
          )
        : null;
    // 网页档：先从页面取媒体地址把整集音频拉到本机，再换成本机管线面板。
    return _driver.subtitleStudioPanel(
      controller,
      inApp: inApp,
      autoFetchAudio: autoFetchAudio,
    );
  }

  /// 本机库书 / 原盘会话的「生成字幕」面板（[_LibrarySubtitleRoute.studioPanel]）：远端
  /// 原盘 title 由放盘的 host 跑，其余在本机跑。
  Future<WidgetBuilder?> _librarySubtitleStudioPanel(
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
  }) async {
    // 远端原盘会话：盘在 host 上，由 host 跑管线（产物落它的 disc_out、随任务取回）。
    final RemoteDiscHostTitle? discTitle = _remoteDiscHostTitle();
    if (discTitle != null) {
      final RemoteVideoSubtitleService remoteService =
          appRemoteVideoSubtitleService(appModel.database);
      final RemoteVideoSubtitleTarget remoteTarget = _remoteDiscSubtitleTarget(
        discTitle,
        audioTrack: controller.currentAudioStreamIndex,
        audioLanguages: _audioTrackLanguagesOf(controller),
      );
      return (BuildContext context) => RemoteVideoSubtitleSheet(
        embedded: true,
        service: remoteService,
        target: remoteTarget,
        prefs: PrefsRepoVideoSubtitleGeneratePrefs(appModel.prefsRepo),
        onJobStarted: (RemoteVideoSubtitleJob job) => unawaited(
          _applyRemoteDiscPipelineSubtitleWhenDone(controller, job, discTitle),
        ),
        onTranscribeInApp: inApp,
      );
    }
    // 原盘多角度 title 是带当前角度的抽取路径（[_localPipelineMediaPath]）。
    final String? videoPath = _localPipelineMediaPath;
    if (videoPath == null) return null;
    // 面板给这一集开：await 之前取，期间换了集也不认成下一集。
    final VideoEpisodeSession session = _episodeSlot.current;
    final AppVideoSubtitleService service = appVideoSubtitleService(appModel);
    final AppVideoSubtitleTarget target;
    try {
      // 库里没有这一行（直接打开的文件）时按文件解析，同样走完整管线。
      target = await service.resolvePlaying(
        _activeBookUid,
        videoPath: videoPath,
        title: _title ?? p.basenameWithoutExtension(videoPath),
        // 识别正在听的那条轨（与「仅本机转录」同口径）。
        audioTrack: controller.currentAudioStreamIndex,
      );
    } on AppVideoSubtitleTargetNotFound {
      return null;
    }
    // 播放器里正对照着的其它语言字幕交给 AI 校对当参考：点「开始」时现取，工作台里换过
    // 的字幕、调过的时间都算进去。连播换了集就不再是这一集的字幕，不给。
    Map<String, List<SubtitleEvidenceTrack>> pinnedEvidence() =>
        session.isEpisodeCurrent && identical(_controller, controller)
        ? _playerSubtitleEvidence(controller, videoPath)
        : const <String, List<SubtitleEvidenceTrack>>{};
    return (BuildContext context) => VideoSubtitleGenerateSheet(
      embedded: true,
      service: service,
      target: target,
      prefs: PrefsRepoVideoSubtitleGeneratePrefs(appModel.prefsRepo),
      openAiSettings: pushAiSettingsPage,
      onJobStarted: (AppVideoSubtitleJob job) =>
          unawaited(_applyPipelineSubtitleWhenDone(controller, job, videoPath)),
      onTranscribeInApp: inApp,
      pinnedEvidence: pinnedEvidence,
    );
  }

  /// 远端流的「生成字幕」面板（[_RemoteSubtitleRoute.studioPanel]）：互联 host 上的视频
  /// （含 host 播放列表的任意一集）在 host 上跑，其它在线流先拉整集音频再在本机跑。
  Future<WidgetBuilder?> _remoteSubtitleStudioPanel(
    RemoteVideoPlaybackBackend remote,
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
    bool autoFetchAudio = false,
  }) async {
    final InterconnectHostVideoTarget? host = _remoteHostVideoTarget();
    if (host == null) {
      return _streamSubtitleStudioPanel(
        remote,
        controller,
        inApp,
        autoFetchAudio: autoFetchAudio,
      );
    }
    final (
      InterconnectSyncBackend _,
      String videoId,
      HostEpisodeIndex episode,
    ) = host;
    final RemoteVideoSubtitleTarget remoteTarget = _remoteHostSubtitleTarget(
      remote,
      videoId,
      episode,
      audioTrack: controller.currentAudioStreamIndex,
      audioLanguages: _audioTrackLanguagesOf(controller),
    );
    final RemoteVideoSubtitleService remoteService =
        appRemoteVideoSubtitleService(appModel.database);
    return (BuildContext context) => RemoteVideoSubtitleSheet(
      embedded: true,
      service: remoteService,
      target: remoteTarget,
      prefs: PrefsRepoVideoSubtitleGeneratePrefs(appModel.prefsRepo),
      onJobStarted: (RemoteVideoSubtitleJob job) => unawaited(
        _applyRemotePipelineSubtitleWhenDone(controller, job, videoId, episode),
      ),
      onTranscribeInApp: inApp,
    );
  }

  /// 字幕工作台里的活画面：同一个播放器的第二处显示（全屏路由也是这样叠一个 [Video]）。
  /// 网页档的画面在站点页面里、嵌不进来，返回 null，工作台退回截图。
  WidgetBuilder? _subtitleStudioPicture(VideoPlayerController controller) {
    final VideoController? video = controller.videoController;
    if (video == null || !controller.hasNativePlayer) return null;
    return (BuildContext context) => Video(
      controller: video,
      controls: NoVideoControls,
      wakelock: false,
      // 后台暂停 / 回前台续播由播放页接管（BUG-2544），与全屏路由同一口径。
      pauseUponEnteringBackgroundMode: false,
      subtitleViewConfiguration: const SubtitleViewConfiguration(
        visible: false,
      ),
    );
  }

  /// 字幕工作台「调时间」里的整条偏移控件：与快捷设置同一个宿主，画的时候现取。
  WidgetBuilder _subtitleStudioTimingPanel() =>
      (BuildContext context) => VideoSubtitleSyncRow(
        host: _buildVideoQuickSettingsHost(),
        offerFloatBar: false,
      );

  /// 字幕工具（工作台 / 波形对轴弹窗）定位用的字幕时钟：交给它们显示与对齐。
  int? _subtitleClockSinkMs(VideoPlayerController controller) =>
      controller.subtitleClockMs?.sinkMs;

  /// 字幕工具（工作台 / 波形对轴弹窗）里用户按的播放 / 暂停。
  Future<void> _togglePlayFromSubtitleTool(VideoPlayerController controller) =>
      controller.togglePlayPause();

  /// 字幕工作台「这一句就在现在说」：整条平移，让 [cue] 的起点落在播放头（与
  /// [_snapSubtitleDelayToCue] 同一算式，只是由用户指名哪一句）。
  Future<void> _alignSubtitleCueToPlayhead(AudioCue cue) async {
    final VideoPlayerController? controller = _controller;
    final int? positionMs = controller == null
        ? null
        : _subtitleClockSinkMs(controller);
    if (positionMs == null) return;
    await _setDelayMs(positionMs - cue.startMs);
  }

  /// 字幕工作台「另存为」：手改与整体偏移都写进导出的 SRT。带着偏移时不许覆盖正在用的
  /// 那个文件：播放器对它还记着同一个偏移，写进去再打开会平移两次。
  Future<void> _exportStudioSubtitle(
    BuildContext context,
    VideoPlayerController controller,
  ) async {
    final String? source = _currentExternalSubtitleSelection();
    final String? base = source ?? _currentVideoPath;
    final String? local = base != null && p.isAbsolute(base) ? base : null;
    final int delayMs = controller.delayMs;
    final Future<bool> speechSource = _driver.isSpeechSubtitleTrack(
      secondary: false,
    );
    final String stem = local == null
        ? safeWindowsFileName(_title ?? '').trim()
        : p.basenameWithoutExtension(local);
    final String name = stem.isEmpty ? 'subtitles' : stem;
    try {
      final String srt = subtitleTimelineToSrt(
        controller.wholePrimaryCues,
        shiftMs: delayMs,
      );
      if (await speechSource) await recordSpeechSubtitleText(srt);
      if (!context.mounted) return;
      await saveSubtitleSrt(
        context: context,
        srt: srt,
        fileName: delayMs == 0 ? '$name.srt' : '$name.synced.srt',
        initialDirectory: local == null ? null : p.dirname(local),
        refuseTarget: (String path) =>
            delayMs != 0 && source != null && p.equals(path, source)
            ? t.video_subtitle_studio_export_in_use
            : null,
      );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log('video.subtitleStudioExport', error, stack);
      _showOsd(
        t.video_subtitle_list_edit_failed,
        severity: ToastSeverity.error,
      );
    }
  }

  /// 打开字幕工作台（[openVideoSubtitleStudioPage]）。工作台读的都是播放器的现值
  /// （主 / 副字幕 cue、各自扣过调轴的等效位置、活画面），页面开着时随播放实时刷新；
  /// 动作全部复用本页既有路径，就地跑、进度与结果经 OSD 转给工作台显示。
  ///
  /// [autoFetchAudio]：在线流 / 网页档的生成面板打开即开始拉整集音频（「打开就生成字幕」
  /// 是用户在浏览器里明确点的；平时拉取要消耗流量，等用户点）。
  Future<void> _openSubtitleStudio(
    VideoPlayerController controller, {
    bool autoFetchAudio = false,
  }) async {
    // 工作台在这一程上打开：await 之后的入口判据都按它（换集后不按新一集判）。
    final VideoEpisodeSession session = _episodeSlot.current;
    // 主字幕语言随工具换轨变化（拆分 / 对轴另存的新档会被选中）：按 cue 列表身份缓存。
    // 按整份主字幕判（双语拆开显示时也算双语）。
    List<AudioCue> languageCues = controller.wholePrimaryCues;
    SubtitleContentLanguage detect(List<AudioCue> cues) =>
        detectSubtitleContentLanguage(
          <String>[
            for (final AudioCue c in cues)
              if (!c.isRenderOnly) subtitleCueTextWithLineBreaks(c),
          ].join('\n'),
        );
    SubtitleContentLanguage language = detect(languageCues);
    final WidgetBuilder timingPanel = _subtitleStudioTimingPanel();
    final bool canGenerate =
        _canTranscribeVideoSpeechOf(session) || _canRunSubtitlePipeline;
    final VideoSubtitleStudioAiReference? aiReference =
        await _subtitleStudioAiReference();
    if (!context.mounted || !identical(_controller, controller)) return;
    final WidgetBuilder? generatePanel = await _subtitleStudioGeneratePanel(
      controller,
      autoFetchAudio: autoFetchAudio,
    );
    if (!context.mounted || !identical(_controller, controller)) return;
    int studioPositionMs(int delayMs) => effectiveSubtitlePositionMs(
      _subtitleClockSinkMs(controller) ?? 0,
      delayMs,
    );
    final WidgetBuilder? picture = _subtitleStudioPicture(controller);
    // 工作台开着时控制器可能被换掉（换集重建）：旧页面的点按不落到新控制器上。
    bool live() => identical(_controller, controller);
    Future<void> guarded(Future<void> Function() action) async {
      if (live()) await action();
    }

    await openVideoSubtitleStudioPage(
      context: context,
      initialTask: autoFetchAudio ? VideoSubtitleStudioTask.source : null,
      playback: VideoSubtitleStudioPlayback(
        picture: picture,
        isPlaying: () => controller.isPlaying,
        togglePlay: () =>
            guarded(() => _togglePlayFromSubtitleTool(controller)),
        positionMs: () => _subtitleClockSinkMs(controller) ?? 0,
        durationMs: () => controller.durationMs ?? 0,
        seek: (int ms) => guarded(() => controller.seekMs(ms)),
        replayCue: (AudioCue cue) =>
            guarded(() => _replayCueOnce(controller, cue)),
      ),
      reference: VideoSubtitleStudioReference(
        // BUG-6126：跳句前导期的真实落点常在上一句。表格高亮、跟随和两轨对照
        // 与字幕渲染共同使用跳句快照；暂停时位置可能不动，仍要响应换句和调轴。
        listenable: Listenable.merge(<Listenable>[
          controller.positionMsListenable,
          controller,
        ]),
        primaryCues: () => controller.cues,
        exportSourcePath: () => session.isEpisodeCurrent
            ? _currentExternalSubtitleSelection() ?? _currentVideoPath
            : null,
        secondaryCues: () => controller.secondaryCues,
        primaryPositionMs: () => studioPositionMs(controller.delayMs),
        secondaryPositionMs: () =>
            studioPositionMs(controller.effectiveSecondaryDelayMs),
        primaryLanguage: () {
          final List<AudioCue> now = controller.wholePrimaryCues;
          if (!identical(now, languageCues)) {
            languageCues = now;
            language = detect(now);
          }
          return language;
        },
        delayMs: () => controller.delayMs,
        captureFrame: picture == null && controller.canCaptureFrame
            ? controller.screenshot
            : null,
        jumpToCue: (AudioCue cue) =>
            unawaited(guarded(() => controller.skipToCue(cue))),
        notice: () => switch (_osdNotifier.value) {
          null => null,
          final _VideoOsdMessage osd => VideoSubtitleStudioNotice(
            message: osd.message,
            severity: osd.severity,
          ),
        },
        noticeListenable: _osdNotifier,
      ),
      aiReference: aiReference,
      actions: VideoSubtitleStudioActions(
        // 网页档的字幕轨由站点与它自己的导入管（[VideoWebSubtitleTrackRows]）。
        searchOnline: !_driver.offersSubtitleFiles || _jimakuQuery() == null
            ? null
            : () => guarded(() => _openSubtitleWorkbench(controller)),
        importFile: !_driver.offersSubtitleFiles
            ? null
            : () => guarded(
                () => _driver.subtitleRoute.pickAndImportPrimary(controller),
              ),
        timingPanel: timingPanel,
        alignToCue: (AudioCue cue) =>
            guarded(() => _alignSubtitleCueToPlayhead(cue)),
        // 不看 [live]：改动认的是句子自己的字幕源，换了集 / 换了控制器也要写回去。成功不
        // 弹提示——结果就在眼前。
        editCue: _cueEditor.edit,
        loadWaveform: _canResolveSubtitleAlignAudioOf(session)
            ? _loadSubtitleWaveformSegment
            : null,
        restoreCue: _restoreCue,
        exportCopy: (BuildContext context) =>
            guarded(() => _exportStudioSubtitle(context, controller)),
        generate: canGenerate
            ? () => _openSubtitleGeneration(controller)
            : null,
        generatePanel: generatePanel,
        // 能不能拆由工作台按现在这份字幕的语言判（开着时会换字幕）。
        splitBilingual: () => _extractJapaneseFromBilingualSubtitle(controller),
        retime: _canTranscribeVideoSpeechOf(session)
            ? () => _retimeSubtitleWithSpeechModel(controller)
            : null,
        alignEmbedded: _currentVideoPath != null
            ? () => _alignSubtitleToEmbeddedTracks(controller)
            : null,
      ),
    );
  }

  /// 拆出双语字幕中的日语（反馈 E1pq561P2q）：当前主字幕的 cue 交给
  /// [extractJapaneseFromBilingual]（只删行、不改字、不动时间轴），结果另存一份新的
  /// SRT 并走既有外挂字幕链路选中——原字幕一个字节都不动，字幕轨列表里随时切回去。
  /// 远端视频走远端导入同一条链路（内存应用 + 按集记住选择），再上传给 host。
  Future<void> _extractJapaneseFromBilingualSubtitle(
    VideoPlayerController controller,
  ) async {
    final List<SubtitleTextCue> input = <SubtitleTextCue>[
      for (final AudioCue c in controller.wholePrimaryCues)
        if (!c.isRenderOnly && c.text.trim().isNotEmpty)
          SubtitleTextCue(
            startMs: c.startMs,
            endMs: c.endMs,
            text: subtitleCueTextWithLineBreaks(c),
          ),
    ];
    if (input.isEmpty) {
      _showOsd(
        t.video_subtitle_retime_no_track,
        severity: ToastSeverity.warning,
      );
      return;
    }
    final Future<bool> speechSource = _driver.isSpeechSubtitleTrack(
      secondary: false,
    );
    final BilingualSplitResult split = extractJapaneseFromBilingual(input);
    if (split.cues.isEmpty) {
      _showOsd(
        t.video_subtitle_studio_split_failed,
        severity: ToastSeverity.warning,
      );
      return;
    }
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    final String? videoPath = _currentVideoPath;
    // 网页档站内换集不走 [_episodeSlot]，按这一集的书判。
    final String bookUid = _activeBookUid;
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        loadSeq.isEpisodeCurrent &&
        _currentVideoPath == videoPath &&
        _activeBookUid == bookUid;
    // 远端片名直接拼进档名：「Re:Zero」这类带 `:` / `/` 的标题在 Windows 上写不出
    // 文件（或被当成子目录），先按全仓唯一的文件名安全化规则清洗。
    final String rawBaseName = _driver.namesSubtitleFilesByTitle
        ? (_title ?? _driver.sourceTitle ?? '')
        : p.basenameWithoutExtension(videoPath ?? '');
    final String safeBaseName = safeWindowsFileName(rawBaseName).trim();
    final String baseName = safeBaseName.isEmpty ? 'subtitle' : safeBaseName;
    final String videoKey = sha256
        .convert(utf8.encode('$_activeBookUid|$videoPath|$_currentEpisode'))
        .toString()
        .substring(0, 8);
    try {
      final Directory directory = await AppPaths.videoSubtitlesDirectory();
      await directory.create(recursive: true);
      final String target = p.join(
        directory.path,
        '$baseName.ja-split-$videoKey.srt',
      );
      final String splitText = subtitleTextCuesToSrt(split.cues);
      // 只删行不改字：识别出来的字幕拆出来的这份也还是识别出来的。
      if (await speechSource) await recordSpeechSubtitleText(splitText);
      await File(target).writeAsString(splitText, flush: true);
      if (!isCurrent()) return;
      // 网页档：与手机下载的字幕同一条路，作为一条本机轨并进站点轨并选中。
      await _driver.adoptSplitSubtitle(
        controller,
        target,
        isCurrent: isCurrent,
      );
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'video.subtitleBilingualSplit',
        error,
        stack,
      );
      if (isCurrent()) {
        _showOsd(t.video_subtitle_import_failed, severity: ToastSeverity.error);
      }
      return;
    }
    if (!isCurrent()) return;
    _showOsd(
      t.video_subtitle_studio_split_done(
        kept: split.cues.length,
        dropped: split.droppedCues,
      ),
      severity: ToastSeverity.success,
    );
  }

  /// 本机播放器接上拆出来的日文字幕 [target]：远端 / 原盘只在内存应用，本机按导入走。
  Future<void> _adoptSplitSubtitleIntoPlayer(
    VideoPlayerController controller,
    String target, {
    required bool Function() isCurrent,
  }) async {
    if (_backend.subtitleAppliesInMemory) {
      _registerImportedSubtitleSource(target);
      if (await _applyRemoteSubtitle(controller, target)) {
        if (!isCurrent()) return;
        unawaited(_uploadRemoteSubtitleToHost(target));
      }
    } else {
      await _importExternalSubtitle(controller, target);
    }
  }

  /// 「生成字幕」入口（反馈 6Tj3ECtB0Q：原来两个入口功能重叠）。管线能跑时打开管线
  /// 面板，面板里多一项「保存字幕文件」：开 = 管线（原「生成日语字幕」），关 = 本机
  /// 转录弹层（原「语音识别生成字幕」，可选转录完自动 AI 校对）。只有一条路能走时
  /// 直接走那条，不多弹一层。
  Future<void> _openSubtitleGeneration(VideoPlayerController controller) async {
    // 原盘会话里当前 title 抽不了（AACS 没密钥 / 多角度 / 片段缺失 / 菜单在前台）时
    // 两条路都读不到音轨：直接说明原因，不静默无反应。远端原盘的 title 由 host 读盘。
    if (!_discSubtitleAudioAllowed(controller)) return;
    // 生成在这一程上发起：await 之后选哪条管线按它（换集后不按新一集判）。
    final VideoEpisodeSession session = _episodeSlot.current;
    final bool canTranscribe = _canTranscribeVideoSpeechOf(session);
    if (!_canRunSubtitlePipeline) {
      if (canTranscribe) await _generateSubtitleWithSpeechModel(controller);
      return;
    }
    final VideoSubtitleInAppTranscribe? inApp = canTranscribe
        ? ({required bool proofread}) => unawaited(
            _generateSubtitleWithSpeechModel(
              controller,
              autoProofread: proofread,
            ),
          )
        : null;
    await _driver.openSubtitlePipeline(
      controller,
      session: session,
      inApp: inApp,
    );
  }

  /// 本机库书 / 原盘会话的字幕生成管线（[_LibrarySubtitleRoute.openPipeline]）：远端原盘
  /// title 由放盘的 host 跑，其余在本机跑。
  Future<void> _openLibrarySubtitlePipeline(
    VideoPlayerController controller, {
    required VideoSubtitleInAppTranscribe? inApp,
  }) async {
    final RemoteDiscHostTitle? discTitle = _remoteDiscHostTitle();
    if (discTitle != null) {
      await _openRemoteDiscSubtitlePipeline(
        controller,
        discTitle,
        onTranscribeInApp: inApp,
      );
    } else {
      await _openJapaneseSubtitlePipeline(controller, onTranscribeInApp: inApp);
    }
  }

  /// 远端流的字幕生成管线（[_RemoteSubtitleRoute.openPipeline]）：互联 host 上的视频在
  /// host 上跑，其它在线流先拉整集音频再在本机跑。
  Future<void> _openRemoteSubtitlePipeline(
    RemoteVideoPlaybackBackend remote,
    VideoPlayerController controller, {
    required VideoEpisodeSession session,
    required VideoSubtitleInAppTranscribe? inApp,
  }) async {
    if (_remoteHostVideoTargetOf(session) == null) {
      await _openStreamSubtitlePipeline(
        remote,
        controller,
        onTranscribeInApp: inApp,
      );
    } else {
      await _openRemoteJapaneseSubtitlePipeline(
        remote,
        controller,
        onTranscribeInApp: inApp,
      );
    }
  }

  /// 从视频音轨生成文字字幕，允许无字幕或仅有 PGS 的视频直接进入查词和制卡链路。
  ///
  /// [transcribe] 见 [_transcribeVideoSpeech]。[autoProofread]：转录完自动 AI 校对一次
  /// （「生成字幕」面板里关了保存、开了 AI 校对）。
  Future<void> _generateSubtitleWithSpeechModel(
    VideoPlayerController controller, {
    _VideoSpeechTranscriber? transcribe,
    bool autoProofread = false,
  }) async {
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    final String? videoPath = _currentVideoPath;
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        loadSeq.isEpisodeCurrent &&
        _currentVideoPath == videoPath;

    try {
      final String? transcriptSrt = await _transcribeVideoSpeech(
        controller,
        transcribe: transcribe,
        autoProofread: autoProofread,
      );
      // 转录可能持续数分钟；取消、换集或重建播放器后保留产物，但不串到新视频。
      if (transcriptSrt == null || !isCurrent()) return;
      final Directory directory = await AppPaths.videoSubtitlesDirectory();
      final String videoKey = sha256
          .convert(utf8.encode('$_activeBookUid|$videoPath|$_currentEpisode'))
          .toString()
          .substring(0, 12);
      final String target = p.join(
        directory.path,
        '$kSpeechSubtitleFilePrefix$videoKey-'
        '${DateTime.now().microsecondsSinceEpoch}.srt',
      );
      await directory.create(recursive: true);
      await File(transcriptSrt).copy(target);
      await recordSpeechSubtitleFile(target);
      if (!isCurrent()) return;
      if (_backend.subtitleAppliesInMemory) {
        _registerImportedSubtitleSource(target);
        if (await _applyRemoteSubtitle(controller, target)) {
          if (!isCurrent()) return;
          await _setDelayMs(0);
          if (!isCurrent()) return;
          unawaited(_uploadRemoteSubtitleToHost(target));
        }
      } else {
        await _importExternalSubtitle(controller, target);
        if (!isCurrent()) return;
        if (controller.cues.isNotEmpty && _currentSubtitleSource == target) {
          await _setDelayMs(0);
        }
      }
    } on Exception catch (error, stack) {
      ErrorLogService.instance.log(
        'video.subtitleSpeechGeneration',
        error,
        stack,
      );
      if (isCurrent()) {
        _showOsd(t.video_subtitle_import_failed, severity: ToastSeverity.error);
      }
    }
  }

  /// 「生成字幕」管线面板（[showVideoSubtitleGenerateSheet]）：编排全在
  /// [AppVideoSubtitleService]（与合集页整季、桌面 CLI 同一个服务），这里只解析当前这
  /// 一集的目标，并在任务结束后把产物切成当前字幕（面板关掉了也照样切）。
  /// [onTranscribeInApp] 见 [_openSubtitleGeneration]。
  Future<void> _openJapaneseSubtitlePipeline(
    VideoPlayerController controller, {
    VideoSubtitleInAppTranscribe? onTranscribeInApp,
  }) async {
    // 原盘多角度 title 是带当前角度的抽取路径（[_localPipelineMediaPath]）。
    final String? videoPath = _localPipelineMediaPath;
    if (videoPath == null || !_driver.hasDeviceVideoFile) return;
    final AppVideoSubtitleService service = appVideoSubtitleService(appModel);
    final AppVideoSubtitleTarget target;
    try {
      // 库里没有这一行（直接打开的文件）时按文件解析，同样走完整管线。
      target = await service.resolvePlaying(
        _activeBookUid,
        videoPath: videoPath,
        title: _title ?? p.basenameWithoutExtension(videoPath),
        // 识别正在听的那条轨（与「仅本机转录」同口径）。
        audioTrack: controller.currentAudioStreamIndex,
      );
    } on AppVideoSubtitleTargetNotFound {
      // 管线认不到这一集（文件已不在本机）时本机转录照样能用：直接走那条。
      if (onTranscribeInApp != null) {
        await _generateSubtitleWithSpeechModel(controller);
        return;
      }
      _showOsd(
        t.video_subtitle_ai_no_local_episodes,
        severity: ToastSeverity.error,
      );
      return;
    }
    if (!context.mounted || _localPipelineMediaPath != videoPath) return;
    await showVideoSubtitleGenerateSheet(
      context: context,
      service: service,
      target: target,
      prefs: PrefsRepoVideoSubtitleGeneratePrefs(appModel.prefsRepo),
      openAiSettings: pushAiSettingsPage,
      onJobStarted: (AppVideoSubtitleJob job) =>
          unawaited(_applyPipelineSubtitleWhenDone(controller, job, videoPath)),
      onTranscribeInApp: onTranscribeInApp,
      // 播放器里正对照着的其它语言字幕交给 AI 校对当参考（工作台的「参考」不只给人看）。
      pinnedEvidence: () => _playerSubtitleEvidence(controller, videoPath),
    );
  }

  /// 互联远端视频：在放视频的 host 上跑同一条管线（[RemoteVideoSubtitleService]），
  /// AI 用 host 自己的指派；结束后取回的 SRT 走「远端视频加外挂字幕」同一条路加载。
  /// host 播放列表的第 N 集带集下标交给 host（host 按集解析那一集的文件）。
  Future<void> _openRemoteJapaneseSubtitlePipeline(
    RemoteVideoPlaybackBackend remote,
    VideoPlayerController controller, {
    VideoSubtitleInAppTranscribe? onTranscribeInApp,
  }) async {
    final InterconnectHostVideoTarget? host = _remoteHostVideoTarget();
    if (host == null) return;
    final (
      InterconnectSyncBackend _,
      String videoId,
      HostEpisodeIndex episode,
    ) = host;
    await showRemoteVideoSubtitleSheet(
      context: context,
      service: appRemoteVideoSubtitleService(appModel.database),
      target: _remoteHostSubtitleTarget(
        remote,
        videoId,
        episode,
        audioTrack: controller.currentAudioStreamIndex,
        audioLanguages: _audioTrackLanguagesOf(controller),
      ),
      prefs: PrefsRepoVideoSubtitleGeneratePrefs(appModel.prefsRepo),
      onJobStarted: (RemoteVideoSubtitleJob job) => unawaited(
        _applyRemotePipelineSubtitleWhenDone(controller, job, videoId, episode),
      ),
      onTranscribeInApp: onTranscribeInApp,
    );
  }

  /// 播放器当前片源真实音轨（去掉 libmpv 的 auto/no 伪轨）的语言标签，远端面板猜
  /// 识别语言用（[RemoteVideoSubtitleTarget.languageGuess]）。没标签的轨不列。
  List<String> _audioTrackLanguagesOf(VideoPlayerController controller) =>
      <String>[
        for (final AudioTrack track in controller.audioTracks)
          if (track.id != 'auto' &&
              track.id != 'no' &&
              (track.language ?? '').trim().isNotEmpty)
            track.language!.trim(),
      ];

  /// host 管线的单集目标：host 上的 ([videoId], 集下标 [episode])。播放列表的集名取剧集
  /// 面板那一集的名字（与选集列表同口径），单视频 / 合集成员取视频标题。[audioTrack] 是
  /// 播放器当前音轨（0 起的音轨序号）：远端直传播放的就是 host 上这份文件，序号与 host
  /// ffmpeg 的 `0:a:N` 同口径（转码流只有一条音轨，[VideoPlayerController.currentAudioStreamIndex]
  /// 为 null，host 按语言挑）。
  RemoteVideoSubtitleTarget _remoteHostSubtitleTarget(
    RemoteVideoPlaybackBackend remote,
    String videoId,
    HostEpisodeIndex episode, {
    int? audioTrack,
    List<String> audioLanguages = const <String>[],
  }) {
    // host 播放列表时选集列表与 host 集序号一一对应；合集 / 流媒体书每个成员 host 侧恒 0。
    final _PlaylistEpisodeRef? ref =
        !remote.isCollection &&
            !_streamBookEpisodes &&
            _isPlaylist &&
            episode.value < _episodes.length
        ? _episodes[episode.value]
        : null;
    final String title =
        (ref == null ? null : ref.displayTitle ?? ref.title) ??
        _title ??
        remote.info.title;
    return RemoteVideoSubtitleTarget(
      title: title,
      audioLanguages: audioLanguages,
      episodes: <RemoteVideoSubtitleEpisode>[
        RemoteVideoSubtitleEpisode(
          videoId: videoId,
          episodeIndex: episode,
          title: title,
          audioTrack: audioTrack,
        ),
      ],
    );
  }

  /// 远端原盘会话：当前 title 交给放盘的 host 跑同一条管线（host 读它盘上的 `.mpls`，
  /// 产物落 host 的 `disc_out`、随任务产物取回），结束后在本机内存里选中。
  Future<void> _openRemoteDiscSubtitlePipeline(
    VideoPlayerController controller,
    RemoteDiscHostTitle title, {
    VideoSubtitleInAppTranscribe? onTranscribeInApp,
  }) async {
    await showRemoteVideoSubtitleSheet(
      context: context,
      service: appRemoteVideoSubtitleService(appModel.database),
      target: _remoteDiscSubtitleTarget(
        title,
        audioTrack: controller.currentAudioStreamIndex,
        audioLanguages: _audioTrackLanguagesOf(controller),
      ),
      prefs: PrefsRepoVideoSubtitleGeneratePrefs(appModel.prefsRepo),
      onJobStarted: (RemoteVideoSubtitleJob job) => unawaited(
        _applyRemoteDiscPipelineSubtitleWhenDone(controller, job, title),
      ),
      onTranscribeInApp: onTranscribeInApp,
    );
  }

  /// 远端原盘 title 的单集目标：名字取「盘名 · 播放列表号」（远端 title 没有库行标题）。
  /// [audioTrack] 是播放器当前音轨，与按（盘, title）裁音频（`clipaudio?discTitle=`）同口径。
  RemoteVideoSubtitleTarget _remoteDiscSubtitleTarget(
    RemoteDiscHostTitle title, {
    int? audioTrack,
    List<String> audioLanguages = const <String>[],
  }) {
    final String disc = _driver.discSource?.title ?? _title ?? '';
    final String name = p.basenameWithoutExtension(title.memberPath);
    final String label = disc.isEmpty ? name : '$disc · $name';
    return RemoteVideoSubtitleTarget(
      title: label,
      audioLanguages: audioLanguages,
      episodes: <RemoteVideoSubtitleEpisode>[
        RemoteVideoSubtitleEpisode(
          videoId: title.videoId,
          discTitle: title.discTitle,
          title: label,
          audioTrack: audioTrack,
        ),
      ],
    );
  }

  /// 远端原盘的 host 任务结束后：还是同一次加载、同一个原盘 title 世代、页面仍停在
  /// （盘, title）[title] 上，就登记取回的字幕并在内存里选中（调轴归零）。换了 title
  /// （包括同一个播放列表号的另一次进入）都不挂。
  Future<void> _applyRemoteDiscPipelineSubtitleWhenDone(
    VideoPlayerController controller,
    RemoteVideoSubtitleJob job,
    RemoteDiscHostTitle title,
  ) async {
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    final int generation = controller.discTitleGeneration;
    await job.done;
    if (!mounted ||
        !identical(_controller, controller) ||
        !loadSeq.isEpisodeCurrent ||
        controller.discTitleGeneration != generation ||
        _remoteDiscHostTitle() != title ||
        job.status != RemoteVideoSubtitleJobStatus.succeeded) {
      return;
    }
    final RemoteVideoSubtitleEpisodeProgress? episode = job.episodes
        .firstWhereOrNull(
          (RemoteVideoSubtitleEpisodeProgress e) =>
              e.episode.matchesDiscTitle(title.videoId, title.discTitle),
        );
    final String? path = episode?.subtitle?.path;
    if (path == null) {
      final String? label = episode == null
          ? null
          : remoteVideoSubtitleEpisodeResultLabel(episode);
      if (label != null) _showOsd(label, severity: ToastSeverity.warning);
      return;
    }
    _registerImportedSubtitleSource(path);
    if (await _applyRemoteSubtitle(controller, path)) {
      if (!mounted) return;
      await _setDelayMs(0);
    }
  }

  /// 远端任务结束后：页面还停在 host 上的这一集（[videoId], 集下标 [episodeIndex]）就
  /// 加载取回的 SRT（并入字幕轨列表、调轴归零）。host 已经在它那边那一集的视频旁写了
  /// 字幕，这里不再上传回去。
  Future<void> _applyRemotePipelineSubtitleWhenDone(
    VideoPlayerController controller,
    RemoteVideoSubtitleJob job,
    String videoId,
    HostEpisodeIndex episodeIndex,
  ) async {
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    await job.done;
    if (!mounted ||
        !identical(_controller, controller) ||
        !loadSeq.isEpisodeCurrent ||
        job.status != RemoteVideoSubtitleJobStatus.succeeded) {
      return;
    }
    // 换集（同一播放列表的另一集同 videoId）后不能把这一集的字幕挂到别的集上：
    // loadSeq 仍是当前一程（上面已查），再核这一程在 host 上的定位就是发起时那一集。
    final InterconnectHostVideoTarget? current = _remoteHostVideoTargetOf(
      loadSeq,
    );
    if (current == null ||
        current.$2 != videoId ||
        current.$3 != episodeIndex) {
      return;
    }
    final RemoteVideoSubtitleEpisodeProgress? episode = job.episodes
        .firstWhereOrNull(
          (RemoteVideoSubtitleEpisodeProgress e) =>
              e.episode.matches(videoId, episodeIndex),
        );
    final String? path = episode?.subtitle?.path;
    if (path == null) {
      final String? label = episode == null
          ? null
          : remoteVideoSubtitleEpisodeResultLabel(episode);
      if (label != null) _showOsd(label, severity: ToastSeverity.warning);
      return;
    }
    _registerImportedSubtitleSource(path);
    if (await _applyRemoteSubtitle(controller, path)) {
      if (!mounted) return;
      await _setDelayMs(0);
    }
  }

  /// 管线结束后：这一集导出了字幕且页面还停在这一集，就选中它（落库 + 加载 + 并入
  /// 字幕轨列表）；跳过了（同名字幕都已存在 / 判为歌曲……）就说明原因。
  ///
  /// [videoPath] 是管线读的媒体路径（原盘多角度 title 带角度，见
  /// [_localPipelineMediaPath]），用来在结果里认出这一集；「还停在这一集」按它去掉角度
  /// 后的这一集身份与页面的 [_currentVideoPath]（原盘是不带角度的 title）比——各角度
  /// 共用 title 的时间轴，中途换了角度产物照样对得上。
  Future<void> _applyPipelineSubtitleWhenDone(
    VideoPlayerController controller,
    AppVideoSubtitleJob job,
    String videoPath,
  ) async {
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    await job.done;
    if (!mounted ||
        !identical(_controller, controller) ||
        !loadSeq.isEpisodeCurrent ||
        _currentVideoPath != discAngleBaseMemberPath(videoPath) ||
        job.status != AppVideoSubtitleJobStatus.succeeded) {
      return;
    }
    final VideoSubtitleEpisodeResult? result = job.result?.episodes
        .firstWhereOrNull(
          (VideoSubtitleEpisodeResult r) => p.equals(r.videoPath, videoPath),
        );
    if (result == null) return;
    final String? output = result.outputPath;
    if (!result.exported || output == null) {
      _showOsd(
        videoSubtitleEpisodeStatusLabel(result, language: job.options.language),
        severity: ToastSeverity.warning,
      );
      return;
    }
    final bool applied = await _selectSubtitleSource(
      controller,
      SubtitleSource.external(externalPath: output, label: p.basename(output)),
    );
    if (!applied || !mounted) return;
    _registerImportedSubtitleSource(output);
    await _setDelayMs(0);
  }

  /// 在线流当前这一集整集音频副本的身份：键（来源 + 视频 id + 集下标 + 音轨，见
  /// [videoStreamSubtitleAudioKey]）与标题（副本 / 导出字幕的文件名用）。不是可拉的
  /// 在线流时 null。
  ({String key, String title, String videoId, RemoteVideoClient client})?
  _streamWholeAudioIdentity(RemoteVideoPlaybackBackend remote) {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !_streamWholeAudioAvailable) return null;
    final ({
      String sourceId,
      String videoId,
      String title,
      RemoteVideoClient client,
    })
    source = remote.subtitleSources.streamWholeAudioIdentity(
      _episodeSlot.current.identity,
    );
    final ({String url, bool audioOnly})? audio =
        currentVideoStreamSubtitleAudio(
          miningSource: controller.miningSource,
          miningAudioSource: controller.miningAudioSource,
        );
    if (audio == null) return null;
    return (
      key: videoStreamSubtitleAudioKey(
        sourceId: source.sourceId,
        videoId: source.videoId,
        episode: remote.isCollection || _streamBookEpisodes
            ? 0
            : _currentEpisode,
        audioTrack:
            '${audio.audioOnly ? 'ext' : 'a'}:'
            '${controller.currentAudioStreamIndex ?? '-'}',
      ),
      title: _title ?? source.title,
      videoId: source.videoId,
      client: source.client,
    );
  }

  /// 开拉前现取输入：来源能现取地址（[RemoteVideoSubtitleAudioRefresh]：在线源的短 TTL
  /// 签名链接）就现取一条，否则读当前播放的地址（媒体服务器 / 云盘流的地址不过期）；
  /// 需要时登记本机中继（与制卡同一判据 [videoMiningInputUsesPlaybackRelay]）。
  Future<VideoStreamSubtitleAudioInput> _prepareStreamWholeAudio(
    VideoPlayerController controller,
    RemoteVideoClient client,
    String videoId,
  ) async {
    final ({String url, bool audioOnly})? current =
        currentVideoStreamSubtitleAudio(
          miningSource: controller.miningSource,
          miningAudioSource: controller.miningAudioSource,
        );
    if (current == null) {
      throw const VideoStreamSubtitleAudioUnavailable('no stream source');
    }
    String url = current.url;
    Map<String, String> headers = _streamHttpHeaderFields;
    bool audioOnly = current.audioOnly;
    final Object refreshable = client;
    if (refreshable is RemoteVideoSubtitleAudioRefresh) {
      final RemoteVideoSubtitleAudio fresh = await refreshable
          .freshSubtitleAudio(
            videoId,
            currentAudioUrl: current.audioOnly ? current.url : null,
          );
      url = fresh.url;
      headers = fresh.headers;
      audioOnly = fresh.audioOnly;
    }
    final int? audioStreamIndex = audioOnly
        ? null
        : controller.currentAudioStreamIndex;
    final int? audioStreamCount = audioOnly
        ? null
        : controller.realAudioStreamCount;
    if (videoMiningInputUsesPlaybackRelay(
      remoteClient: client,
      mediaSource: url,
    )) {
      final ({String url, Future<void> ready}) relayed = relayFfmpegRemoteInput(
        url,
        // 音视频同轨的流与播放器打开的是同一种容器；纯音频流（YouTube audio-only /
        // 扩展的外挂音轨）播放器不单独报容器——扩展给的外挂音轨常是分片伪装成图片的
        // HLS（反馈 MvAdeotHAK），不能当「不是 HLS」，交给登记时按正文判。
        isHls: audioOnly ? null : controller.isHlsStream(),
        headers: headers,
      );
      await relayed.ready;
      url = relayed.url;
    }
    return VideoStreamSubtitleAudioInput(
      url: url,
      headers: headers,
      audioStreamIndex: audioStreamIndex,
      audioStreamCount: audioStreamCount,
    );
  }

  /// 开拉这一集的整集音频（同一集已在拉就接上那一次）；不是可拉的在线流时 null。
  VideoStreamSubtitleAudioStaging? _startStreamWholeAudio(
    RemoteVideoPlaybackBackend remote,
  ) {
    final VideoPlayerController? controller = _controller;
    final ({
      String key,
      String title,
      String videoId,
      RemoteVideoClient client,
    })?
    id = _streamWholeAudioIdentity(remote);
    if (controller == null || id == null) return null;
    return appVideoStreamSubtitleAudioStager.start(
      key: id.key,
      title: id.title,
      durationMs: controller.durationMs ?? 0,
      prepare: () =>
          _prepareStreamWholeAudio(controller, id.client, id.videoId),
    );
  }

  /// 这一集的整集音频副本：已拉好直接用；否则在进度对话框里拉（可取消）。取消返回
  /// null；失败记日志、提示原因后返回 null。
  Future<File?> _stageStreamWholeAudioWithDialog(
    RemoteVideoPlaybackBackend remote,
  ) async {
    final ({
      String key,
      String title,
      String videoId,
      RemoteVideoClient client,
    })?
    id = _streamWholeAudioIdentity(remote);
    if (id == null) return null;
    return _stageWholeAudioWithDialog(
      key: id.key,
      title: id.title,
      start: () => _startStreamWholeAudio(remote),
      logTag: 'video.streamSubtitleAudio',
    );
  }

  /// 整集音频副本（[key] / [title] 见 `videoStreamSubtitleAudioFileIn`）：已拉好直接用；
  /// 否则 [start] 开拉（同一集已在拉就接上那一次），在进度对话框里等（可取消）。取消
  /// 返回 null；失败按 [logTag] 记日志、OSD 提示原因后返回 null。在线流与网页档共用
  /// （对话框本体 [stageVideoStreamSubtitleAudioWithDialog] 与内置网页播放器页共用）。
  Future<File?> _stageWholeAudioWithDialog({
    required String key,
    required String title,
    required VideoStreamSubtitleAudioStaging? Function() start,
    required String logTag,
  }) => stageVideoStreamSubtitleAudioWithDialog(
    context,
    key: key,
    title: title,
    start: start,
    logTag: logTag,
    onUnavailable: (String message) {
      if (mounted) _showOsd(message, severity: ToastSeverity.error);
    },
  );

  /// 在线流这一集的管线目标：[audio] 是整集音频副本；作品身份按来源给的作品名
  /// （[remoteVideoWorkTitle]：在线源的合集名），产物落 app 字幕目录，结束后记成这一集
  /// 的字幕选择（按集的 prefs，页面关了也生效），参考画面从播放中的流里抽。副本已被
  /// 清掉（存储页清理）时 null。
  Future<AppVideoSubtitleTarget?> _streamSubtitleTarget(
    RemoteVideoPlaybackBackend remote,
    VideoPlayerController controller,
    File audio,
  ) async {
    final ({
      String key,
      String title,
      String videoId,
      RemoteVideoClient client,
    })?
    id = _streamWholeAudioIdentity(remote);
    if (id == null) return null;
    final RemoteVideoInfo info = remote.info;
    final AppModel model = appModel;
    final EpisodeProgressKey subKey = _currentProgressKey;
    final VideoSubtitleStore subtitleStore = _subtitleStore;
    final String? frameVideo = controller.miningSource;
    final Map<String, String> frameHeaders = _streamHttpHeaderFields;
    final RemoteVideoClient client = id.client;
    final bool frameRelay =
        frameVideo != null &&
        videoMiningInputUsesPlaybackRelay(
          remoteClient: client,
          mediaSource: frameVideo,
        );
    final Future<bool> frameHls = controller.isHlsStream();
    try {
      return await appVideoSubtitleService(model).resolveStream(
        audioPath: audio.path,
        title: id.title,
        key: id.key,
        exportDir: videoStreamSubtitleExportDirUnder(
          await AppPaths.videoSubtitlesDirectory(),
        ),
        workTitle: remoteVideoWorkTitle(info),
        contentLanguage: controller.currentAudioLanguage,
        remember: (String subtitlePath) =>
            subtitleStore.savePrimary(subKey, SubtitleTrackFile(subtitlePath)),
        frameSource: frameVideo == null
            ? null
            : videoStreamSubtitleFrameSource(
                headers: frameHeaders,
                input: () async {
                  if (!frameRelay) return frameVideo;
                  final ({String url, Future<void> ready}) relayed =
                      relayFfmpegRemoteInput(
                        frameVideo,
                        isHls: frameHls,
                        headers: frameHeaders,
                      );
                  await relayed.ready;
                  return relayed.url;
                },
              ),
      );
    } on AppVideoSubtitleTargetNotFound {
      return null;
    }
  }

  /// 在线流：先把整集音频拉到本机（进度对话框，可取消），再打开与本机视频同一个管线
  /// 面板；任务结束后把产物切成当前字幕（面板关掉了也照样切）。
  /// [onTranscribeInApp] 见 [_openSubtitleGeneration]。
  Future<void> _openStreamSubtitlePipeline(
    RemoteVideoPlaybackBackend remote,
    VideoPlayerController controller, {
    VideoSubtitleInAppTranscribe? onTranscribeInApp,
  }) async {
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    final String? key = _streamWholeAudioIdentity(remote)?.key;
    if (key == null) return;
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        loadSeq.isEpisodeCurrent &&
        _streamWholeAudioIdentity(remote)?.key == key;
    final File? audio = await _stageStreamWholeAudioWithDialog(remote);
    if (audio == null || !isCurrent()) return;
    final AppVideoSubtitleTarget? target = await _streamSubtitleTarget(
      remote,
      controller,
      audio,
    );
    if (target == null || !isCurrent() || !context.mounted) return;
    await showVideoSubtitleGenerateSheet(
      context: context,
      service: appVideoSubtitleService(appModel),
      target: target,
      prefs: PrefsRepoVideoSubtitleGeneratePrefs(appModel.prefsRepo),
      openAiSettings: pushAiSettingsPage,
      onJobStarted: (AppVideoSubtitleJob job) => unawaited(
        _applyStreamPipelineSubtitleWhenDone(
          remote,
          controller,
          job,
          audio.path,
          key,
        ),
      ),
      onTranscribeInApp: onTranscribeInApp,
      // 播放器里正对照着的其它语言字幕交给 AI 校对当参考（按副本路径对上这一集）。
      pinnedEvidence: () => _playerSubtitleEvidence(controller, audio.path),
    );
  }

  /// 工作台内嵌的在线流生成面板：先拉整集音频（[VideoStreamSubtitleAudioPanel]，有进度、
  /// 可取消，已拉好 / 正在拉时直接接上），拉好后原地换成本机管线面板。换了集 / 播放器
  /// 重建之后不再开拉、不再出面板。
  WidgetBuilder? _streamSubtitleStudioPanel(
    RemoteVideoPlaybackBackend remote,
    VideoPlayerController controller,
    VideoSubtitleInAppTranscribe? inApp, {
    bool autoFetchAudio = false,
  }) {
    final ({
      String key,
      String title,
      String videoId,
      RemoteVideoClient client,
    })?
    id = _streamWholeAudioIdentity(remote);
    if (id == null) return null;
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        loadSeq.isEpisodeCurrent &&
        _streamWholeAudioIdentity(remote)?.key == id.key;
    final AppVideoSubtitleService service = appVideoSubtitleService(appModel);
    return (BuildContext context) => VideoStreamSubtitleAudioPanel(
      autoStart: autoFetchAudio,
      existing: () => appVideoStreamSubtitleAudioStager.existing(
        key: id.key,
        title: id.title,
      ),
      inflight: () => appVideoStreamSubtitleAudioStager.inflight(id.key),
      start: () => isCurrent() ? _startStreamWholeAudio(remote) : null,
      onFailed: (Object error, StackTrace stack) => ErrorLogService.instance
          .log('video.streamSubtitleAudio', error, stack),
      ready: (File audio) async {
        if (!isCurrent()) return null;
        final AppVideoSubtitleTarget? target = await _streamSubtitleTarget(
          remote,
          controller,
          audio,
        );
        if (target == null || !isCurrent()) return null;
        // 参考点「开始」时现取（工作台里会换字幕、调时间）；换了集就不给。
        Map<String, List<SubtitleEvidenceTrack>> pinnedEvidence() => isCurrent()
            ? _playerSubtitleEvidence(controller, audio.path)
            : const <String, List<SubtitleEvidenceTrack>>{};
        return (BuildContext context) => VideoSubtitleGenerateSheet(
          embedded: true,
          service: service,
          target: target,
          prefs: PrefsRepoVideoSubtitleGeneratePrefs(appModel.prefsRepo),
          openAiSettings: pushAiSettingsPage,
          onJobStarted: (AppVideoSubtitleJob job) => unawaited(
            _applyStreamPipelineSubtitleWhenDone(
              remote,
              controller,
              job,
              audio.path,
              id.key,
            ),
          ),
          onTranscribeInApp: inApp,
          pinnedEvidence: pinnedEvidence,
        );
      },
    );
  }

  /// 在线流的管线结束后：页面还停在同一个视频、同一次加载（[_episodeSlot] 与整集
  /// 音频身份 [streamKey] 都没变）就加载产物（并入字幕轨列表、记住选择、调轴归零），
  /// 与远端「加外挂字幕」同一条路；跳过了就说明原因。
  Future<void> _applyStreamPipelineSubtitleWhenDone(
    RemoteVideoPlaybackBackend remote,
    VideoPlayerController controller,
    AppVideoSubtitleJob job,
    String audioPath,
    String streamKey,
  ) async {
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    await job.done;
    if (!mounted ||
        !identical(_controller, controller) ||
        !loadSeq.isEpisodeCurrent ||
        _streamWholeAudioIdentity(remote)?.key != streamKey ||
        job.status != AppVideoSubtitleJobStatus.succeeded) {
      return;
    }
    final VideoSubtitleEpisodeResult? result = job.result?.episodes
        .firstWhereOrNull(
          (VideoSubtitleEpisodeResult r) => p.equals(r.videoPath, audioPath),
        );
    if (result == null) return;
    final String? output = result.outputPath;
    if (!result.exported || output == null) {
      _showOsd(
        videoSubtitleEpisodeStatusLabel(result, language: job.options.language),
        severity: ToastSeverity.warning,
      );
      return;
    }
    _registerImportedSubtitleSource(output);
    if (await _applyRemoteSubtitle(controller, output)) {
      if (!mounted) return;
      await _setDelayMs(0);
    }
  }

  /// ASR 只接单音轨文件；先抽当前所选音轨，避免双语盘识别到默认配音。
  ///
  /// [transcribe] 替换最后「把这条音轨转成 SRT」那一步：缺省弹转录弹层
  /// （[showAsrTranscribeSheet]，模型下载 / 语言 / 进度 / 取消都在里面）；桌面 CLI
  /// 传无界面的同一转录服务（见 [_VideoPagePlaybackRemote]）。抽音轨与之后的落盘 /
  /// 选中链路不变。
  Future<String?> _transcribeVideoSpeech(
    VideoPlayerController controller, {
    _VideoSpeechTranscriber? transcribe,
    bool autoProofread = false,
  }) async {
    if (!_discSubtitleAudioAllowed(controller)) return null;
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        loadSeq.isEpisodeCurrent;
    final _SubtitleTimingAudio? audio = await _resolveSubtitleTimingAudio();
    if (audio == null || !isCurrent()) return null;
    String audioPath = audio.path;
    if (audio.audioStreamCount != null) {
      final int durationMs = controller.durationMs ?? 0;
      if (durationMs <= 0) return null;
      _showSubtitleLoadingOverlay(origin: VideoSubtitlePickOrigin.player);
      try {
        final String key = 'asr|${audio.path}|${audio.audioStreamIndex}';
        final Future<String?> fetch = _remoteTimingAudioFetches.putIfAbsent(
          key,
          () async {
            final Directory timingAudio = await AppPaths.areaDirectory(
              AppStorageArea.timingAudioTemp,
            );
            return extractAudioSegmentViaFfmpeg(
              inputPath: audio.path,
              startMs: 0,
              endMs: durationMs,
              outputPath: p.join(
                timingAudio.path,
                'speech_${DateTime.now().microsecondsSinceEpoch}.aac',
              ),
              audioStreamIndex: audio.audioStreamIndex,
              audioStreamCount: audio.audioStreamCount,
              timeout: Duration(milliseconds: durationMs + 120000),
            );
          },
        );
        final String? extracted = await fetch;
        if (!isCurrent()) return null;
        if (extracted == null) {
          _remoteTimingAudioFetches.remove(key);
          _showOsd(
            t.video_subtitle_import_failed,
            severity: ToastSeverity.error,
          );
          return null;
        }
        audioPath = extracted;
      } finally {
        _hideSubtitleLoadingOverlay();
      }
    }
    if (!isCurrent() || !context.mounted) return null;
    if (transcribe != null) return transcribe(audioPath);
    return showAsrTranscribeSheet(
      readAlong: false,
      tone: ImportTone.cyan,
      context: context,
      audioPaths: <String>[audioPath],
      // 视频是混音素材（BGM / 音效）：断言 mixedAudio。日语因此换成 Parakeet、
      // 不切 VAD 走滑窗；之前共用有声书的 cleanSpeech 服务，能量门限在这类
      // 素材上把大段音乐也送进模型，时间轴精确率 0.74（现 0.86）。
      service: createAsrTranscriptionService(
        audioProfile: AsrAudioProfile.mixedAudio,
      ),
      autoProofread: autoProofread,
      // 转录稿的时间轴就是视频时间（音轨从 0 抽到片尾）：校对时可以附上这个视频的
      // 画面。取不到本机字节的路径（远端 / 流）取帧那边自己跳过。
      proofreadHost: appAsrProofreadHost(
        appModel.prefsRepo,
        // 原盘多角度 title 取正在播的角度的画面（[_localPipelineMediaPath]）。
        framesVideoPath: _localPipelineMediaPath,
      ),
    );
  }

  /// 用设备端语音模型**重定时**当前字幕轨：跑一遍 ASR 转录当参照，逐句修正时间，
  /// 结果写成一份新的外挂字幕档并当场切过去。
  ///
  /// 与「自动对轴」（[_autoAlignSubtitle]）的分工：那条只算一个整体平移量写进
  /// `delayMs`，修不了帧率漂移与分段偏移；这条逐句给时间，所以产出是**新档**而不是
  /// 一个偏移量——原档一个字节都不动，用户随时能在字幕轨列表里切回去比较。
  ///
  /// 转录整段复用有声书那个弹层（[showAsrTranscribeSheet]）：模型下载、进度、暂停 /
  /// 取消、语音语言选择全在里面，视频侧一行 UI 都不用重写。它返回落盘的 SRT 路径，
  /// 用户中途取消则返回 null，这里直接安静收工。
  ///
  /// 算法在 `fushi_asr_subtitles`（见 [retimeVideoSubtitleToFile]），只认唯一且单调
  /// 的文本锚点、推不出来的段原样保留，所以**低命中率不会毁字幕**——但会得到一份
  /// 几乎没改过的新档，那种情况下明确告诉用户去查语言 / 集数，别让他自己发现。
  Future<void> _retimeSubtitleWithSpeechModel(
    VideoPlayerController controller, {
    _VideoSpeechTranscriber? transcribe,
  }) async {
    final List<AudioCue> cues = List<AudioCue>.of(controller.wholePrimaryCues);
    if (cues.isEmpty) {
      _showOsd(
        t.video_subtitle_retime_no_track,
        severity: ToastSeverity.warning,
      );
      return;
    }
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        loadSeq.isEpisodeCurrent;
    final String baseName = _driver.subtitleRoute.retimedSubtitleBaseName();
    // 重定时只改时间：原字幕是识别出来的，新档也是。
    final Future<bool> speechSource = _driver.isSpeechSubtitleTrack(
      secondary: false,
    );
    final String? transcriptSrt = await _transcribeVideoSpeech(
      controller,
      transcribe: transcribe,
    );
    if (transcriptSrt == null || !isCurrent()) return;
    _showOsd(
      t.video_subtitle_retime_running,
      icon: Icons.model_training_outlined,
      severity: ToastSeverity.info,
    );
    RetimedSubtitleFile? retimed;
    try {
      retimed = await retimeVideoSubtitleToFile(
        subtitleCues: cues,
        transcriptSrtPath: transcriptSrt,
        outputDirectory: await AppPaths.videoSubtitlesDirectory(),
        baseName: baseName,
      );
    } catch (error) {
      debugPrint('[fushi-video] subtitle retiming failed: $error');
      retimed = null;
    }
    if (!isCurrent()) return;
    if (retimed != null && await speechSource) {
      await recordSpeechSubtitleFile(retimed.path);
      if (!isCurrent()) return;
    }
    if (retimed == null) {
      _showOsd(t.video_subtitle_retime_failed, severity: ToastSeverity.error);
      return;
    }
    // 落盘的新档走既有外挂字幕链路：拷进字幕目录（同目录时跳过）、选中、并入字幕轨
    // 列表。这条路径已经处理好持久化与「当场出现在列表里」（BUG-1329 / BUG-1861）。
    // 远端视频走远端导入同一条链路（内存应用 + 按集记住选择），再上传给 host。
    if (_backend.subtitleAppliesInMemory) {
      _registerImportedSubtitleSource(retimed.path);
      if (await _applyRemoteSubtitle(controller, retimed.path)) {
        if (!isCurrent()) return;
        unawaited(_uploadRemoteSubtitleToHost(retimed.path));
      }
    } else {
      await _importExternalSubtitle(controller, retimed.path);
    }
    if (!isCurrent()) return;
    final ({int matched, int total, int percent, int medianShiftMs}) summary =
        retimedSubtitleSummary(retimed);
    if (retimed.droppedInputCues > 0) {
      _showOsd(
        t.video_subtitle_retime_dropped(count: retimed.droppedInputCues),
        severity: ToastSeverity.warning,
      );
    }
    if (summary.total > 0 &&
        summary.matched / summary.total < kRetimedSubtitleLowMatchRate) {
      _showOsd(
        t.video_subtitle_retime_low_match(percent: summary.percent),
        severity: ToastSeverity.warning,
      );
      return;
    }
    _showOsd(
      t.video_subtitle_retime_done(
        matched: summary.matched,
        total: summary.total,
        percent: summary.percent,
        ms: summary.medianShiftMs,
      ),
      icon: Icons.model_training_outlined,
      severity: ToastSeverity.success,
    );
  }

  /// 按视频自带的文本字幕轨给当前外挂字幕对时间轴（embedded_reference_subtitle_sync.dart）。
  ///
  /// 与自动下载路径同一套判定，多一档：证据不足以自动写（needsConfirmation）时弹窗
  /// 让用户定。结果另存新档，原档不动（与 [_retimeSubtitleWithSpeechModel] 同理）。
  /// 当前这份若是下载时自动对齐写下的，改为提供「恢复原始时间轴」。
  ///
  /// [confirm] 替换两处确认框（证据不足时「仍要应用」、对齐产物「恢复原始时间轴」）：
  /// 缺省弹框问用户；桌面 CLI 按 `--yes` 给出答案。
  Future<void> _alignSubtitleToEmbeddedTracks(
    VideoPlayerController controller, {
    _VideoAlignConfirm? confirm,
  }) async {
    // 抽轨可能要几十秒（大容器整片 demux），期间连点不重入。
    if (_referenceSyncRunning) return;
    final String? videoPath = _currentVideoPath;
    final String? subtitlePath = await _currentExternalSubtitlePath();
    if (videoPath == null || subtitlePath == null) {
      _showOsd(
        t.video_subtitle_reference_sync_need_external,
        severity: ToastSeverity.warning,
      );
      return;
    }
    _referenceSyncRunning = true;
    try {
      await _alignSubtitleFileToEmbeddedTracks(
        controller,
        videoPath,
        subtitlePath,
        confirm: confirm,
      );
    } on Exception catch (error, stack) {
      // 读写字幕文件失败（文件中途被删 / 字幕目录不可写）：说出来，不静默。
      debugPrint('[fushi-video] reference sync failed: $error\n$stack');
      if (mounted) {
        _showOsd(
          t.video_subtitle_reference_sync_failed,
          severity: ToastSeverity.error,
        );
      }
    } finally {
      _referenceSyncRunning = false;
    }
  }

  Future<void> _alignSubtitleFileToEmbeddedTracks(
    VideoPlayerController controller,
    String videoPath,
    String subtitlePath, {
    _VideoAlignConfirm? confirm,
  }) async {
    final Uint8List bytes = await File(subtitlePath).readAsBytes();
    final Uint8List? original = await findSubtitleAlignmentOriginal(bytes);
    if (original != null) {
      await _offerRestoreSubtitleOriginal(
        controller,
        videoPath,
        subtitlePath,
        original,
        confirm: confirm,
      );
      return;
    }
    _showOsd(
      t.video_subtitle_reference_sync_running,
      icon: Icons.sync_alt_outlined,
      severity: ToastSeverity.info,
    );
    final EmbeddedReferenceSyncResult result =
        await syncSubtitleToEmbeddedReferences(
          subtitleBytes: bytes,
          videoPath: videoPath,
          videoDurationMs: await probeVideoDurationMs(videoPath),
        );
    // 抽轨要几十秒：这期间换了集，结果是给上一集算的，不能落到新集上。
    if (!_stillOnVideo(videoPath)) return;
    final String? problem = _referenceSyncProblem(result);
    if (problem != null) {
      _showOsd(problem, severity: ToastSeverity.warning);
      return;
    }
    final SubtitleSyncDecision decision = result.decision!;
    final String offsets = formatAlignmentOffsets(decision.segments);
    if (decision.kind == SubtitleSyncDecisionKind.needsConfirmation &&
        !await (confirm ?? _confirmReferenceSync)(
          title: t.video_subtitle_reference_sync_confirm_title,
          body: t.video_subtitle_reference_sync_confirm_body(
            offset: offsets,
            excess: decision.chosen!.judgement.fit.excess.toStringAsFixed(1),
            groups: decision.agreeingGroups,
          ),
          action: t.video_subtitle_reference_sync_apply,
        )) {
      return;
    }
    // 确认弹窗期间同样可能换集。
    if (!_stillOnVideo(videoPath)) return;
    final Uint8List aligned = result.retime!.bytes;
    // 与自动路径同一份登记：新档由此被认作「对齐产物」——播放页据此让调轴归零
    // （[_refreshPrimarySubtitleAlignment]），菜单再点也能提供「恢复原始时间轴」。
    await saveSubtitleAlignmentOriginal(original: bytes, aligned: aligned);
    await _importSubtitleVariant(controller, subtitlePath, aligned, 'aligned');
    if (!_stillOnVideo(videoPath)) return;
    // 对齐后的时间轴已经贴着视频：系列级 / 本集的旧调轴是给没对齐的字幕调的，
    // 叠上去只会再推歪。确定性地按新选中的档重算一次（归零），不等选源的异步检查。
    await _refreshPrimarySubtitleAlignment(_currentSubtitleSource);
    if (!mounted) return;
    _showOsd(
      t.video_subtitle_reference_sync_done(offset: offsets),
      icon: Icons.sync_alt_outlined,
      severity: ToastSeverity.success,
    );
  }

  /// 制卡句是不是出自语音识别生成的字幕：查的是聊天文字时不是，其余看 [cue] 所在的那条。
  Future<bool> _lookupTextSpeechSubtitle(
    VideoPlayerController controller,
    AudioCue? cue,
  ) => _lastLookupOrigin == VideoLookupTextOrigin.chat
      ? Future<bool>.value(false)
      : _cueSpeechSubtitle(controller, cue);

  /// [cue] 所在的那条字幕（null = 当前有效的字幕流）是不是语音识别生成的。选中的是哪条
  /// 同步读完再去查文件，之后换字幕、换集都不影响这次结果。
  Future<bool> _cueSpeechSubtitle(
    VideoPlayerController controller,
    AudioCue? cue,
  ) {
    final List<AudioCue> stream = cue == null
        ? controller.miningCues
        : controller.cueStreamOwning(cue);
    final bool secondary =
        stream.isNotEmpty && identical(stream, controller.secondaryCues);
    // 图形字幕的句子不在两条文字流里，它的字是 OCR 出来的，不是听出来的。
    if (!secondary && !identical(stream, controller.cues)) {
      return Future<bool>.value(false);
    }
    return _driver.isSpeechSubtitleTrack(secondary: secondary);
  }

  /// [source]（持久化的字幕选择）是不是语音识别生成的字幕。
  Future<bool> _isSpeechSubtitleSource(String? source) async {
    final String? path = switch (SubtitleTrackRef.parse(source)) {
      SubtitleTrackFile(:final String path) => path,
      // 主机上的外挂字幕：按已经下到本机的那份内容认（下载时按主机报的来源登记过）。
      SubtitleTrackHostSidecar(:final String fileName) =>
        _episode.remoteSidecarSubtitlePaths[fileName],
      SubtitleTrackOff() ||
      SubtitleTrackEmbedded() ||
      SubtitleTrackUnrecognized() ||
      null => null,
    };
    return path != null && await _isSpeechSubtitlePath(path);
  }

  /// [path] 这份字幕文件是不是语音识别生成的。读不到时按不是处理并留痕：标签只是提示，
  /// 不能让整张卡制不出来。
  Future<bool> _isSpeechSubtitlePath(String path) async {
    final String? mediaPath = _localPipelineMediaPath;
    try {
      return await isSpeechSubtitleFile(
        path,
        mediaPath: mediaPath,
        jobsRoot: mediaPath == null
            ? null
            : await defaultVideoSubtitleJobsRoot(),
      );
    } on FileSystemException catch (error, stack) {
      ErrorLogService.instance.log('video.speechSubtitleOrigin', error, stack);
      return false;
    }
  }

  /// 当前选中的外挂字幕源（只看选择、零 IO）；内嵌轨 / 关闭 / 未选时为 null。
  /// 同步入口（桌面 CLI 起任务前的预检）用它；文件是否还在由
  /// [_currentExternalSubtitlePath] 异步判。
  String? _currentExternalSubtitleSelection() {
    return switch (SubtitleTrackRef.parse(_currentSubtitleSource)) {
      SubtitleTrackFile(:final String path) => path,
      SubtitleTrackOff() ||
      SubtitleTrackEmbedded() ||
      SubtitleTrackHostSidecar() ||
      SubtitleTrackUnrecognized() ||
      null => null,
    };
  }

  /// 当前选中的外挂字幕文件路径；内嵌轨 / 关闭 / 文件已不在时为 null。
  ///
  /// async：外挂字幕常是视频同目录 sidecar，视频在网络盘（rclone / SMB）上时同步
  /// stat 会冻结 UI isolate 与同 isolate 的互联 host（BUG-3756）。
  Future<String?> _currentExternalSubtitlePath() async {
    final String? source = _currentExternalSubtitleSelection();
    if (source == null || !await File(source).exists()) return null;
    return source;
  }

  /// 不能应用的结局 → 给用户的一句话；能应用返回 null。
  String? _referenceSyncProblem(EmbeddedReferenceSyncResult result) {
    switch (result.status) {
      case EmbeddedReferenceSyncStatus.noReference:
        return t.video_subtitle_reference_sync_no_reference;
      case EmbeddedReferenceSyncStatus.subtitleUnreadable:
        return t.video_subtitle_reference_sync_unreadable;
      case EmbeddedReferenceSyncStatus.decided:
        if (result.kind == SubtitleSyncDecisionKind.refused) {
          return t.video_subtitle_reference_sync_refused;
        }
        return result.changesTiming
            ? null
            : t.video_subtitle_reference_sync_in_sync;
    }
  }

  Future<void> _offerRestoreSubtitleOriginal(
    VideoPlayerController controller,
    String videoPath,
    String subtitlePath,
    Uint8List original, {
    _VideoAlignConfirm? confirm,
  }) async {
    if (!await (confirm ?? _confirmReferenceSync)(
      title: t.video_subtitle_reference_sync_restore_title,
      body: t.video_subtitle_reference_sync_restore_body,
      action: t.video_subtitle_reference_sync_restore,
    )) {
      return;
    }
    if (!_stillOnVideo(videoPath)) return;
    await _importSubtitleVariant(
      controller,
      subtitlePath,
      original,
      'original',
    );
  }

  Future<bool> _confirmReferenceSync({
    required String title,
    required String body,
    required String action,
  }) async {
    if (!mounted) return false;
    // guardOverlay：确认弹窗（root navigator）会夺走视频键盘焦点，任何退出路径
    // （确定 / 取消 / Esc / 点外部）都要归还（docs/agent/focus-ownership.md）。
    final bool? confirmed = await _focusOwnership.guardOverlay(
      () => showAppDialog<bool>(
        context: context,
        builder: (BuildContext ctx) => FushiAlertDialog(
          title: Text(title),
          content: Text(body),
          actions: <Widget>[
            FushiTextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(t.dialog_cancel),
            ),
            FushiFilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(action),
            ),
          ],
        ),
      ),
    );
    return confirmed ?? false;
  }

  /// 异步操作回来后当前页是否还在放 [videoPath]（没卸载、没换集）。
  bool _stillOnVideo(String videoPath) =>
      mounted && _currentVideoPath == videoPath;

  /// 按当前主字幕档重算「对齐产物 → 调轴归零」（见 [_primarySubtitleAligned]）。
  ///
  /// 当前档是按内嵌轨对齐写下的产物（subtitle_alignment_backup.dart 登记过）时，
  /// 有效调轴从 0 起算：系列级 / 本集持久化的调轴是给没对齐的字幕调的，对齐后的
  /// 时间轴已经贴着视频，再叠上去只会推歪。换回别的档时恢复原调轴。持久化值本身
  /// 不动——系列级调轴对同系列其它没对齐的集仍然有效。
  Future<void> _refreshPrimarySubtitleAlignment(String? source) =>
      _applyPrimarySubtitleAlignment(
        _startPrimarySubtitleAlignmentCheck(source),
      );

  /// 起一次「是不是对齐产物」检查：代次此刻前进（之后起跑的检查会作废它），结果
  /// future 可以先和别的 IO 并行，稍后交给 [_applyPrimarySubtitleAlignment]。本次载入
  /// 已读过同一份字幕时直接用 [_loadAlignmentHint]，不重读。
  _SubtitleAlignmentCheck _startPrimarySubtitleAlignmentCheck(String? source) {
    final VideoEpisodeTask generation = _episodeSlot.beginTask(
      VideoEpisodeTaskKind.subtitleAlignmentCheck,
    );
    final bool candidate =
        _driver.hasDeviceVideoFile &&
        source != null &&
        SubtitleTrackRef.parse(source) is SubtitleTrackFile;
    final ({String path, Future<bool> aligned})? hint = _loadAlignmentHint;
    final Future<bool> aligned = !candidate
        ? Future<bool>.value(false)
        : hint != null && hint.path == source
        ? hint.aligned
        : isSubtitleAlignmentProduct(source);
    return (task: generation, aligned: aligned);
  }

  /// 按 [check] 的结果改调轴；期间又起了新检查（换源 / 换集）就丢掉这次结果。
  Future<void> _applyPrimarySubtitleAlignment(
    _SubtitleAlignmentCheck check,
  ) async {
    final bool aligned = await check.aligned;
    if (!mounted || !check.task.isCurrent) {
      return;
    }
    if (aligned == _primarySubtitleAligned) return;
    _primarySubtitleAligned = aligned;
    if (aligned) {
      _delayBeforeAlignedSubtitleMs = _delayMs;
      _delayMs = 0;
    } else {
      _delayMs = _delayBeforeAlignedSubtitleMs;
    }
    _controller?.setDelayMs(_delayMs);
    _rebuild(() {});
  }

  /// 把 [bytes] 另存为 `<原名>.<tag>-<视频键><扩展名>` 进字幕目录，走既有外挂字幕
  /// 链路选中。字幕目录是扁平池：不带视频键时，不同目录下同名的 `01.ja.srt` 会互相
  /// 覆盖，而另一个视频持久化的字幕源正指着那个文件。
  Future<void> _importSubtitleVariant(
    VideoPlayerController controller,
    String subtitlePath,
    Uint8List bytes,
    String tag,
  ) async {
    final VideoEpisodeSession session = _episodeSlot.current;
    final Directory dir = await AppPaths.videoSubtitlesDirectory();
    final String videoKey = sha256
        .convert(utf8.encode(_currentVideoPath ?? subtitlePath))
        .toString()
        .substring(0, 8);
    final String target = p.join(
      dir.path,
      '${p.basenameWithoutExtension(subtitlePath)}.$tag-$videoKey'
      '${p.extension(subtitlePath)}',
    );
    await File(target).writeAsBytes(bytes, flush: true);
    if (!mounted || !session.isEpisodeCurrent) return;
    await _importExternalSubtitle(controller, target);
  }

  Future<void> _importExternalSubtitle(
    VideoPlayerController controller,
    String srcPath,
  ) async {
    // 网页档（站点视频）没有本机视频文件，字幕登记成站点视频的一条轨（反馈 WNUWVgsr6Q：
    // 此前这里遇到 `_currentVideoPath == null` 直接早退，拖放字幕到网页档播放区静默无反应）。
    if (!_driver.acceptsSubtitleImport) return;
    if (_subtitleImportsInFlight.contains(srcPath)) return;
    _subtitleImportsInFlight.add(srcPath);
    try {
      await _driver.importSubtitleFile(controller, srcPath);
    } finally {
      _subtitleImportsInFlight.remove(srcPath);
    }
  }

  /// [_importExternalSubtitle] 的实体（去重外壳已挡住并发同路径重入）。
  Future<void> _importExternalSubtitleInner(
    VideoPlayerController controller,
    String srcPath,
  ) async {
    final String? videoPath = _currentVideoPath;
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        _currentVideoPath == videoPath &&
        loadSeq.isEpisodeCurrent;
    if (subtitleFormatForPath(srcPath) == null) {
      _showOsd(
        t.video_subtitle_import_unsupported,
        severity: ToastSeverity.error,
      );
      return;
    }
    // 先领票再复制、解析：途中用户改选 / 关字幕，以他后来的为准（与远端导入同一个次序）。
    final VideoTrackChoice choice = loadSeq.chooseTrack(
      VideoTrackLine.primarySubtitle,
    );
    final ImportedVideoSubtitle? imported =
        await _copyImportedSubtitleIntoLibrary(
          srcPath,
          inUse: _subtitleFilesOf(_currentSecondarySubtitleSource),
        );
    if (!isCurrent() || imported == null) return;
    final String dest = imported.path!;
    final SubtitleSource source = SubtitleSource.external(
      externalPath: dest,
      label: p.basename(dest),
    );
    await _selectSubtitleSource(
      controller,
      source,
      choice: choice,
      imported: imported.result,
    );
    if (!isCurrent()) return;
    // BUG-1329：导入的新外挂字幕档当场并入字幕轨列表（不再等「下次进入字幕分类」重枚举）。
    _registerImportedSubtitleSource(dest);
    debugPrint(
      '[fushi-drop] [video-playback] externalSubtitle imported '
      'path=$dest',
    );
  }

  /// 在字幕源视图里展示非阻塞加载状态（BUG-104：大容器内嵌字幕 demux 可达数十秒）。
  /// TODO-1351：字幕源已收进设置面板「字幕」分类，加载态确保设置面板开在该分类可见。
  /// [origin] 是这次选择从哪来：第二屏面板选的进度显示在面板上（快照
  /// `subtitleLoading` 读同一个 [_subtitleLoadingShown]），播放器不弹设置面板。
  void _showSubtitleLoadingOverlay({required VideoSubtitlePickOrigin origin}) {
    if (_subtitleLoadingShown || !mounted) return;
    _rebuild(() => _subtitleLoadingShown = true);
    if (origin.opensPlayerSettings(
      subtitlePanelOpen:
          _videoSidePanel.value?.kind == _VideoSidePanelKind.subtitle,
    )) {
      _showPlayerSettings(initialCategory: 'subtitle');
    }
  }

  /// 关闭字幕抽取加载状态。配对 [_showSubtitleLoadingOverlay]，幂等，并在下一帧把
  /// 键盘焦点还给视频，避免文件选择器/外部对话框返回后快捷键悬空。
  void _hideSubtitleLoadingOverlay() {
    if (!_subtitleLoadingShown) return;
    if (mounted) {
      _rebuild(() => _subtitleLoadingShown = false);
      _focusOwnership.reclaimAfterFrame(FocusReclaimCause.overlayClosed);
    }
  }

  /// 选中某字幕源：加载 cue → 切 overlay → 持久化 → SnackBar。
  /// 返回 true 表示字幕真被应用（解析出 cue 并切换/持久化）；false 表示空 cue
  /// 失败（已弹失败提示、未切换、未持久化、未覆盖当前可用字幕）。
  ///
  /// [choice]：在这之前还要先等别的（复制文件、扫目录）的入口，开工时领好的票；不给就在
  /// 这里领。
  Future<bool> _selectSubtitleSource(
    VideoPlayerController controller,
    SubtitleSource source, {
    VideoTrackChoice? choice,
    SubtitleCueLoadResult? imported,
    VideoSubtitlePickOrigin origin = VideoSubtitlePickOrigin.player,
  }) async {
    if (_discLearningBlocked ||
        (source.isEmbedded &&
            !source.isGraphicEmbedded &&
            !_discExtractionAllowed(controller))) {
      return false;
    }
    // 远端原盘会话：本机没有这张盘的库行，列表里登记的外挂字幕（生成 / 转录 / 重定时
    // 取回的）只在内存里切换，与它们登记时同一条路。
    final String? remoteDiscExternal = _backend.subtitleAppliesInMemory
        ? source.externalPath
        : null;
    if (remoteDiscExternal != null) {
      return _applyRemoteSubtitle(
        controller,
        remoteDiscExternal,
        choice: choice,
        label: source.label,
        importedCues: imported?.cues,
        origin: origin,
      );
    }
    final String bookUid = _activeBookUid;
    final String? videoPath = _currentVideoPath;
    if (videoPath == null) return false;
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        _currentVideoPath == videoPath &&
        loadSeq.isEpisodeCurrent;
    // 本次选择的世代：内封整轨抽取很慢、期间菜单不锁，结束时用户已另选（含关字幕）就作废，
    // 不把新选择盖掉。上一次选择的「正在读取」行随之撤下（它的抽取若与本次共用同一个
    // 视频，照样在跑、本次直接接着等，不重读）。
    final VideoTrackChoice selectSeq =
        choice ?? loadSeq.chooseTrack(VideoTrackLine.primarySubtitle);
    bool stillChosen() => isCurrent() && selectSeq.isCurrent;
    if (!stillChosen()) return false;
    if (_primaryEmbeddedFullLoad != null) {
      _rebuild(() => _primaryEmbeddedFullLoad = null);
    }

    // BUG-122: 图形内封轨（PGS/DVD 等位图）无法转文本 cue（ffmpeg 抽 srt 直接报
    // bitmap→bitmap 拒绝），交给 libmpv 当画面字幕渲染：看得到、不可逐字查词。瞬时
    // 切轨、无需抽取，故不走加载遮罩 / loadCuesForSource。
    if (source.isGraphicEmbedded) {
      final bool shown = await _selectOnLiveStream(
        controller,
        selectSeq,
        (SubtitleTrackPick pick) => controller.selectEmbeddedGraphicTrack(
          source.streamIndex!,
          pick: pick,
        ),
      );
      if (!shown) {
        if (!stillChosen()) return false;
        _showOsd(
          t.video_subtitle_load_failed(label: source.label),
          severity: ToastSeverity.error,
        );
        return false;
      }
      if (!isCurrent() || !selectSeq.holds) return false;
      final String persisted = source.toPersistedValue();
      _rebuild(() => _currentSubtitleSource = persisted);
      // 图形轨没有 cue：源指针与「清空库里的 cue」原子写入。播放列表里的一集也要清——
      // 那份 cue 是之前选过的文本字幕 / OCR 转出的字幕留下的，留着它重开时会盖掉图形
      // 字幕、看起来像「图形字幕被自动取消选中」（BUG-3103）。
      // 卡片片段回看中暂存、继续观看时补存（BUG-3490）。
      await _savePrimarySubtitle(
        _progressKeyOf(loadSeq),
        SubtitleTrackRef.parse(persisted),
        replaceStoredCues: true,
      );
      if (!isCurrent() || !selectSeq.holds) return false;
      // 图形轨只能当画面渲染、逐字查词失效——是降级而非成功，配色要说清。
      _showOsd(
        t.video_subtitle_graphic_shown(label: source.label),
        severity: ToastSeverity.warning,
      );
      return true;
    }

    final String persisted = source.toPersistedValue();
    final SubtitleCueLoadResult result;
    // 播放器解码顶上的「桥」（[VideoPlayerController.beginEmbeddedTextBridge]）。
    Future<Object?>? bridge;
    if (source.isEmbedded) {
      // BUG-104：内嵌字幕要从容器里 demux 抽取，整轨顺序读完整个文件——27GB REMUX
      // 首次约 20s，慢盘 / 与播放抢盘时一分钟以上（反馈 ZTDA2WQJj4）。抽取走单趟全轨
      // 缓存，同一视频后续切换瞬时命中。
      //
      // 缓存未命中时**不锁菜单**：先借播放器解码这条轨即时出字（可点、可查词，与远端
      // 直出容器同一条回流），字幕面板顶部显示「正在读取完整字幕」+ 停止入口
      // （[_EmbeddedTextFullLoad]）；用户随时可以停止读取、改选别的轨 / 关字幕 / 选外挂，
      // 本次结果按 [selectSeq] 作废。抽完把边播边累积的 cue 换成完整列表。
      try {
        result = await loadSubtitleCueResult(
          source,
          videoPath,
          bookUid,
          cancel: _embeddedSubtitleExtractCancelFor(videoPath),
          onExtractionStarted: () {
            if (!stillChosen()) return;
            _rebuild(
              () => _primaryEmbeddedFullLoad = _EmbeddedTextFullLoad(
                label: source.label,
                videoPath: videoPath,
                selectSeq: selectSeq,
              ),
            );
            final int? streamIndex = source.streamIndex;
            if (streamIndex == null) return;
            bridge = controller
                .beginEmbeddedTextBridge(
                  streamIndex,
                  pick: SubtitleTrackPick.ticketed(selectSeq),
                )
                .then((Object? token) {
                  if (token != null && isCurrent() && selectSeq.holds) {
                    _rebuild(() => _currentSubtitleSource = persisted);
                    _showOsd(
                      t.video_subtitle_full_load_live(label: source.label),
                    );
                  }
                  return token;
                });
          },
        );
      } finally {
        // 任何返回 / 异常路径都撤下读取行，不留一行永远在转的「正在读取」。
        if (mounted && _primaryEmbeddedFullLoad?.selectSeq == selectSeq) {
          _rebuild(() => _primaryEmbeddedFullLoad = null);
        }
      }
    } else if (imported != null) {
      result = imported;
    } else {
      // 外挂文件解析很快：沿用加载状态（锁菜单的时间可以忽略）。
      _showSubtitleLoadingOverlay(origin: origin);
      try {
        result = await loadSubtitleCueResult(source, videoPath, bookUid);
      } finally {
        _hideSubtitleLoadingOverlay();
      }
    }
    final Object? bridgeToken = await bridge;
    // 桥装上过就已经占了槽：只在它被换掉时作废，后来那次还没占槽不算。
    if (bridgeToken == null
        ? !stillChosen()
        : !isCurrent() || !controller.isEmbeddedTextBridgeLive(bridgeToken)) {
      return false;
    }
    if (result.isFailure) {
      final SubtitleCueLoadFailure failure = result.failure!;
      if (bridgeToken != null) {
        // 完整列表没读出来（卡死 / 失败 / 用户停止），但播放器解码的字幕一直在显示：
        // 保留它——对用户最好，字幕没断、照样可查词制卡，只是列表不会预先补全。停止时
        // 停止入口已提示过。不持久化：下次打开仍按上次成功落库的选择来，并会再试读取。
        if (failure != SubtitleCueLoadFailure.extractionCancelled) {
          _showOsd(
            t.video_subtitle_full_load_failed_live(label: source.label),
            severity: ToastSeverity.warning,
          );
        }
        return true;
      }
      // 抽取/解析后无任何 cue（图形字幕、ffmpeg 缺失、轨损坏、文件读不出等）：诚实告知
      // 失败，**不切换、不持久化**——避免谎报「已切换」却空屏，也避免用一个坏内封轨覆盖
      // 掉当前正常工作的字幕源（下次进来还是空）。文案按失败原因分流，见
      // [_subtitleFailureMessage]（BUG-1490）。用户停止读取不当失败提示。
      if (failure != SubtitleCueLoadFailure.extractionCancelled) {
        _showOsd(
          _subtitleFailureMessage(failure, source.label),
          severity: ToastSeverity.error,
        );
      }
      return false;
    }
    final List<AudioCue> cues = result.cues;
    _rebuild(() => _currentSubtitleSource = persisted);
    if (bridgeToken != null) {
      // 边播边累积的 cue 换成完整列表：同一帧内换装并按位置找回当前句，不闪、不重复。
      controller.completeEmbeddedTextBridge(bridgeToken, cues);
    } else {
      controller.claimDiscTrackOwnership();
      controller.setCues(cues);
      selectSeq.land();
    }
    // BUG-081: 单视频把解析出的 cue 落库，重进时 `_loadSingle` 的 `loadCues`
    // 直接命中，无需用户再手动加载。cue 与字幕源指针**原子**写入（事务），避免
    // 半落库导致下次恢复内容与源标签不一致。合集里的一集（`_episodes` 非空）写
    // 源指针并清旧 cue：重进时 `_loadSingle` 兜底链 ① 的 `_restorePersistedSubtitle`
    // 按源指针从磁盘重新解析；同合集里还没选过字幕的集按这次选择沿用（BUG-5464）。
    // 卡片片段回看中暂存、继续观看时补存（BUG-3490）。
    // 落库在等原生之前就开始：等的时候退页也要记住，另选了一条则由它随后写的为准。
    final Future<void> saved = _savePrimarySubtitle(
      _progressKeyOf(loadSeq),
      SubtitleTrackRef.parse(persisted),
      cues: cues,
    );
    if (bridgeToken == null) {
      // 选了文本字幕源就关掉 libmpv 画面字幕，避免与可点 overlay 双重渲染。
      await controller.selectSubtitleTrack(SubtitleTrack.no());
    }
    await saved;
    if (!isCurrent() || !selectSeq.holds) return false;
    _showOsd(t.video_subtitle_switched(label: source.label));
    return true;
  }

  /// 关闭字幕：清空 cue overlay + 关 libmpv 字幕轨 + 持久化「显式关闭」哨兵。
  ///
  /// TODO-818：持久化 [SubtitleTrackOff] 而非 `null`。`null` 与「从未选过/
  /// 无偏好」撞，重启会被恢复路径当「无偏好→自动选默认」处理，导致用户明明关了字幕
  /// 重启又自动选上。哨兵让恢复路径（[_loadSingle]，单视频与合集里的一集同一条）识别为
  /// 「显式关闭」并短路掉 sidecar 探测与内嵌轨自动抽取两个自动重选向量；同合集里还没
  /// 选过字幕的集沿用这次关闭（BUG-5464）。
  Future<void> _selectSubtitleOff(VideoPlayerController controller) async {
    if (_discLearningBlocked) return;
    // 在途的内封读取随开工作废（结束时不再把字幕挂回来）。
    final VideoTrackChoice choice = _episodeSlot.chooseTrack(
      VideoTrackLine.primarySubtitle,
    );
    controller.claimDiscTrackOwnership();
    controller.setCues(const <AudioCue>[]);
    choice.land();
    _rebuild(() {
      _primaryEmbeddedFullLoad = null;
      _currentSubtitleSource = const SubtitleTrackOff().persisted;
    });
    // BUG-081: 关字幕也要清掉单视频已落库的 cue，否则重进时 `loadCues` 命中旧
    // cue 又把字幕显示回来。cue 与源指针原子写入（事务）。播放列表也随指针清旧 cue。
    // 卡片片段回看中暂存、继续观看时补存（BUG-3490）。
    // 落库在等原生之前就开始：关掉后立刻退页也要记住，另选了一条则由它随后写的为准。
    final Future<void> saved = _savePrimarySubtitle(
      _progressKeyOf(choice.session),
      const SubtitleTrackOff(),
    );
    await controller.selectSubtitleTrack(SubtitleTrack.no());
    await saved;
  }

  /// [_videoWithSubtitlePanel] 的「画面格 + 右侧字幕列表列」。列宽在 0 ↔ panelWidth
  /// 之间伸缩、画面格让位，几何与动画规则（面板收起全程保留、动画期间画面宽度冻结）
  /// 全在 [VideoPushAsideRow]；这里只算面板宽度并装配 [VideoSubtitleJumpPanel]。
  Widget _subtitleJumpSidePanel(
    VideoPlayerController controller,
    bool visible,
    Widget content,
  ) {
    final ColorScheme cs = _videoChromeColorScheme(context);
    final double screenWidth = MediaQuery.sizeOf(context).width;
    // BUG-877：面板宽度可自定义并持久化。未自定义（存值 0）时按屏宽自适应；用户拖拽左边缘
    // 把手改宽后存实际像素、跨开关 / 跨重启记住。存值 / 拖拽值都再 clamp 到 [minWidth,
    // maxWidth]（防跨设备屏宽差异下越界，且面板不至于宽到吞掉整块画面）。
    final double autoWidth = (screenWidth * 0.28).clamp(240.0, 420.0);
    const double minPanelWidth = 240.0;
    final double maxPanelWidth = (screenWidth * 0.6).clamp(
      minPanelWidth,
      720.0,
    );
    final double storedWidth = appModel.prefsRepo.videoSubtitleListWidth;
    final double panelWidth =
        (_subtitleListWidthDrag ?? (storedWidth > 0 ? storedWidth : autoWidth))
            .clamp(minPanelWidth, maxPanelWidth);
    // 侧栏是贴边布局列，底色铺进系统安全区（iOS 横屏刘海那侧、底部 home 指示条），
    // 安全区交给面板只给内容让位（[VideoSubtitleJumpPanel.safeAreaInsets]）。以前整列
    // 套 `SafeArea`，刘海在右时面板右边空出一大条黑（2026-10-14 用户反馈）。列宽
    // 因此 = 内容宽 + 右侧安全区；拖拽改的仍是内容宽。
    // iOS 横屏左右对称上报灵动岛深度：只有灵动岛真在右侧时内容才给右边让位，
    // 在左侧（被画面那边吃掉）时右侧不再空出一条（2026-10-14 用户反馈）。
    final EdgeInsets systemPadding = obstructedSafeInsets(
      MediaQuery.paddingOf(context),
      // 页面 State 监听它、变了就重建（横屏左 ↔ 右翻转 180° 时窗口尺寸与对称
      // 的安全区都不变，只有外壳边变了），见 _onSensorHousingEdgeChanged。
      sensorHousingEdge.value,
    );
    final EdgeInsets panelSafeInsets = EdgeInsets.only(
      top: systemPadding.top,
      right: systemPadding.right,
      bottom: systemPadding.bottom,
    );
    final double columnWidth = panelWidth + panelSafeInsets.right;
    // BUG-3888：列宽伸缩交给 [VideoPushAsideRow]——面板在收起动画全程保留（不再
    // 当帧卸载、露出底色白条），动画帧里面板约束恒定、不重建不重排；画面格宽度在
    // 动画期间冻结（Windows 上视频纹理逐帧换尺寸绘制会卡住 present，见该类注释）。
    return VideoPushAsideRow(
      open: visible,
      width: columnWidth,
      content: content,
      // 收起时画面冻结在窄宽，与滑出中的列之间那条用面板整列底色填上（不露页面底色）。
      gapColor: VideoSubtitleJumpPanel.columnSurfaceColor(
        context,
        colorScheme: cs,
      ),
      // 时长 / 曲线取 FushiMotion token（墨水屏与「减弱动态效果」自动归零）。列宽驱动
      // 推挤布局，用不过冲的 standard：spatial 弹簧过冲会让列宽短暂超过面板、露出空隙。
      duration: fushiMotionDuration(context, FushiMotion.short),
      curve: FushiMotion.standard,
      // BUG-391 r5 根因修：整列最外层包一层声明式 opaque MouseRegion（cursor:basic），
      // 让 MouseTracker 把侧栏列视为独立 annotation、鼠标进列即进干净 basic 会话，绕开
      // 「视频列 none 会话残留 + lastSession 去重」竞态（见 _withSidePanelOpaqueCursor）。
      // 收起动画中列外包 IgnorePointer，annotation 不再参与命中；动画走完整列卸载。
      builder: (BuildContext _) => _withSidePanelOpaqueCursor(
        // BUG-391：字幕列表是 push-aside 侧栏（[_videoWithSubtitlePanel] 的
        // Row 兄弟列），不在视频区 controls 的 cursor:none 胜出层几何内。但鼠标
        // 从画面区（控制条 2s 淡出后 media_kit `hideMouseOnControlsRemoval` +
        // 顶层 [_buildCursorOverlay] 把光标置 none）移进侧栏时，侧栏没有任何
        // region 主动唤回光标 / 续命 media_kit 控制条 → 桌面 OS 光标残留隐藏态
        // （与画面字幕盒 BUG-283 同根：cursor:none 胜出 + 缺 hover 唤回）。这里
        // 复用字幕盒同款救场 [_handleSubtitleHover]：鼠标进 / 移动在侧栏上即
        // [_setCursorHidden]false 让顶层胜出层让位 + [_pokeControlsVisible] 续命
        // 控制条（避免 media_kit `mount=false` 让其自己的 cursor 置 none），使光标
        // 在字幕列表上可见。`opaque:false` 不阻断指针下探（cue 行点击 / 查词 /
        // 滚动照常）；仅桌面有 OS 光标语义才挂（移动端透传，零开销）。
        _withSubtitleListCursorReveal(
          // BUG-2040：字幕列表**不领焦点**（与剧集轨 / 侧栏刻意不同，那两个
          // 仍走 PanelFocusScope）。它是 push-aside 侧栏、画面全程可见可点，
          // 焦点留在画面节点上，←/→/↑/↓ seek / 音量、Enter 等视频快捷键在
          // 列表开着时照常生效；列表本身只由指针 / 触屏操作。此前把焦点领进
          // 列表 + 列入 [_videoNavigablePanelOpen]，裸方向键就被让位给焦点
          // 遍历、页面还拒绝把焦点收回画面——用户看到的就是「一开字幕列表
          // 快捷键全没了」。搜索框点开时自己拿焦点（整条视频通道按 BUG-962
          // 让位），关掉时 Flutter 把焦点还给上一个持焦者（画面）。
          // BUG-877：面板叠一层左边缘拖拽把手（[_subtitleListResizeHandle]）
          // 改宽度并持久化；Stack 让把手浮在面板左边缘、不占面板内容宽度。
          Stack(
            children: <Widget>[
              _buildSubtitleJumpPanel(
                controller,
                key: const ValueKey<String>('video-subtitle-jump-panel'),
                width: panelWidth,
                safeInsets: panelSafeInsets,
                colorScheme: cs,
                onClose: _closeSubtitleJumpList,
              ),
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                child: _subtitleListResizeHandle(
                  currentWidth: panelWidth,
                  minWidth: minPanelWidth,
                  maxWidth: maxPanelWidth,
                  colorScheme: cs,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 字幕跳转列表面板本体（[VideoSubtitleJumpPanel] 的全部接线）。横屏 push-aside 侧栏
  /// （[_subtitleJumpSidePanel]）与竖屏学习版式的下半屏（portrait.part.dart）共用这一份，
  /// 两处行为（查词 / 收藏 / 编辑 / 自动滚动 / 字号 / 页签记忆）不分叉。[onClose] 为 null
  /// 时不出 × 按钮（竖屏版式里列表常驻）。
  Widget _buildSubtitleJumpPanel(
    VideoPlayerController controller, {
    required double width,
    required EdgeInsets safeInsets,
    required ColorScheme colorScheme,
    VoidCallback? onClose,
    VideoSubtitleBrowserConfig? browser,
    Key? key,
  }) {
    return VideoSubtitleJumpPanel(
      key: key,
      browser: browser,
      onExpand: browser == null ? _openSubtitleBrowser : null,
      safeAreaInsets: safeInsets,
      controller: controller,
      onTapCue: _handleSubtitleJumpTap,
      onLookupCue: _handleSubtitleListLookup,
      // BUG-874：把命中句柄绑给面板，查词浮层 dismiss barrier 据此把
      // 「点列表下一个词」切换查词而非吞成关闭浮层。
      hitTester: browser == null
          ? _subtitleListHitTester
          : _subtitleBrowserHitTester,
      onCopyCue: _copyCueText,
      onFavoriteCue: _toggleFavoriteCueForVideo,
      isCueFavorited: _isCueFavorited,
      // 反馈 gleDreKAvo / dpAsMkUjKT：行菜单里手改 / 还原单条字幕。
      onEditCue: _editCueText,
      onRestoreCue: _restoreCueText,
      // 反馈 N1s4veFrjT：话还没说完字幕就结束了——行菜单里把终点设到播放头 / 还原。
      onSetCueEndToPlayhead: _setCueEndToPlayhead,
      onRestoreCueEnd: _restoreCueEnd,
      // 列表行跟用户设的字幕字体（FontTarget.videoSubtitle），
      // 与画面上的字幕同一套，不再各用各的。
      fontFamily: appModel.subtitleFontFamily,
      // TODO-613：自动滚动开关初值从 Drift preferences 读，切换时落盘。
      // 浏览器打开时总从当前句看起，页头也没有这两枚开关：点词查词、点空白跳转。
      initialAutoScroll:
          browser != null || appModel.prefsRepo.videoSubtitleListAutoScroll,
      onAutoScrollChanged: (bool value) =>
          unawaited(appModel.prefsRepo.setVideoSubtitleListAutoScroll(value)),
      // 「点字幕查词」开关：关掉后列表只做跳转，不再误触查词。
      initialTapLookup:
          browser != null || appModel.prefsRepo.videoSubtitleListTapLookup,
      onTapLookupChanged: (bool value) =>
          unawaited(appModel.prefsRepo.setVideoSubtitleListTapLookup(value)),
      // H7r4mf_z2n：「显示特效字幕」开关跨开关 / 跨重启记住。
      initialShowEffects: appModel.prefsRepo.videoSubtitleListShowEffects,
      onShowEffectsChanged: (bool value) =>
          unawaited(appModel.prefsRepo.setVideoSubtitleListShowEffects(value)),
      // xlzGuK5YmD：记住上次打开的页签（全部 / 收藏），下次恢复。
      initialFilter: videoSubtitleListFilterFromName(
        appModel.prefsRepo.videoSubtitleListFilter,
      ),
      onFilterChanged: (VideoSubtitleListFilter value) =>
          unawaited(appModel.prefsRepo.setVideoSubtitleListFilter(value.name)),
      // BUG-878：行字号档位初值从 Drift preferences 读，A+/A- 或
      // Ctrl+滚轮调节时落盘，跨开关 / 跨重启记住。
      initialFontScaleIndex: appModel.prefsRepo.videoSubtitleListFontScaleIndex,
      onFontScaleIndexChanged: (int value) => unawaited(
        appModel.prefsRepo.setVideoSubtitleListFontScaleIndex(value),
      ),
      // BUG-879：列表行文本 Shift-悬停查词门控，与画面字幕同源。
      hoverAutoLookupEnabled: ReaderFushiSource.instance.hoverAutoLookup,
      hoverLookupModifier: ReaderFushiSource.instance.hoverLookupModifier,
      onClose: onClose,
      colorScheme: colorScheme,
      title: browser == null
          ? t.video_subtitle_list
          : t.video_subtitle_browser_title,
      emptyHint: t.video_subtitle_list_empty,
      loadingHint: t.video_subtitle_list_loading,
      fontSize: 14 * _videoUiScale,
      width: width,
      // BUG-1907：Ctrl+F 的 activator 从快捷键注册表取
      // （唯一真相源，用户改绑后面板跟着变）。面板必须自带
      // 一份：整表快捷键只包 media_kit controls 子树，焦点
      // 一进面板就收不到按键了。
      searchActivators: <ShortcutActivator>[
        for (final InputBinding b
            in appModel.shortcutRegistry
                .bindingsFor(ShortcutAction.videoSearchSubtitleList)
                .keyboardBindings)
          b.toActivator(includeRepeats: false),
      ],
      searchRequests: browser == null ? _subtitleSearchRequests : null,
      onExportFavorites: _exportFavoriteCues,
    );
  }

  /// BUG-877：字幕列表面板左边缘拖拽把手。面板在屏幕右侧，把左边缘向左（`delta.dx < 0`）
  /// 拖即变宽，故 `base - delta.dx`；松手把最终宽度落 Drift preferences；双击复位为自适应
  /// （存 0 = 跟随屏宽）。8px 命中宽度 + resizeLeftRight 光标，中间画一条细可视竖条提示可拖。
  Widget _subtitleListResizeHandle({
    required double currentWidth,
    required double minWidth,
    required double maxWidth,
    required ColorScheme colorScheme,
  }) {
    return MouseRegion(
      cursor: SystemMouseCursors.resizeLeftRight,
      // BUG-930：进 / 出把手时翻 [_pointerOverSubtitleResizeHandle]，让侧栏
      // [_forceRevealOsCursorForPanel] 的每帧原生「强设 basic」在把手上让位，
      // 使框架声明的 resizeLeftRight 光标不被盖掉（enter 早于同帧 parent onHover 处理，
      // 稳态下光标即为 resize；退出把手复位、面板其余区域仍走 basic 唤回缓解）。
      onEnter: (PointerEnterEvent _) => _pointerOverSubtitleResizeHandle = true,
      onExit: (PointerExitEvent _) => _pointerOverSubtitleResizeHandle = false,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onHorizontalDragUpdate: (DragUpdateDetails details) {
          final double base = _subtitleListWidthDrag ?? currentWidth;
          final double next = (base - details.delta.dx).clamp(
            minWidth,
            maxWidth,
          );
          _rebuild(() => _subtitleListWidthDrag = next);
        },
        onHorizontalDragEnd: (DragEndDetails details) {
          final double? dragged = _subtitleListWidthDrag;
          if (dragged != null) {
            unawaited(appModel.prefsRepo.setVideoSubtitleListWidth(dragged));
          }
          _rebuild(() => _subtitleListWidthDrag = null);
        },
        onDoubleTap: () {
          unawaited(appModel.prefsRepo.setVideoSubtitleListWidth(0));
          _rebuild(() => _subtitleListWidthDrag = null);
        },
        child: SizedBox(
          width: 8,
          child: Center(
            child: Container(
              width: 2,
              decoration: BoxDecoration(
                color: colorScheme.outlineVariant.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(1),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// asbplayer 式「字幕偏移对齐」快捷键胶水（用户请求，默认 Ctrl+Shift+←/→）：把
  /// **上一句 / 下一句**字幕的起点整体平移到当前播放点，一键把整轨粗对齐到当前台词时刻
  /// （再配合 z/x 微调）。与 z/x 的固定步进平移不同——这里按目标 cue 求**绝对**偏移。
  ///
  /// 决策全部集中在纯函数 [VideoPlayerController.snapSubtitleDelayMs]（选相邻 cue + 求
  /// 新 delayMs，可单测）；本方法只做胶水：取 controller 实时 cues/positionMs 与当前
  /// `_delayMs`，拿到新延迟后走既有权威写穿 [_setDelayMs]（clamp + 落盘 + OSD + 即时重算）。
  /// 无 controller / 无 cue / 位置未就绪 / 已是首末句无相邻 cue 时 no-op（不弹窗、不改延迟）。
  ///
  /// 返回本次实际写穿的新延迟（毫秒），供**调轴面板按钮**路径把滑条 / 数值输入框 / 波形
  /// 预览同步到新值——与 [_autoAlignSubtitle] 同款契约（TODO-1206）：面板持有自己的本地
  /// 权威镜像 `_delayMs`，若这里只写穿页面侧而不回传，点完按钮面板控件会停在旧值。
  /// no-op 的各分支返回 null（面板据此保持原值不动）。键盘路径忽略返回值，行为不变。
  ///
  /// TODO-2837：本对齐（连同波形对轴 / 自动对轴）**只作用于主字幕轨**；副字幕的
  /// asbplayer 式/波形对齐是后续工作，本轮副轨只有快速设置面板的独立调轴段。
  int? _snapSubtitleDelayToCue({required bool next}) {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return null;
    final int? newDelayMs = VideoPlayerController.snapSubtitleDelayMs(
      cues: controller.cues,
      positionMs: _subtitleClockSinkMs(controller),
      currentDelayMs: _delayMs,
      next: next,
    );
    if (newDelayMs == null) return null;
    unawaited(_setDelayMs(newDelayMs));
    return newDelayMs;
  }

  /// 本机 / host 现成的整集音源（同步判据）：本地视频有文件，或互联远端视频能请 host
  /// 裁整集音轨。自动对轴与波形只认它——在线流那两样只从流里裁要看的那一段
  /// （[_streamAlignAudio]），不为它们拉整集。
  bool get _hasLocalOrHostTimingAudio =>
      _hasLocalOrHostTimingAudioOf(_episodeSlot.current);

  /// [session] 这一程的 [_hasLocalOrHostTimingAudio]（异步路径 await 之后用）。
  bool _hasLocalOrHostTimingAudioOf(VideoEpisodeSession session) =>
      (_controller?.videoPath?.isNotEmpty ?? false) ||
      _remoteHostVideoTargetOf(session) != null ||
      (_driver.discSource?.fetchTitleAudio != null &&
          _remoteDiscHostTitle() != null);

  /// 非互联的远端流能不能把整集音频拉到本机（[videoStreamSubtitleAudioAvailable]）。
  bool get _streamWholeAudioAvailable =>
      _streamWholeAudioAvailableOf(_episodeSlot.current);

  /// [session] 这一程的 [_streamWholeAudioAvailable]（异步路径 await 之后用）。
  bool _streamWholeAudioAvailableOf(VideoEpisodeSession session) =>
      _driver.subtitleRoute.streamsWholeAudio(session);

  /// 转录 / 重定时有没有整集音源可用（同步判据，决定入口显不显示）：本机 / host 现成的
  /// （[_hasLocalOrHostTimingAudio]），或在线流能把整集音频拉到本机。
  bool get _canResolveSubtitleTimingAudio =>
      _canResolveSubtitleTimingAudioOf(_episodeSlot.current);

  /// [session] 这一程的 [_canResolveSubtitleTimingAudio]（异步路径 await 之后用）。
  bool _canResolveSubtitleTimingAudioOf(VideoEpisodeSession session) =>
      _hasLocalOrHostTimingAudioOf(session) ||
      _streamWholeAudioAvailableOf(session);

  /// 字幕对轴 / 重定时的音频输入。本地视频就是视频文件本身（带当前音轨下标）；互联
  /// 远端视频请 host 在本地裁出**整集**当前音轨（复用制卡的 clipaudio 端点，老 host
  /// 也有）落到本机临时文件——远端流本身 client ffmpeg 抓不动（自签 https / token，
  /// BUG-891 / BUG-1004），而波形、互相关、设备端转录都要一个本地文件。产物是单音轨
  /// 音频，下标不再适用。其它远端流（在线源 / 媒体服务器 / 云盘流）把整集音频拉到
  /// 本机稳定副本（[_stageStreamWholeAudioWithDialog]：有进度、可取消，拉前现取地址），
  /// 同样是单音轨。拿不到时返回 null（调用方各自降级）。
  Future<_SubtitleTimingAudio?> _resolveSubtitleTimingAudio() async {
    // 取的是这一程的整集音频：await 之后的 host 定位按它（换集后不取新一集的）。
    final VideoEpisodeSession session = _episodeSlot.current;
    final VideoPlayerController? controller = _controller;
    if (controller == null) return null;
    final String? videoPath = controller.videoPath;
    if (videoPath != null && videoPath.isNotEmpty) {
      return (
        path: videoPath,
        audioStreamIndex: controller.currentAudioStreamIndex,
        audioStreamCount: controller.realAudioStreamCount,
      );
    }
    return _driver.subtitleRoute.wholeTimingAudio(controller, session);
  }

  /// 本机没有视频文件的原盘会话：请 host 在它本地裁出当前 title 的整集当前音轨
  /// （[_LibrarySubtitleRoute.wholeTimingAudio]）；不是远端原盘会话 / title 定位不到时 null。
  Future<_SubtitleTimingAudio?> _discTitleTimingAudio(
    VideoPlayerController controller,
  ) async {
    // 远端原盘会话：请 host 在它本地裁出当前 title 的整集当前音轨（库里没有行的 title
    // 带 discTitle，见 [RemoteDiscMenuSource.hostTitleFor]）。
    final RemoteDiscHostTitle? discTitle = _remoteDiscHostTitle();
    final RemoteDiscTitleAudioFetch? discFetch =
        _driver.discSource?.fetchTitleAudio;
    if (discTitle != null && discFetch != null) {
      final int durationMs = controller.durationMs ?? 0;
      if (durationMs <= 0) return null;
      final int? audioStreamIndex = controller.currentAudioStreamIndex;
      final int audioStreamCount = controller.realAudioStreamCount;
      return _cachedRemoteTimingAudio(
        'disc|${discTitle.key}|${audioStreamIndex ?? '-'}',
        (File dest) => discFetch(
          discTitle,
          dest,
          startMs: 0,
          endMs: durationMs,
          audioStreamIndex: audioStreamIndex,
          audioStreamCount: audioStreamCount,
        ),
      );
    }
    return null;
  }

  /// 远端流的整集音频（[_RemoteSubtitleRoute.wholeTimingAudio]）：在线流拉到本机稳定副本，
  /// 互联 host 请它在本地裁整集当前音轨。
  Future<_SubtitleTimingAudio?> _remoteWholeTimingAudio(
    RemoteVideoPlaybackBackend remote,
    VideoPlayerController controller,
    VideoEpisodeSession session,
  ) async {
    if (_remoteHostVideoTargetOf(session) == null &&
        _streamWholeAudioAvailableOf(session)) {
      final File? staged = await _stageStreamWholeAudioWithDialog(remote);
      if (staged == null) return null;
      return (
        path: staged.path,
        audioStreamIndex: null,
        audioStreamCount: null,
      );
    }
    final VideoSubtitleWholeAudioFetch? fetch = remote.subtitleSources
        .hostWholeEpisodeAudio(
          session.identity,
          durationMs: controller.durationMs ?? 0,
          audioStreamIndex: controller.currentAudioStreamIndex,
          audioStreamCount: controller.realAudioStreamCount,
        );
    if (fetch == null) return null;
    return _cachedRemoteTimingAudio(fetch.key, fetch.download);
  }

  /// host 裁好的整集音轨（[download] 把它落到给定文件），按 [key]（来源 + 音轨）缓存在
  /// [_remoteTimingAudioFetches]。产物是单音轨音频，下标不再适用。
  Future<_SubtitleTimingAudio?> _cachedRemoteTimingAudio(
    String key,
    Future<void> Function(File dest) download,
  ) async {
    final Future<String?> fetch = _remoteTimingAudioFetches.putIfAbsent(
      key,
      () => _fetchRemoteTimingAudio(download),
    );
    final String? path = await fetch;
    if (path == null) {
      // 失败不缓存：下次点入口重新请求（host 可能刚升级 / 网络刚恢复）。
      if (identical(_remoteTimingAudioFetches[key], fetch)) {
        _remoteTimingAudioFetches.remove(key);
      }
      return null;
    }
    return (path: path, audioStreamIndex: null, audioStreamCount: null);
  }

  /// 媒体服务器（Emby / Jellyfin / Plex）与在线源的流：对轴音源就是播放中的流本身
  /// （用户反馈 5m4b74SHhv）。判据与制卡同一条：[videoMiningInputUsesPlaybackRelay]
  /// 认可的流，制卡已经能经播放中继 + 防盗链头让 ffmpeg 读它。
  StreamAlignAudioInput? get _streamAlignAudio {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return null;
    final RemoteVideoClient? client = _backend.capability<RemoteVideoClient>();
    return resolveStreamAlignAudioInput(
      miningSource: controller.miningSource,
      miningAudioSource: controller.miningAudioSource,
      usesPlaybackRelay: (String source) => videoMiningInputUsesPlaybackRelay(
        remoteClient: client,
        mediaSource: source,
      ),
      currentAudioStreamIndex: controller.currentAudioStreamIndex,
      realAudioStreamCount: controller.realAudioStreamCount,
    );
  }

  /// 波形 / 自动对轴有没有音源：本机 / host 现成的整集音源（[_hasLocalOrHostTimingAudio]）
  /// 或可读的流。ASR 转录 / 重定时要整集，在线流为它们把整集拉到本机
  /// （[_canResolveSubtitleTimingAudio]）。
  bool get _canResolveSubtitleAlignAudio =>
      _canResolveSubtitleAlignAudioOf(_episodeSlot.current);

  /// [session] 这一程的 [_canResolveSubtitleAlignAudio]（异步路径 await 之后用）。
  bool _canResolveSubtitleAlignAudioOf(VideoEpisodeSession session) =>
      _hasLocalOrHostTimingAudioOf(session) || _streamAlignAudio != null;

  /// 本次**自动对轴**的探测上界：整集音源（本地文件 / 互联 host）读
  /// [kSubtitleAutoAlignProbeLimitMs]；只能读流时只拉前 [kStreamSubtitleAlignProbeLimitMs]，
  /// 抽音、`-t` 与 cue 栅格化上界都取它（见 [subtitleAlignProbeLimitMs]）。人工波形视图
  /// **不**用它：时间窗是片长全程、按段懒抽（[_loadSubtitleWaveformSegment]，反馈 EUvw-RjUE4）。
  int get _subtitleAlignProbeLimitMs =>
      subtitleAlignProbeLimitMs(fromStream: !_hasLocalOrHostTimingAudio);

  /// 自动对轴的音频输入。整集音源优先；否则从流里只裁出它实际会看的前
  /// [_subtitleAlignProbeLimitMs]（时间轴与本地视频完全同源），不必拉整集。按「流 + 音轨」缓存，失败不缓存。
  Future<_SubtitleTimingAudio?> _resolveSubtitleAlignAudio() async {
    if (_hasLocalOrHostTimingAudio) return _resolveSubtitleTimingAudio();
    final VideoPlayerController? controller = _controller;
    final StreamAlignAudioInput? input = _streamAlignAudio;
    final int durationMs = controller?.durationMs ?? 0;
    if (controller == null || input == null || durationMs <= 0) return null;
    final String key = input.cacheKey;
    final Future<String?> fetch = _remoteTimingAudioFetches.putIfAbsent(
      key,
      () => _fetchStreamAlignAudio(
        controller,
        input,
        startMs: 0,
        endMs: math.min(durationMs, _subtitleAlignProbeLimitMs),
      ),
    );
    final String? path = await fetch;
    if (path == null) {
      if (identical(_remoteTimingAudioFetches[key], fetch)) {
        _remoteTimingAudioFetches.remove(key);
      }
      return null;
    }
    return (path: path, audioStreamIndex: null, audioStreamCount: null);
  }

  /// 从流里裁出 `[startMs, endMs)` 的音频到临时文件（自动对轴的前 N 分钟 / 波形视图的
  /// 一段）。[announce] = 弹「正在拉取远端音频」OSD（波形视图按段抽时不弹：视图里有段级
  /// 加载遮罩，且 OSD 会被对轴弹窗盖住）。
  Future<String?> _fetchStreamAlignAudio(
    VideoPlayerController controller,
    StreamAlignAudioInput input, {
    required int startMs,
    required int endMs,
    bool announce = true,
  }) async {
    if (announce && mounted) {
      _showOsd(
        t.video_subtitle_remote_audio_fetching,
        icon: FushiIcons.audio,
        severity: ToastSeverity.info,
      );
    }
    final Map<String, String> headers = _streamHttpHeaderFields;
    final ({String url, Future<void> ready}) relayed = relayFfmpegRemoteInput(
      input.source,
      // 外挂音轨播放器不单独报容器（常是伪装成图片的 HLS），交给登记时按正文判。
      isHls: input.audioOnly ? null : controller.isHlsStream(),
      headers: headers,
    );
    await relayed.ready;
    final Directory dir = await AppPaths.areaDirectory(
      AppStorageArea.timingAudioTemp,
    );
    await dir.create(recursive: true);
    return extractAudioSegmentViaFfmpeg(
      inputPath: ffmpegRemoteInputFor(relayed.url),
      startMs: startMs,
      endMs: endMs,
      outputPath: p.join(
        dir.path,
        'stream_${DateTime.now().microsecondsSinceEpoch}.aac',
      ),
      audioStreamIndex: input.audioStreamIndex,
      audioStreamCount: input.audioStreamCount,
      httpHeaders: headers,
      // 读流至多与实时播放一样慢；再留两分钟连接 / 收尾余量。
      timeout: Duration(milliseconds: endMs - startMs + 120000),
    );
  }

  Future<String?> _fetchRemoteTimingAudio(
    Future<void> Function(File dest) download,
  ) async {
    if (mounted) {
      _showOsd(
        t.video_subtitle_remote_audio_fetching,
        icon: FushiIcons.audio,
        severity: ToastSeverity.info,
      );
    }
    File? dest;
    try {
      final Directory dir = await AppPaths.areaDirectory(
        AppStorageArea.timingAudioTemp,
      );
      await dir.create(recursive: true);
      dest = File(
        p.join(dir.path, 'timing_${DateTime.now().microsecondsSinceEpoch}.aac'),
      );
      // 单声道 64k（clipaudio 默认）：与制卡压缩档同规格，波形 / 互相关 / 16 kHz 转录
      // 都绰绰有余，24 分钟一集约 11 MB。
      await download(dest);
      if (await dest.exists() && await dest.length() > 0) return dest.path;
    } catch (e, st) {
      ErrorLogService.instance.log('video.remoteTimingAudio', e, st);
    }
    try {
      if (dest != null && await dest.exists()) await dest.delete();
    } catch (_) {}
    return null;
  }

  /// 退页时删掉为对轴 / 重定时拉下来的远端音轨临时文件。
  void _discardRemoteTimingAudio() {
    for (final Future<String?> fetch in _remoteTimingAudioFetches.values) {
      unawaited(
        fetch.then((String? path) async {
          if (path == null) return;
          try {
            await File(path).delete();
          } catch (_) {}
        }),
      );
    }
    _remoteTimingAudioFetches.clear();
  }

  /// TODO-701 阶段1：一键字幕自动对轴。抽当前视频的逐帧音频能量包络（[extractAudioEnergyEnvelope]
  /// 经 ffmpeg 抽象），与字幕 cue 时间轴栅格化后做互相关（[bestOffsetMsByCrossCorrelation]）
  /// 求**整体平移** offset，再走现有 [_setDelayMs] 写穿 `delayMs` 落盘（零新持久化）。
  ///
  /// **只整体平移、不重排 cue、不解帧率漂移**——等价于自动算出「手动延迟」该填多少。
  /// 输入不足（无 cue/无视频路径/无音频包络）或置信度低于阈值时**不**改动延迟，仅弹
  /// 低置信 OSD（避免乱平移）。ffmpeg 不可用 / 超时 / 无音轨时包络为空，
  /// 走 noData 分支安全降级（[extractAudioEnergyEnvelope] 已 debugPrint 诊断）。
  ///
  /// TODO-1206：返回本次实际写穿的整体平移 offset（毫秒），供快速设置面板把滑条/数值
  /// 输入框/波形预览同步刷新到自动算出的延迟；低置信 / noData / 输入不足等**不改延迟**
  /// 的分支返回 null（面板据此保持原值不动）。
  Future<int?> _autoAlignSubtitle() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return null;
    final List<AudioCue> cues = controller.cues;
    final int? durationMs = controller.durationMs;
    if (cues.isEmpty || !_canResolveSubtitleAlignAudio) {
      _showOsd(
        t.video_subtitle_auto_align_low_confidence,
        severity: ToastSeverity.warning,
      );
      return null;
    }
    // 时长缺失时用最后一条 cue 的结束时间兜底（cue 升序由 setCues 保证），仍能栅格化。
    final int rawDurationMs = (durationMs != null && durationMs > 0)
        ? durationMs
        : cues.last.endMs;
    // 性能截断（TODO-413）：cue 栅格化上界与 [extractAudioEnergyEnvelope] 的 ffmpeg `-t`
    // 取同一上界（前 N 分钟），两侧栅格都从 t=0 同 binMs 起、截到同一上界，相位一致不偏；
    // 超界的 cue 在 [buildCueActivityEnvelope] 内按 length 自然 clamp/跳过（不进活动序列）。
    final int probeLimitMs = _subtitleAlignProbeLimitMs;
    final int effectiveDurationMs = math.min(rawDurationMs, probeLimitMs);
    // 抽音频要几十秒：期间原地换集（远端 / 在线合集复用同一个 controller）或换了字幕源，
    // 算出的平移量就不属于现在的视频，丢弃而不是写进新一集的调轴。
    final VideoEpisodeSession loadSeq = _episodeSlot.current;
    final int cueEpoch = controller.cueSourceEpoch;
    bool isCurrent() =>
        mounted &&
        identical(_controller, controller) &&
        loadSeq.isEpisodeCurrent &&
        controller.cueSourceEpoch == cueEpoch;

    _showOsd(
      t.video_subtitle_auto_align_running,
      icon: Icons.auto_fix_high,
      severity: ToastSeverity.info,
    );

    final SubtitleAutoAlignResult? result = await runSubtitleAutoAlign(
      cues: cues,
      durationMs: effectiveDurationMs,
      isCurrent: isCurrent,
      loadAudioEnergy: () async {
        final _SubtitleTimingAudio? audio = await _resolveSubtitleAlignAudio();
        if (audio == null || !isCurrent()) return const <double>[];
        return extractAudioEnergyEnvelope(
          videoPath: audio.path,
          windowMs: kSubtitleAutoAlignBinMs,
          audioStreamIndex: audio.audioStreamIndex,
          audioStreamCount: audio.audioStreamCount,
          limitMs: probeLimitMs,
        );
      },
    );
    // await 返回到这里之间也可能换集：写延迟前再核一次身份。
    if (result == null || !isCurrent()) return null;

    switch (result.status) {
      case SubtitleAutoAlignStatus.aligned:
        // 走现有写穿路径：controller 即时重算 cue + 落盘 delayMs + 角标 OSD。
        await _setDelayMs(result.offsetMs);
        if (!isCurrent()) return null;
        _showOsd(
          t.video_subtitle_auto_align_done(ms: result.offsetMs),
          icon: Icons.auto_fix_high,
          severity: ToastSeverity.success,
        );
        // TODO-1206：回传实际平移量，让面板把滑条/数值/波形同步到新延迟。
        return result.offsetMs;
      case SubtitleAutoAlignStatus.lowConfidence:
      case SubtitleAutoAlignStatus.noData:
        _showOsd(
          t.video_subtitle_auto_align_low_confidence,
          severity: ToastSeverity.warning,
        );
        return null;
    }
  }

  /// TODO-1051 阶段B / 反馈 EUvw-RjUE4：为字幕对轴波形视图抽一段 `[startMs, endMs)` 的
  /// 逐帧音频能量包络（原始 dB 序列）。
  ///
  /// 波形视图的时间窗是**片长全程**、按段懒抽（[SubtitleWaveformSegments]：视口滚到哪段才
  /// 请求哪段），这里只抽被请求的那一段：整集音源（本地文件 / 互联 host 裁好的整集音轨）
  /// 用输入端 `-ss`/`-t` 从文件里切；只能读流时只从流里拉这一段音频再抽——不会一打开就把
  /// 整集拉下来。历史上这里沿用自动对轴的探测上界 [_subtitleAlignProbeLimitMs]（本地 20
  /// 分钟），24 分钟的一集 20:00 之后无波形、拖不过去；该上界只属于互相关，这里**不再**用。
  ///
  /// 按「音源 + 当前音轨 + 段区间」缓存非空结果（[WaveformEnvelopeCache]）：重开视图、滚回
  /// 看过的段不再重跑 ffmpeg；切视频 / 切音轨换音源 key 即清空。无 controller / 无音源 /
  /// ffmpeg 抽不出时返回空列表，视图按段降级（首段为空则入口提示不可用、不崩不空白）。
  Future<List<double>> _loadSubtitleWaveformSegment(
    int startMs,
    int endMs,
  ) async {
    final VideoPlayerController? controller = _controller;
    if (controller == null || endMs <= startMs) return const <double>[];
    final int? audioStreamIndex = controller.currentAudioStreamIndex;
    if (_hasLocalOrHostTimingAudio) {
      final _SubtitleTimingAudio? audio = await _resolveSubtitleTimingAudio();
      if (audio == null) return const <double>[];
      return _subtitleWaveformCache.resolve(
        '${audio.path}|$audioStreamIndex',
        startMs,
        endMs,
        // TODO-1244：波形显示走更细的 [kSubtitleWaveformWindowMs]（20ms=50 帧/秒），密度接近
        // 成熟波形工具、句间静音可辨；自动对轴仍用 100ms 采样，两者互不影响（独立探测/缓存）。
        () => extractAudioEnergyEnvelope(
          videoPath: audio.path,
          windowMs: kSubtitleWaveformWindowMs,
          audioStreamIndex: audio.audioStreamIndex,
          audioStreamCount: audio.audioStreamCount,
          startMs: startMs,
          limitMs: endMs - startMs,
        ),
      );
    }
    final StreamAlignAudioInput? input = _streamAlignAudio;
    if (input == null) return const <double>[];
    return _subtitleWaveformCache.resolve(
      input.cacheKey,
      startMs,
      endMs,
      () => _extractStreamWaveformSegment(
        controller,
        input,
        startMs: startMs,
        endMs: endMs,
      ),
    );
  }

  /// 流音源的一段波形：只从流里裁出 `[startMs, endMs)` 的音频到临时文件，抽完包络即删。
  Future<List<double>> _extractStreamWaveformSegment(
    VideoPlayerController controller,
    StreamAlignAudioInput input, {
    required int startMs,
    required int endMs,
  }) async {
    final String? path = await _fetchStreamAlignAudio(
      controller,
      input,
      startMs: startMs,
      endMs: endMs,
      announce: false,
    );
    if (path == null) return const <double>[];
    try {
      // 裁出的文件时间轴从 0 起、只含这一段（单音轨），按段长截断即可。
      return await extractAudioEnergyEnvelope(
        videoPath: path,
        windowMs: kSubtitleWaveformWindowMs,
        limitMs: endMs - startMs,
      );
    } finally {
      try {
        await File(path).delete();
      } on FileSystemException catch (e) {
        debugPrint('[subtitle-waveform] temp segment cleanup failed: $e');
      }
    }
  }

  /// 字幕对轴/匹配快捷键（用户请求，默认 Shift+A）：从键盘一键弹波形对轴放大视图，
  /// 免去「控制栏 tune → 快速设置面板 → 字幕调轴区 → 点入口」四级操作。逻辑与
  /// [SubtitleWaveformAlignPanel] 的入口点击（懒抽波形 → 非空才弹 [SubtitleWaveformZoomView]）
  /// 完全一致、零第二套状态：调轴仍经 [_setDelayMs] 写回权威 `_delayMs`，自动对轴复用
  /// [_autoAlignSubtitle]，逐句试听 / 播放头 / 弹窗内快捷键与快速设置面板路径同源。
  ///
  /// 降级路径与面板入口同款：无 controller / 无字幕 cue / 无本地视频路径 / 抽波形返回空
  /// （无音轨 / ffmpeg 不可用 / 超时）时不弹窗，改弹 OSD 提示不可用（不崩不空白）。
  Future<void> _openSubtitleWaveformAlign() async {
    final VideoPlayerController? controller = _controller;
    if (controller == null) return;
    final List<AudioCue> cues = controller.cues;
    if (cues.isEmpty || !_canResolveSubtitleAlignAudio) {
      _showOsd(
        t.video_subtitle_waveform_unavailable,
        severity: ToastSeverity.warning,
      );
      return;
    }
    // 波形时间窗 = 片长全程（与面板入口 _SubtitleWaveformAlignPanelState 同一算式
    // [subtitleWaveformWindowEndMs]），包络按段懒抽：先抽播放头所在那段，非空才弹窗。
    final SubtitleWaveformSegments segments = SubtitleWaveformSegments(
      durationMs: subtitleWaveformWindowEndMs(
        durationMs: controller.durationMs ?? 0,
        cues: cues,
      ),
      loadSegment: _loadSubtitleWaveformSegment,
    );
    // 波形首段加载和面板播放头取同一字幕时钟。
    int? waveformPositionMs() => _subtitleClockSinkMs(controller);
    final int anchorMs = waveformPositionMs() ?? 0;
    final bool ready = await segments.ensureSegmentAt(anchorMs);
    if (!mounted || !ready) {
      segments.dispose();
      if (mounted) {
        _showOsd(
          t.video_subtitle_waveform_unavailable,
          severity: ToastSeverity.warning,
        );
      }
      return;
    }
    final bool canAutoAlign = cues.isNotEmpty;
    if (!context.mounted) {
      segments.dispose();
      return;
    }
    // guardOverlay：对轴弹窗（root navigator）会夺走视频键盘焦点，任何退出路径
    // （Esc / 点外部 / 抛异常）都必须归还——此前这里漏了归还，关掉弹窗后视频快捷键
    // 直到下次点画面才恢复，与同文件 Jimaku 对话框 / FilePicker 的既有范式不一致。
    try {
      await _focusOwnership.guardOverlay(
        () => showAppDialog<void>(
          context: context,
          useRootNavigator: true,
          builder: (BuildContext _) => SubtitleWaveformZoomView(
            segments: segments,
            cues: cues,
            initialDelayMs: _delayMs,
            onCommitDelay: _setDelayMs,
            onAutoAlign: canAutoAlign ? _autoAlignSubtitle : null,
            // 「上/下一句对齐到当前时间」：本弹窗必然有 cue（进入前已判空并降级），故直接
            // 接上执行体，与快速设置面板路径同源。
            onSnapDelayToCue: _snapSubtitleDelayToCue,
            onPlayCue: (int startMs) async {
              await controller.seekMs(startMs);
              await controller.play();
            },
            isPlaying: () => controller.isPlaying,
            onTogglePlayPause: () => _togglePlayFromSubtitleTool(controller),
            // 弹窗内复用视频页 registry 驱动的整表（尊重重映射）；排除会破坏弹窗自身的动作
            // （Escape 关弹窗 / 全屏 / 打开字幕列表 / 沉浸锁 / 再次打开对轴弹窗——避免递归叠栈）。
            keyboardShortcuts: buildVideoPlayerShortcutsFromRegistry(
              appModel.shortcutRegistry,
              _buildVideoShortcutActions(controller),
              exclude: const <ShortcutAction>{
                ShortcutAction.globalBack,
                ShortcutAction.videoToggleFullscreen,
                // BUG-2462：F11 也是视频全屏了，同样不在弹窗里切路由。
                ShortcutAction.globalToggleFullscreen,
                ShortcutAction.videoToggleSubtitleList,
                ShortcutAction.videoToggleImmersiveLock,
                ShortcutAction.videoOpenSubtitleAlign,
              },
            ),
            onSeek: (int ms) async {
              await controller.seekMs(ms);
            },
            positionListenable: controller,
            // positionMs 可空（未就绪）；与快速设置面板路径同用 -1 哨兵 = 不画播放头。
            currentPositionMs: () => waveformPositionMs() ?? -1,
          ),
        ),
      );
    } finally {
      segments.dispose();
    }
  }
}

/// 字幕延迟 +/- 快捷键（用户请求，默认 z/x）每次整体平移的步进（毫秒）。取 100ms
/// = mpv 字幕延迟键 `z`/`x` 的 0.1s 惯例；与快速设置面板 ±50 / ±1000 步进正交（都经
/// [_setDelayMs] 写穿同一权威 `_delayMs`）。
const int _kSubtitleDelayNudgeMs = 100;

/// 字幕对轴 / 重定时的音频输入（见 `_resolveSubtitleTimingAudio`）。
typedef _SubtitleTimingAudio = ({
  String path,
  int? audioStreamIndex,
  int? audioStreamCount,
});

/// [_VideoFushiPageState._transcribeVideoSpeech] 的「转录这一步」：单音轨文件 → SRT
/// 路径；取消返回 null。
typedef _VideoSpeechTranscriber = Future<String?> Function(String audioPath);

/// [_VideoFushiPageState._alignSubtitleToEmbeddedTracks] 的确认答案提供者（与
/// `_confirmReferenceSync` 同签名）。
typedef _VideoAlignConfirm =
    Future<bool> Function({
      required String title,
      required String body,
      required String action,
    });

/// 图形字幕 OCR 两个一次性同意的无头答案（替换 app 内询问框，写入同一份同意状态）。
class _GraphicOcrConsentGates {
  const _GraphicOcrConsentGates({
    required this.decideAiDefault,
    required this.confirmLensUpload,
  });

  /// 替换「低置信度默认交给 LLM」询问（`ensureMangaAiOcrDefaultDecided`）。
  final Future<void> Function() decideAiDefault;

  /// 替换 Google Lens 上传披露（`ensureGoogleLensDisclosure`）；false = 未同意。
  final Future<bool> Function() confirmLensUpload;
}

/// 本地视频内封文本轨正在后台读取完整字幕（整轨抽取）的一份状态：字幕面板顶部据此显示
/// 「正在读取完整字幕」行与停止按钮（[_VideoSubtitle._cancelEmbeddedTextFullLoad]）。
///
/// 只描述「还在读」，不锁任何菜单项——抽取期间主字幕已由播放器解码顶着显示，用户随时
/// 可以另选；另选时按 [selectSeq] 作废本次结果。
class _EmbeddedTextFullLoad {
  const _EmbeddedTextFullLoad({
    required this.label,
    required this.videoPath,
    required this.selectSeq,
  });

  /// 正在读取的那条轨的菜单标签。
  final String label;

  /// 读的是哪个视频（换集时据此撤掉）。
  final String videoPath;

  /// 发起它的那次用户选择的开工；null = 播放器起播后的自动加载。
  final VideoTrackChoice? selectSeq;
}
