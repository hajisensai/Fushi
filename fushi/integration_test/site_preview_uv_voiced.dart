// 版本更新视频的实机场景（见 site_preview_update_video_scenes.dart 文件头）。
//
// uv-voiced：有声漫画。AI 标注与 TTS 都不真跑（离线、不可控）：场景直接播种
// 「已标注说话人 + 已指派声音 + 每句已出配音」的状态，落盘形态与真生成一致——
// - 演出稿 `<db>/tts_cast/<sha1>.manga-script.json`（[mangaAudioScriptStoreFor]）；
// - 成品清单 + 每句音频 `<db>/manga_audio/<sha1>/`（[mangaRenderManifestFile]）；
// - 成品登记进 `Audiobooks` / `AudioCues`（[registerMangaAudio]，阅读器按它起播）；
// - 声音预设进 TTS 偏好（制作台的指派行按预设名显示）。
// 配音、说话人、停顿全部来自夹具 `voiced/lines.json`，是 app 真正生成过的成品；
// 不在录制时另找声音顶替——观众听到的必须是这个功能本来的样子。
part of 'site_preview_capture_itest.dart';

const String _kUvVoicedKey = 'uv-voiced';

/// 夹具里的一句：成品配音 + 演出稿要的说话人信息。
class _UvVoicedLine {
  _UvVoicedLine(Map<String, Object?> json)
    : page = json['page']! as int,
      blocks = (json['blocks']! as List<Object?>).cast<int>(),
      finalSpeaker = json['speaker']! as String,
      speaker = (json['guess'] ?? json['speaker']!) as String,
      confidence = (json['confidence'] as num?)?.toDouble() ?? 0.92,
      kind = CastLineKind.parse(json['kind'])!,
      file = json['file']! as String,
      beatMs = json['beatMs']! as int,
      durationMs = json['durationMs']! as int;

  final int page;
  final List<int> blocks;

  /// AI 标的说话人（演出稿）；把握低的几句会标错，进复核队列。
  final String speaker;
  final double confidence;

  /// 成品清单里的说话人（复核改过的按改后的）。
  final String finalSpeaker;
  final CastLineKind kind;

  /// `voiced/` 下的配音文件。
  final String file;
  final int beatMs;
  final int durationMs;
}

/// 读夹具：台词按朗读顺序；`voices` 是角色 → 声音预设名。
(List<_UvVoicedLine>, Map<String, String>) _uvVoicedFixture() {
  final Map<String, Object?> json =
      jsonDecode(File(p.join(_kUv, 'voiced', 'lines.json')).readAsStringSync())
          as Map<String, Object?>;
  return (
    <_UvVoicedLine>[
      for (final Object? l in json['lines']! as List<Object?>)
        _UvVoicedLine(l! as Map<String, Object?>),
    ],
    (json['voices']! as Map<String, Object?>).cast<String, String>(),
  );
}

String _uvVoicedPresetId(String speaker) => 'uv-voice-$speaker';

