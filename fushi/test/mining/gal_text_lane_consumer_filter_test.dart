import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/mining/galgame_japanese_locale.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/galgame_audio_encode.dart';
import 'package:fushi/src/mining/galgame_audio_source.dart';
import 'package:fushi/src/mining/galgame_text_process.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/sync/texthooker_service.dart';
import 'package:fushi/src/sync/texthooker_ws_client.dart';

/// IPC v13 消费期线程过滤守卫。
///
/// v13 把文本区改成按线程分道后，native 采集期**不再丢任何行**（每条线程写自己那条道，
/// 逐字重绘型 hook 物理上挤不掉别人的行）。代价是「只喂选定线程」这件事必须由消费方做，
/// 而这一步一旦做得和旧的 native 门控不等价，就是 BUG-1159 换个地方复发：
///
/// * 只按 threadId 精确匹配 → 同一 hook 面换了调用点（ctx 变）就整段台词消失；
/// * 不过滤 → 工作台被所有 hook 线程的文本灌满，配对也会拿错行。
///
/// 所以这里逐条钉死等价判据：未选定不放行、精确命中放行、同 hook 面放行、别的面不放行。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  GalHookSessionController build({
    required TexthookerService service,
    required Listenable endpoints,
    required EngineHookGalAudioSource engine,
  }) => GalHookSessionController(
    textService: service,
    isWindows: true,
    targetWow64Probe: (_) async => false,
    injectorResolver: ({required bool is32Bit}) async => 'injector.exe',
    engineSourceFactory:
        ({
          required int targetPid,
          required String? launchExe,
          required String injectorPath,
          required bool lunaPcHooks,
          int? lunaCodepage,
          List<String> launchArguments = const <String>[],
          String launchWorkdir = '',
          GalJapaneseLocaleMode japaneseLocaleMode =
              kGalDefaultJapaneseLocaleMode,
          String? contentLanguage,
        }) => engine,
    textPollInterval: const Duration(milliseconds: 5),
    endpointListenable: endpoints,
    endpointStatusLoader: () => const <TexthookerEndpointStatus>[],
  );

  Future<List<String>> run({
    required List<GalHookedLine> lines,
    required int? selectThreadId,
  }) async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _LaneEngine engine = _LaneEngine(lines: lines);
    final GalHookSessionController controller = build(
      service: service,
      endpoints: endpoints,
      engine: engine,
    );
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 21, pid: 555, title: 'lane game'),
    );
    if (selectThreadId != null) {
      await controller.selectTextThread(selectThreadId);
    }
    // 轮询是定时的；给它足够的轮次把 lines 消费完（不依赖具体条数，只等到稳定）。
    for (int i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final List<String> texts = service.entries
        .map((TexthookerLineEntry e) => e.text)
        .toList();
    await controller.close();
    endpoints.dispose();
    return texts;
  }

  // 同一 hook 面（face 相同）在不同剧情分支下 ctx 变化，thread_id 随之变——这正是
  // BUG-1159 的现场：真机上 textseq83 之后连续 16 句语音全都没有对应文本。
  const int kFace = 0xABCDEF;
  const List<GalHookedLine> kLines = <GalHookedLine>[
    GalHookedLine(
      seq: 1,
      timestampMs: 1000,
      text: '選定スレッドの台詞',
      threadId: 5,
      faceId: kFace,
      hookName: 'EmbedKrkrZ',
    ),
    GalHookedLine(
      seq: 2,
      timestampMs: 1100,
      text: 'メニュー用スレッドの文字',
      threadId: 77,
      faceId: 0x999999,
      hookName: 'TextRender',
    ),
    GalHookedLine(
      seq: 3,
      timestampMs: 1200,
      text: '同じフックの別呼び出し点',
      threadId: 6, // ctx 变 → thread_id 变，但 face 不变
      faceId: kFace,
      hookName: 'EmbedKrkrZ',
    ),
  ];

  test('未选定线程时一行都不喂（与 v12 起的 UX 一致，由预览区引导用户先挑）', () async {
    expect(await run(lines: kLines, selectThreadId: null), isEmpty);
  });

  test('只喂选定线程的行：别的线程即便同时在写，也不进工作台', () async {
    final List<String> texts = await run(lines: kLines, selectThreadId: 5);
    expect(texts, contains('選定スレッドの台詞'));
    expect(
      texts,
      isNot(contains('メニュー用スレッドの文字')),
      reason: 'v13 native 会把每条线程的行都送上来，消费期不过滤就会被灌满',
    );
  });

  test('同一 hook 面的兄弟线程照样放行（BUG-1159：ctx 一变 threadId 就变）', () async {
    final List<String> texts = await run(lines: kLines, selectThreadId: 5);
    expect(
      texts,
      contains('同じフックの別呼び出し点'),
      reason: '只按 threadId 精确匹配的话，这一句连同它后面整段台词都会被静默丢掉',
    );
  });

  // TYPEMOON x64 的剧情与顶部控制栏来自同一个 `typemoon` hook/face，但 LunaHook
  // 按完整 ThreadParam（含 ctx）把它们保留为两条可独立选择的线程。Fushi 不能为了
  // BUG-1159 的通用兼容，再把这两个明确分开的上下文合并回来。
  const List<GalHookedLine> kTypeMoonLines = <GalHookedLine>[
    GalHookedLine(
      seq: 1,
      timestampMs: 1000,
      text: '劇情の台詞',
      threadId: 5,
      faceId: kFace,
      sourceKind: 2,
      eventFlags: GalHookedLine.flagExactThreadContext,
      hookName: 'typemoon',
    ),
    GalHookedLine(
      seq: 2,
      timestampMs: 1100,
      text: '前のシーン、選択肢までジャンプします',
      threadId: 77,
      faceId: kFace,
      sourceKind: 2,
      eventFlags: GalHookedLine.flagExactThreadContext,
      hookName: 'typemoon',
    ),
  ];

  test('TYPEMOON 只消费精确线程，不把同 face 的顶部控制栏并入剧情', () async {
    final List<String> texts = await run(
      lines: kTypeMoonLines,
      selectThreadId: 5,
    );
    expect(texts, contains('劇情の台詞'));
    expect(
      texts,
      isNot(contains('前のシーン、選択肢までジャンプします')),
      reason: 'LunaHook 把完整 ThreadParam 上下文分开，Fushi 必须保持相同边界',
    );
  });

  test('TYPEMOON 顶部控制栏线程仍可被用户精确选择', () async {
    final List<String> texts = await run(
      lines: kTypeMoonLines,
      selectThreadId: 77,
    );
    expect(texts, contains('前のシーン、選択肢までジャンプします'));
    expect(texts, isNot(contains('劇情の台詞')));
  });

  // ── 同一 hook 面的两个调用点同时送来同一句（BUG-7043）──────────────────────
  //
  // 描边一遍、正文一遍各调一次 GetGlyphOutlineA：addr / faceId 相同，只有 ctx（threadId）
  // 不同。兄弟调用点仍须放行（BUG-1159），但同一句只能留一行。
  const int kOutline = 0x8e21;
  const int kBody = 0x6d4a;
  GalHookedLine gdi(int seq, int atMs, String text, int threadId) =>
      GalHookedLine(
        seq: seq,
        timestampMs: atMs,
        text: text,
        threadId: threadId,
        faceId: kFace,
        threadAddress: 0x7630b320,
        sourceKind: 2,
        hookName: 'GetGlyphOutlineA',
        hookCode: 'HQN@0:gdi32.dll:GetGlyphOutlineA',
      );
  const String kFirst = 'どうにもやる気が起こらない。';
  const String kSecond = '二つの姿の間に違和感が生じて、どうにも落ち着かなかった。';

  // 先让轮询把 lines 消费掉再依次选 [select]，走的是换线程后的历史回捞路径。
  Future<List<TexthookerLineEntry>> recovered(
    List<GalHookedLine> lines,
    List<int> select,
  ) async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final GalHookSessionController controller = build(
      service: service,
      endpoints: endpoints,
      engine: _LaneEngine(lines: lines),
    );
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 26, pid: 560, title: 'gdi game'),
    );
    for (int i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    for (final int thread in select) {
      await controller.selectTextThread(
        thread,
        threadKey: 'luna:${thread.toRadixString(16)}',
      );
    }
    final List<TexthookerLineEntry> entries = controller.workbenchLines;
    expect(
      controller.selectedSessionLines.map((TexthookerLineEntry e) => e.id),
      entries.map((TexthookerLineEntry e) => e.id),
      reason: '工作台与浮窗是同一份',
    );
    await controller.close();
    endpoints.dispose();
    return entries;
  }

  test('两个调用点同时送来同一句：无论谁先到、选的是谁，每句只留一行', () async {
    for (final List<int> order in <List<int>>[
      <int>[kBody, kOutline],
      <int>[kOutline, kBody],
    ]) {
      final List<GalHookedLine> lines = <GalHookedLine>[
        gdi(312, 1000, kFirst, order[0]),
        gdi(313, 1016, kFirst, order[1]),
        gdi(314, 3000, kSecond, order[0]),
        gdi(315, 3016, kSecond, order[1]),
      ];
      expect(await run(lines: lines, selectThreadId: kBody), <String>[
        kFirst,
        kSecond,
      ]);
      final List<TexthookerLineEntry> entries = await recovered(lines, <int>[
        kBody,
      ]);
      expect(entries.map((TexthookerLineEntry e) => e.text), <String>[
        kFirst,
        kSecond,
      ]);
      // 游戏内的语音配对只认选定线程的事件 seq，留下的必须是它的那一份身份。
      expect(
        entries.map((TexthookerLineEntry e) => e.nativeTextThreadId),
        everyElement(kBody),
      );
      expect(
        entries.map((TexthookerLineEntry e) => e.sourceSequence),
        order.first == kBody ? <int>[312, 314] : <int>[313, 315],
      );
    }
  });

  test('在两个调用点之间来回换线程：历史行跟着换身份，不重复、不丢、不乱序', () async {
    final List<GalHookedLine> lines = <GalHookedLine>[
      gdi(312, 1000, kFirst, kBody),
      gdi(313, 1016, kFirst, kOutline),
      gdi(314, 3000, kSecond, kOutline),
      gdi(315, 3016, kSecond, kBody),
    ];
    for (final List<int> select in <List<int>>[
      <int>[kBody, kOutline],
      <int>[kBody, kOutline, kBody],
    ]) {
      final List<TexthookerLineEntry> entries = await recovered(lines, select);
      expect(entries.map((TexthookerLineEntry e) => e.text), <String>[
        kFirst,
        kSecond,
      ]);
      expect(
        entries.map((TexthookerLineEntry e) => e.nativeTextThreadId),
        everyElement(select.last),
      );
    }
  });

  test('换剧情分支后只剩另一个调用点送字：不断流（BUG-1159）', () async {
    final List<GalHookedLine> lines = <GalHookedLine>[
      gdi(1, 1000, kFirst, kBody),
      gdi(2, 1010, kFirst, kOutline),
      gdi(3, 3000, kSecond, 0x1234),
    ];
    expect(await run(lines: lines, selectThreadId: kBody), <String>[
      kFirst,
      kSecond,
    ]);
  });

  test('真正重复的台词一遍都不少：隔得久的，以及快进时挨得很近的', () async {
    final List<GalHookedLine> lines = <GalHookedLine>[
      gdi(1, 1000, kFirst, kBody),
      gdi(2, 1010, kFirst, kOutline),
      // 玩家点了一下，游戏又说了同一句。
      gdi(3, 4000, kFirst, kBody),
      gdi(4, 4010, kFirst, kOutline),
      // 快进：第三遍紧跟在窗口之内，两个调用点各自又送来一份。
      gdi(5, 4100, kFirst, kBody),
      gdi(6, 4110, kFirst, kOutline),
      // 另一个调用点在窗口之外说的同一句，是新的一句。
      gdi(7, 9000, kFirst, kOutline),
    ];
    expect(
      await run(lines: lines, selectThreadId: kBody),
      List<String>.filled(4, kFirst),
    );
  });

  test('打字机逐段出字的两遍绘制：两个调用点先后次序颠倒也只成一行', () async {
    final List<GalHookedLine> lines = <GalHookedLine>[
      gdi(1, 1000, kFirst, kBody),
      gdi(2, 3000, kSecond.substring(0, 12), kOutline),
      gdi(3, 3010, kSecond.substring(0, 12), kBody),
      gdi(4, 3300, kSecond, kOutline),
      gdi(5, 3310, kSecond, kBody),
    ];
    expect(await run(lines: lines, selectThreadId: kBody), <String>[
      kFirst,
      kSecond,
    ]);
  });

  test('换线程后把它此前留在自己那条道里的历史行补回来（v13 分道的直接收益）', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _LaneEngine engine = _LaneEngine(lines: kLines);
    final GalHookSessionController controller = build(
      service: service,
      endpoints: endpoints,
      engine: engine,
    );
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 22, pid: 556, title: 'lane game'),
    );
    // 先什么都不选：这几行在 v12 会被 native 直接丢掉，v13 则进了各自的道。
    for (int i = 0; i < 40; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(service.entries, isEmpty, reason: '未选定线程时不该有任何行进工作台');

    // 用户这时才挑中那条线程——漏掉的台词必须回得来，而不是要求他重打一遍剧情。
    await controller.selectTextThread(5);
    final List<String> texts = service.entries
        .map((TexthookerLineEntry e) => e.text)
        .toList();
    expect(texts, contains('選定スレッドの台詞'));
    expect(texts, contains('同じフックの別呼び出し点'));
    expect(
      texts,
      isNot(contains('メニュー用スレッドの文字')),
      reason: '回捞只捞选定线程那条道，不是把所有道倒进来',
    );
    await controller.close();
    endpoints.dispose();
  });

  test('TYPEMOON 历史回捞也只恢复精确线程，不倒入同 face 控制栏', () async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _LaneEngine engine = _LaneEngine(lines: kTypeMoonLines);
    final GalHookSessionController controller = build(
      service: service,
      endpoints: endpoints,
      engine: engine,
    );
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 24, pid: 558, title: 'typemoon game'),
    );
    for (int i = 0; i < 40; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(service.entries, isEmpty);

    await controller.selectTextThread(5);
    final List<String> texts = service.entries
        .map((TexthookerLineEntry e) => e.text)
        .toList();
    expect(texts, contains('劇情の台詞'));
    expect(
      texts,
      isNot(contains('前のシーン、選択肢までジャンプします')),
      reason: '历史恢复必须沿用实时消费的 exact-context 判据',
    );
    await controller.close();
    endpoints.dispose();
  });

  test('face 为 0（GDI/Unity 等写者不提供）时退回精确匹配，不误放别的线程', () async {
    const List<GalHookedLine> lines = <GalHookedLine>[
      GalHookedLine(
        seq: 1,
        timestampMs: 1000,
        text: '選定スレッド',
        threadId: 5,
        hookName: 'TextRender',
      ),
      GalHookedLine(
        seq: 2,
        timestampMs: 1100,
        text: '別スレッド',
        threadId: 88,
        hookName: 'TextRender',
      ),
    ];
    final List<String> texts = await run(lines: lines, selectThreadId: 5);
    expect(texts, contains('選定スレッド'));
    expect(texts, isNot(contains('別スレッド')), reason: 'face 都是 0，不能因此互相放行');
  });

  // ── 发布期过滤器（BUG-1470）───────────────────────────────────────────────
  //
  // 上面所有用例断言的都是 `service.entries`，只穿过**采集期**过滤器
  // (_acceptsLineFromSelectedThread)。真正喂给工作台正文和游戏窗浮窗的是
  // `workbenchLines` / `selectedSessionLines`，它们还要再过一道**发布期**过滤器。
  // 两道判据值域不同（采集期看 (threadId, faceId)，发布期看字符串 textThreadKey），
  // 发布期一旦只做 key 全等，同 hook 面的兄弟行就会「过了采集、被发布全丢」——
  // 现场表现正是「线程预览里有字，选进去正文空白」。
  //
  // 这些用例必须同时断言两个 getter：工作台与浮窗共用同一份集合，漏一个就是
  // 「工作台有字浮窗没字」的半盲态。
  const List<GalHookedLine> kLinesWithDiscovery = <GalHookedLine>[
    GalHookedLine(
      seq: 1,
      timestampMs: 900,
      text: '',
      threadId: 5,
      faceId: kFace,
      eventKind: GalTextEventKind.threadDiscovered,
      hookName: 'EmbedKrkrZ',
    ),
    ...kLines,
  ];

  Future<({List<String> workbench, List<String> overlay})> runPublished({
    required List<GalHookedLine> lines,
    required int selectThreadId,
    required String selectThreadKey,
  }) async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _LaneEngine engine = _LaneEngine(lines: lines);
    final GalHookSessionController controller = build(
      service: service,
      endpoints: endpoints,
      engine: engine,
    );
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 23, pid: 557, title: 'lane game'),
    );
    // 先让 threadDiscovered 事件把线程注册进目录——真机上用户能在弹窗里看到并挑中
    // 某条线程，前提就是它已经被注册。没有这一步 selectedTextThreadKey 恒为 null。
    for (int i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await controller.selectTextThread(
      selectThreadId,
      threadKey: selectThreadKey,
    );
    for (int i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final List<String> workbench = controller.workbenchLines
        .map((TexthookerLineEntry e) => e.text)
        .toList();
    final List<String> overlay = controller.selectedSessionLines
        .map((TexthookerLineEntry e) => e.text)
        .toList();
    await controller.close();
    endpoints.dispose();
    return (workbench: workbench, overlay: overlay);
  }

  test('发布期：选定线程自己的行进工作台，也进游戏窗浮窗', () async {
    final result = await runPublished(
      lines: kLinesWithDiscovery,
      selectThreadId: 5,
      selectThreadKey: 'hook:5',
    );
    expect(result.workbench, contains('選定スレッドの台詞'));
    expect(result.overlay, contains('選定スレッドの台詞'));
  });

  test('发布期：同 hook 面的兄弟线程照样发布（ctx 一变 threadId 就变，key 也跟着变）', () async {
    final result = await runPublished(
      lines: kLinesWithDiscovery,
      selectThreadId: 5,
      selectThreadKey: 'hook:5',
    );
    expect(
      result.workbench,
      contains('同じフックの別呼び出し点'),
      reason:
          '发布期只做 key 全等的话，这一句连同它之后整段台词都会被丢在发布期——'
          '采集期放行了、正文却空白，正是「预览有字选进去没文字」的现场',
    );
    expect(
      result.overlay,
      contains('同じフックの別呼び出し点'),
      reason: '工作台与游戏窗浮窗必须消费同一份集合，不允许一边有字一边空白',
    );
  });

  test('发布期：别的 hook 面不因认领机制被放进来', () async {
    final result = await runPublished(
      lines: kLinesWithDiscovery,
      selectThreadId: 5,
      selectThreadKey: 'hook:5',
    );
    expect(result.workbench, isNot(contains('メニュー用スレッドの文字')));
    expect(result.overlay, isNot(contains('メニュー用スレッドの文字')));
  });

  // ── 规则过滤页预览样本 = 字幕的真实输入（BUG-4029）──────────────────────────
  //
  // 预览旧样本是选定线程 native 预览槽里的最近一次 Output。字幕吃的却是消费期放行的
  // 全部行（含同 hook 面的兄弟线程）再经渐进折叠——两条路径同一管线、不同输入，于是
  // 「规则页结果正常、字幕丢句首「 / 先重复上一句再出新句」。这里钉死：样本过管线后
  // 必须逐字等于字幕当前行。
  Future<
    ({
      String subtitle,
      String? processInput,
      String? selectedPreview,
      GalTextProcessPipeline pipeline,
    })
  >
  runSample(List<GalHookedLine> lines) async {
    final TexthookerService service = TexthookerService.test();
    final ChangeNotifier endpoints = ChangeNotifier();
    final _LaneEngine engine = _LaneEngine(lines: lines);
    final GalHookSessionController controller = build(
      service: service,
      endpoints: endpoints,
      engine: engine,
    );
    await controller.startAttachedCapture(
      const ExternalWindowInfo(hwnd: 25, pid: 559, title: 'quote game'),
    );
    for (int i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await controller.selectTextThread(5, threadKey: lines.first.textThreadKey);
    for (int i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final String subtitle = controller.selectedSessionLines.last.text;
    final String? processInput = controller.selectedLineProcessInput;
    String? selectedPreview;
    for (final TexthookerTextThread thread in controller.textThreads) {
      if (thread.nativeThreadId == 5) selectedPreview = thread.previewText;
    }
    final GalTextProcessPipeline pipeline = controller.textProcessPipeline;
    await controller.close();
    endpoints.dispose();
    return (
      subtitle: subtitle,
      processInput: processInput,
      selectedPreview: selectedPreview,
      pipeline: pipeline,
    );
  }

  const String kQuoted = '「それこそ純朴そうな小娘の面倒を見てやったりもしたのに」';
  const String kNext = '「アンタだってその１人なんだよ。わかってんのかい？」';

  test('同 hook 面兄弟线程送来缺句首「的一行：预览样本取字幕的那份输入', () async {
    final result = await runSample(const <GalHookedLine>[
      GalHookedLine(
        seq: 1,
        timestampMs: 1000,
        text: kQuoted,
        threadId: 5,
        faceId: kFace,
        hookName: 'EmbedKrkrZ',
      ),
      GalHookedLine(
        seq: 2,
        timestampMs: 1010,
        text: 'それこそ純朴そうな小娘の面倒を見てやったりもしたのに」',
        threadId: 6,
        faceId: kFace,
        hookName: 'EmbedKrkrZ',
      ),
    ]);
    // 症状一：字幕丢了句首「，而选定线程的预览槽仍是带「的那句。
    expect(result.subtitle, isNot(startsWith('「')));
    expect(result.selectedPreview, kQuoted);
    expect(
      result.pipeline.apply(result.selectedPreview!),
      isNot(result.subtitle),
      reason: '旧样本（预览槽）与字幕不是同一输入——这正是「规则页正常、字幕不对」',
    );
    expect(result.processInput, isNotNull);
    expect(result.pipeline.apply(result.processInput!), result.subtitle);
  });

  test('累积快照被渐进折叠留在字幕上：预览样本取那份更长的旧快照', () async {
    const String accumulated =
        'れこそ純朴そうな小娘の面倒を見てやったりもしたのに」'
        '$kQuoted$kQuoted$kNext';
    final result = await runSample(const <GalHookedLine>[
      GalHookedLine(
        seq: 1,
        timestampMs: 1000,
        text: accumulated,
        threadId: 5,
        faceId: kFace,
        hookName: 'EmbedKrkrZ',
      ),
      GalHookedLine(
        seq: 2,
        timestampMs: 1010,
        text: kNext,
        threadId: 5,
        faceId: kFace,
        hookName: 'EmbedKrkrZ',
      ),
    ]);
    // 症状二：新句是旧快照的后缀，被折叠进去，字幕先重复上一句再出新句。
    expect(result.subtitle, accumulated);
    expect(result.selectedPreview, kNext);
    expect(result.pipeline.apply(result.selectedPreview!), isNot(accumulated));
    expect(result.processInput, accumulated);
    expect(result.pipeline.apply(result.processInput!), result.subtitle);
  });
}

/// 只回一批固定文本行的桩引擎：本测试只关心「哪些行会被消费」。
class _LaneEngine extends EngineHookGalAudioSource {
  _LaneEngine({required this.lines})
    : super(targetPid: 0, launchExe: null, injectorPath: 'fake.exe');

  final List<GalHookedLine> lines;
  int _pollCalls = 0;

  @override
  int? get gamePid => 4242;

  @override
  Future<PcmFormat?> start() async => const PcmFormat(
    sampleRate: 44100,
    channels: 1,
    bitsPerSample: 16,
    isFloat: false,
  );

  @override
  Future<void> stop() async {}

  @override
  Future<bool> refreshReadiness() async => true;

  @override
  bool get textHookReady => true;

  @override
  Future<GalTextPoll?> pollText(int sinceSeq) async {
    // 真实 native 的语义：游标之后的新行按序交付；游标传 0 时把**各道里仍留着的**行
    // 全给出来（分道保留历史，正是换线程后能回捞的原因）。
    if (sinceSeq == 0) {
      return GalTextPoll(count: lines.length, lines: lines);
    }
    _pollCalls++;
    return GalTextPoll(
      count: lines.length,
      lines: _pollCalls == 1 ? lines : const <GalHookedLine>[],
    );
  }

  @override
  Future<bool> selectTextThread(int? threadId) async => true;

  @override
  Future<GalAudioSlice?> grabRecent(int backMs) async => null;
}