/// 播种「已标注 + 已指派 + 已生成」的一卷有声漫画。
Future<void> _uvVoicedSeed(_Ctx c) async {
  final AppModel appModel = c.appModel;
  final (List<_UvVoicedLine> fixture, Map<String, String> voices) =
      _uvVoicedFixture();
  if (await appModel.database.getEpubBook(_kUvVoicedKey) == null) {
    await _seedDemoManga(
      c,
      root: _kUv,
      bookKey: _kUvVoicedKey,
      title: (_uvJson()['manga']! as Map<String, Object?>)['title']! as String,
    );
  }
  final EpubBookRow book = (await appModel.database.getEpubBook(
    _kUvVoicedKey,
  ))!;
  // 夹具给两页时从第一页起就对开：默认会把首页当封面单独摆，横屏两侧空出大片黑边。
  await appModel.prefsRepo.setMangaSpreadOffset(0);
  // 页图 url 改成真实导入的形态（`images/<名>`，与 `enumerateMangaPages` 同口径）：
  // 逐句复核按它找原页图；共用的 [_seedDemoManga] 写的是裸文件名。
  final File mangaJson = File(
    p.join(rootRegistry.resolve(book.extractDir!), book.epubPath),
  );
  final Map<String, Object?> raw =
      jsonDecode(await mangaJson.readAsString()) as Map<String, Object?>;
  for (final Object? page in raw['pages']! as List<Object?>) {
    final Map<String, Object?> m = page! as Map<String, Object?>;
    final String url = m['url']! as String;
    if (!url.startsWith('images/')) m['url'] = 'images/$url';
  }
  await mangaJson.writeAsString(jsonEncode(raw));
  final MokuroPayload payload = parseMangaJson(await mangaJson.readAsString());
  final String signature = mangaPayloadOcrSignature(payload);
  String textOf(_UvVoicedLine l) => <String>[
    for (final int b in l.blocks) payload.images[l.page].blocks[b].lines.join(),
  ].join();

  // 声音预设：制作台的指派行显示预设名。
  final TtsServices tts = TtsServices.of(appModel.prefsRepo);
  await tts.store.savePresets(<TtsVoicePreset>[
    for (final MapEntry<String, String> v in voices.entries)
      TtsVoicePreset(
        id: _uvVoicedPresetId(v.key),
        providerId: 'irodori',
        name: v.value,
      ),
  ]);
  final String firstVoice = _uvVoicedPresetId(voices.keys.first);
  await tts.store.setActivePresetId(firstVoice, selected: true);

  // 演出稿：AI 标的说话人 / 类型 / 把握 + 角色表 + 按角色的声音指派。
  final List<MangaScriptLine> lines = <MangaScriptLine>[
    for (final _UvVoicedLine l in fixture)
      MangaScriptLine(
        page: l.page,
        blocks: l.blocks,
        speaker: l.speaker,
        kind: l.kind,
        confidence: l.confidence,
      ),
  ];
  final MangaAudioScript script = MangaAudioScript(
    engineSignature: signature,
    voices: CastVoiceAssignment(
      defaultVoice: firstVoice,
      byCharacter: <String, String>{
        for (final String name in voices.keys) name: _uvVoicedPresetId(name),
      },
    ),
    roster: <String, TtsCastCharacter>{
      for (final String name in voices.keys)
        name: TtsCastCharacter(name: name, gender: 'female', age: 'teen'),
    },
    lines: lines,
    annotatedPages: <int>{for (final _UvVoicedLine l in fixture) l.page},
  );
  await mangaAudioScriptStoreFor(appModel).save(_kUvVoicedKey, script);

  // 成品：每句一段配音 + 清单，登记进库。
  final File manifestFile = mangaRenderManifestFile(appModel, _kUvVoicedKey);
  final Directory audioDir = manifestFile.parent..createSync(recursive: true);
  final List<String> ids = <String>[
    for (final MangaScriptLine l in lines) l.lineId,
  ];
  for (final _UvVoicedLine l in fixture) {
    File(
      p.join(_kUv, 'voiced', l.file),
    ).copySync(p.join(audioDir.path, l.file));
  }
  final MangaRenderManifest manifest = MangaRenderManifest(
    pageCount: payload.images.length,
    engineSignature: signature,
    lines: <MangaRenderedLine>[
      for (final (int i, _UvVoicedLine l) in fixture.indexed)
        MangaRenderedLine(
          lineId: ids[i],
          page: l.page,
          blocks: l.blocks,
          speaker: l.finalSpeaker,
          kind: l.kind,
          beatMs: l.beatMs,
          file: l.file,
          durationMs: l.durationMs,
          text: textOf(l),
          voice: _uvVoicedPresetId(l.finalSpeaker),
        ),
    ],
  );
  await manifest.save(manifestFile);
  await registerMangaAudio(
    appModel.database,
    bookKey: _kUvVoicedKey,
    manifestFile: manifestFile,
    manifest: manifest,
  );
  debugPrint('[site-preview] uv-voiced seeded lines=${lines.length}');
}

/// 有声漫画：工作台（演出稿 / 角色与配音）→ 制作台的声音指派 → 逐句复核改说话人
/// → 阅读器里播成品配音（气泡高亮跟读）。
Future<void> _sceneUvVoiced(_Ctx c) async {
  expect(_kUv, isNotEmpty, reason: 'uv-voiced 需要 SITE_PREVIEW_UV');
  final WidgetTester tester = c.tester;
  final FocusDriver driver = FocusDriver(tester);
  final List<TtsVoicePreset> presetsBefore = TtsServices.of(
    c.appModel.prefsRepo,
  ).store.loadPresets();
  final TtsVoiceSelection activeBefore = TtsServices.of(
    c.appModel.prefsRepo,
  ).store.activeSelection;
  await _uvVoicedSeed(c);
  // 夹具 `voicedMode: webtoon`：竖着铺满宽度读，气泡够大，朗读到哪句页面自己滚到哪句。
  final MangaReaderPreferences readerBefore =
      c.appModel.prefsRepo.mangaReaderPreferences;
  final bool webtoon = _uvJson()['voicedMode'] == 'webtoon';
  if (webtoon) {
    await c.appModel.prefsRepo.setMangaReaderPreferences(
      readerBefore.copyWithJson(<String, Object?>{
        'mode': MangaReadingMode.webtoon.storageKey,
        'longStripSidePadding': 12,
        'automaticBackground': false,
        'background': 'white',
      }),
    );
  }
  // 复核页停在第一句把握低的台词上，改成它真正的说话人。
  final _UvVoicedLine unsure = _uvVoicedFixture().$1.firstWhere(
    (_UvVoicedLine l) => l.speaker != l.finalSpeaker,
  );
  final String reviewKey = 'manga-audio-review-speaker-${unsure.finalSpeaker}';

  final BuildContext navContext = c.nav.context;
  unawaited(
    c.nav.push(
      adaptivePageRoute<void>(
        context: navContext,
        builder: (BuildContext context) => MangaAudioWorkbenchPage(
          appModel: c.appModel,
          bookKey: _kUvVoicedKey,
        ),
      ),
    ),
  );
  Finder key(String k) => find.byKey(ValueKey<String>(k));
  await _waitFor(
    tester,
    () => key('manga-audio-workbench-primary').evaluate().isNotEmpty,
    what: '有声漫画工作台就绪',
  );
  final RecordingWindow window = await _resizeClient(tester, _kUvSceneSize);
  await _hold(tester, const Duration(milliseconds: 2000));

  final (
    SitePreviewRecording rec,
    SitePreviewTimeline tl,
    SitePreviewCursor cursor,
  ) = await c.begin(
    'uv-voiced',
    window,
    const Offset(900, 500),
  );
  try {
    await _hold(tester, const Duration(milliseconds: 400));
    // 工作台：演出稿（AI 标好的说话人）→ 角色与配音 → 指派声音。
    await _uvPress(
      tester,
      cursor,
      driver,
      key('manga-audio-workbench-step-script'),
    );
    await _hold(tester, const Duration(milliseconds: 1400));
    await _uvPress(
      tester,
      cursor,
      driver,
      key('manga-audio-workbench-step-voices'),
      move: const Duration(milliseconds: 500),
    );
    await _hold(tester, const Duration(milliseconds: 700));
    await _uvPress(
      tester,
      cursor,
      driver,
      key('manga-audio-workbench-primary'),
    );
    await _waitFor(
      tester,
      () => key('manga-audio-voices').evaluate().isNotEmpty,
      what: '制作台声音指派',
    );
    cursor.hide();
    await _hold(tester, const Duration(milliseconds: 500));
    // 制作台：滚到声音指派（每个角色一行，显示指派的声音）。
    unawaited(
      Scrollable.ensureVisible(
        tester.element(key('manga-audio-voices')),
        duration: const Duration(milliseconds: 700),
        curve: Curves.easeInOutCubic,
      ),
    );
    await _hold(tester, const Duration(milliseconds: 1800));
    c.nav.pop();
    await _hold(tester, const Duration(milliseconds: 400));

    // 逐句复核：原页高亮这句的气泡；把握低的一句改说话人，自动跳下一句。
    unawaited(
      c.nav.push(
        adaptivePageRoute<void>(
          context: c.nav.context,
          builder: (BuildContext context) => MangaAudioReviewPage(
            appModel: c.appModel,
            bookKey: _kUvVoicedKey,
          ),
        ),
      ),
    );
    await _waitFor(
      tester,
      () => key(reviewKey).evaluate().isNotEmpty,
      what: '逐句复核就绪',
    );
    await _hold(tester, const Duration(milliseconds: 800));
    cursor.show(const Offset(1000, 640));
    await _uvPress(tester, cursor, driver, key(reviewKey));
    await _hold(tester, const Duration(milliseconds: 1100));
    await _uvPress(
      tester,
      cursor,
      driver,
      key('manga-audio-review-next'),
      move: const Duration(milliseconds: 600),
    );
    await _hold(tester, const Duration(milliseconds: 800));
    cursor.hide();

    // 阅读器：朗读 → 播成品配音，气泡逐句高亮。
    final int openAt = _sinceStart(rec);
    unawaited(
      c.nav.push(
        adaptivePageRoute<void>(
          context: c.nav.context,
          builder: (BuildContext context) => const FushiAppUiScaleNeutralizer(
            child: MangaFushiPage(item: null, bookKey: _kUvVoicedKey),
          ),
        ),
      ),
    );
    await _waitFor(
      tester,
      () => find
          .byKey(const ValueKey<String>('manga_content_ready'))
          .evaluate()
          .isNotEmpty,
      what: '漫画阅读页就绪',
    );
    // content_ready 之后 WebView 还要一阵才画出页图（实测约 1.5 秒黑屏）：多等一会儿，
    // 从复核页直接硬切到画好的阅读页。
    await _hold(tester, const Duration(milliseconds: 3200));
    tl.cut(openAt + 40, _sinceStart(rec) - 400);
    // 悬浮工具栏默认收着：点页外空白唤出（走 WebView 空白点击的同一个 JS 回调）。
    final dynamic reader = tester.state(find.byType(MangaFushiPage));
    final Finder readAloud = key('manga_reader_read_aloud_button');
    cursor.show(const Offset(330, 560));
    await cursor.moveTo(
      tester,
      const Offset(75, 420),
      duration: const Duration(milliseconds: 500),
    );
    await cursor.click(
      tester,
      onDown: () async {
        await reader.debugEvaluateJavascript(
          "window.flutter_inappwebview.callHandler('onTapEmpty')",
        );
      },
    );
    await _waitFor(
      tester,
      () => readAloud.evaluate().isNotEmpty,
      timeout: const Duration(seconds: 5),
      what: '阅读器工具栏「朗读」',
    );
    await _hold(tester, const Duration(milliseconds: 400));
    await _uvPress(tester, cursor, driver, readAloud);
    final int pressedAt = _sinceStart(rec);
    MangaAudioPlaybackDriver? audio() {
      final Object? companion =
          c.appModel.audiobookHost.audiobookSession.companion;
      return companion is MangaAudioPlaybackDriver ? companion : null;
    }

    await _waitFor(
      tester,
      () => audio()?.currentLine != null,
      what: '有声漫画开始播第一句',
    );
    cursor.hide();
    if (webtoon) {
      // 工具栏先收干净再开口：边念边收，淡出一丢帧顶上就闪一下，还压着正在念的气泡。
      // 停在第一句刚开始的地方，收完接着念；起播和收工具栏整段剪掉，留一口气的静止画面。
      await audio()?.pause();
      await reader.debugEvaluateJavascript(
        "window.flutter_inappwebview.callHandler('onTapEmpty')",
      );
      await _waitFor(
        tester,
        () => readAloud.evaluate().isEmpty,
        timeout: const Duration(seconds: 5),
        what: '工具栏收起',
      );
      await _hold(tester, const Duration(milliseconds: 2200));
      tl.cut(pressedAt + 250, _sinceStart(rec) - 1200);
      await audio()?.play();
    } else {
      // 起播（装播放器 + 页首 lead）那段剪掉：点下去紧接着第一句。
      tl.cut(pressedAt + 250, _sinceStart(rec) - 50);
    }
    final File manifestFile = mangaRenderManifestFile(
      c.appModel,
      _kUvVoicedKey,
    );
    String? playing;
    int spoken = 0;
    final Stopwatch guard = Stopwatch()..start();
    while (spoken <= 4 && guard.elapsed < const Duration(seconds: 40)) {
      final MangaRenderedLine? line = audio()?.currentLine;
      if (line != null && line.lineId != playing) {
        playing = line.lineId;
        spoken++;
        if (spoken > 4) break;
        tl.playAudio(p.join(manifestFile.parent.path, line.file));
        debugPrint('[site-preview] uv-voiced line ${line.lineId} ${line.text}');
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    await audio()?.pause();
    tl.stopAudio();
    await _hold(tester, const Duration(milliseconds: 700));
    await c.end(
      'uv-voiced',
      rec,
      tl,
      cursor,
      posterMs: 2500,
      outSize: _kUvSceneSize,
    );
  } finally {
    await c.appModel.audiobookHost.audiobookSession.stop();
    c.nav.popUntil((Route<dynamic> r) => r.isFirst);
    final TtsServices tts = TtsServices.of(c.appModel.prefsRepo);
    await tts.store.savePresets(presetsBefore);
    await tts.store.restoreActiveSelection(activeBefore);
    await c.appModel.prefsRepo.setMangaReaderPreferences(readerBefore);
    await _hold(tester, const Duration(seconds: 1));
  }
}
