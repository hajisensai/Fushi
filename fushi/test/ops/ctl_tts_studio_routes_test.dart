import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotate_tasks.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_annotator.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_changes.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_passes.dart'
    show TtsCastReply, runTtsCastPasses;
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_unvoiced.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart'
    show TtsVoiceScope;
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_actions.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/ctl_tts_studio_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi/src/ops/tts_cast_submission.dart' show kTtsCastLineFields;
import 'package:fushi_audio/fushi_audio.dart'
    show AudioCue, Audiobook, SubtitleRematchCodec;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart'
    show EpubBookRow, FushiDatabase, StoredPath, TagHostKind;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatars.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/book_reactions.dart';
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_avatar.dart';
import 'package:fushi_engine/tts/cast/cast_line_kind.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/providers/custom_http_tts_provider.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../helpers/real_until.dart';
import '../helpers/setting_map_leak.dart';

/// 有声书制作台（小说）的操作：`tts.studio.*`（声明 [TtsStudioOps]，实现
/// `ctl_tts_studio_routes.dart`，判据与发起入口和制作台页面共用
/// `tts_studio_actions.dart`）。

class _UnusedRef implements WidgetRef {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不应访问 ref');
}

class _Descriptor extends TtsProviderDescriptor {
  const _Descriptor({required this.online});

  final bool online;

  @override
  String get id => online ? 'cloud' : 'local';

  @override
  TtsCapabilities get capabilities => TtsCapabilities(
    timing: TtsTimingGranularity.sentence,
    online: online,
    needsCredential: online,
  );

  @override
  List<TtsParamSpec> get params => const <TtsParamSpec>[];

  @override
  TtsProvider create(TtsVoicePreset preset, TtsHost host) =>
      throw UnimplementedError();
}

/// 跑起来就挂着，直到被取消。
class _HangingRunner implements TtsRenderRunner {
  int runs = 0;

  @override
  Future<({bool verified, List<TtsRenderFlag> flags})> run(
    TtsRenderJob job, {
    required TtsRenderProgress onProgress,
    required TtsRenderCancelToken cancel,
  }) {
    runs++;
    final Completer<({bool verified, List<TtsRenderFlag> flags})> done =
        Completer<({bool verified, List<TtsRenderFlag> flags})>();
    cancel.onCancel(() {
      if (!done.isCompleted) done.completeError(const TtsRenderCancelled());
    });
    return done.future;
  }
}

const TtsVoicePreset _local = TtsVoicePreset(
  id: 'local',
  providerId: 'local',
  name: 'Local',
);
const TtsVoicePreset _cloud = TtsVoicePreset(
  id: 'cloud',
  providerId: 'cloud',
  name: 'Cloud',
);
const TtsVoicePreset _broken = TtsVoicePreset(
  id: 'broken',
  providerId: 'cloud',
  name: 'Broken',
);

/// 自定义 HTTP 选了内置的在线服务模板 / 自己填地址（自建）。
const TtsVoicePreset _template = TtsVoicePreset(
  id: 'template',
  providerId: CustomHttpTtsDescriptor.providerId,
  name: 'Template',
  params: <String, String>{CustomHttpTtsDescriptor.templateKey: 'xiaomi_mimo'},
);
const TtsVoicePreset _selfHosted = TtsVoicePreset(
  id: 'self',
  providerId: CustomHttpTtsDescriptor.providerId,
  name: 'Self-hosted',
  params: <String, String>{
    CustomHttpTtsDescriptor.endpointKey: 'http://192.168.1.2:9880/tts',
  },
);

TtsVoiceCheck _check(TtsVoicePreset preset) => TtsVoiceCheck(
  preset: preset,
  descriptor: preset.providerId == CustomHttpTtsDescriptor.providerId
      ? const CustomHttpTtsDescriptor()
      : _Descriptor(online: preset.providerId == 'cloud'),
  problems: preset.id == 'broken' ? const <String>['apiKey'] : const <String>[],
);

EpubBookRow _row(String bookKey, String format) => EpubBookRow(
  bookKey: bookKey,
  uid: 'u-$bookKey',
  title: 'Stored $bookKey',
  author: null,
  coverPath: null,
  epubPath: '/x.epub',
  extractDir: StoredPath.external('/x'),
  chapterCount: 3,
  chaptersJson: '[]',
  tocJson: null,
  importedAt: 1,
  completedStampAt: 0,
  format: format,
);

EpubChapter _chapter(int i) => EpubChapter(
  id: 'c$i',
  href: 'c$i.xhtml',
  mediaType: 'application/xhtml+xml',
  html: '<p>$i</p>',
);

TtsPlanSentence _s(int section, int matchStart, String text) => TtsPlanSentence(
  section: section,
  href: 'c$section.xhtml',
  text: text,
  spokenText: text,
  matchStart: matchStart,
  matchEnd: matchStart + text.length,
  studyStart: matchStart,
  studyEnd: matchStart + text.length,
);

/// 三章的书：第 0 章没有正文（封面），第 1 章两句（目录有章名），第 2 章一句。
TtsStudioBook _book(String bookKey, [List<TtsPlanSentence>? sentences]) {
  final EpubBook book = EpubBook(
    title: 'Epub Title',
    chapters: <EpubChapter>[_chapter(0), _chapter(1), _chapter(2)],
    toc: <EpubTocItem>[EpubTocItem(label: 'First', href: 'c1.xhtml')],
  );
  final TtsBookPlan plan = TtsBookPlan(
    sentences ??
        <TtsPlanSentence>[_s(1, 0, 'いち'), _s(1, 10, 'にい'), _s(2, 0, 'さんよん')],
  );
  return TtsStudioBook(
    row: _row(bookKey, 'epub'),
    book: book,
    plan: plan,
    chapters: ttsStudioChapters(book, plan),
  );
}

Future<Object?> _call(
  List<CtlRoute> routes,
  String method,
  String path, {
  Map<String, Object?> body = const <String, Object?>{},
  Map<String, String> query = const <String, String>{},
  bool fromModel = false,
}) {
  for (final CtlRoute route in routes) {
    if (route.method != method) continue;
    final Map<String, String>? params = route.match(path);
    if (params == null) continue;
    return route.invoke(
      CtlCall(
        method: method,
        path: path,
        params: params,
        body: body,
        query: query,
        fromModel: fromModel,
      ),
    );
  }
  throw StateError('没有路由 $method $path');
}

Matcher _failure(int status, [String? code]) => throwsA(
  isA<CtlFailure>()
      .having((CtlFailure f) => f.status, 'status', status)
      .having((CtlFailure f) => f.code, 'code', code ?? anything),
);

String _path(String bookKey, [String tail = '']) =>
    '${TtsStudioOps.book.replaceFirst(':key', Uri.encodeComponent('book:$bookKey'))}$tail';

/// 渲染队列在另一条异步链上推进：只看状态，不按轮数封顶（real_async_wait_ratchet）。
Future<void> _until(bool Function() done) =>
    untilReal(done, what: '渲染队列推进到预期状态');

/// 制作出来的有声书，已有 [sections] 这几章的成品（按清单认章，与制作台同一判据）。
TtsExistingAudiobook _generated(List<int> sections) {
  final List<TtsStoredChapter> stored = <TtsStoredChapter>[
    for (final int s in sections)
      TtsStoredChapter(
        audioPath: p.join('persist', '${ttsChapterFileStem(s)}.m4a'),
        manifestPath: p.join('persist', '${ttsChapterFileStem(s)}.json'),
        manifest: TtsChapterManifest(
          section: s,
          keys: const <String>[],
          durationsMs: const <int>[],
          pausePreset: TtsPausePreset.standard.name,
          loudnorm: false,
        ),
      ),
  ];
  final TtsExistingAudiobook existing = classifyTtsExistingAudiobook(
    audiobook: Audiobook()
      ..bookKey = 'b1'
      ..audioPaths = <String>[
        for (final TtsStoredChapter c in stored) c.audioPath,
      ],
    stored: stored,
  );
  expect(existing.isGenerated, isTrue);
  return existing;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late TtsRenderQueue queue;
  late _HangingRunner runner;
  late List<FushiOp> ops;
  late List<CtlRoute> routes;
  late bool booksOn;
  late TtsExistingAudiobook existing;
  late String? active;
  late TtsCast cast;
  late CastVoicingLedger ledger;
  late TtsCastStore castStore;
  late SeriesCastStore seriesStore;
  late TtsCastAnnotateTasks tasks;
  late Future<void> Function(TtsCastAnnotateTask task) annotator;
  late String? annotateBlocker;
  late List<TtsVoicePreset> presets;
  late bool aiAssigned;

  /// 换掉书的正文（null = 默认那三句）。
  late List<TtsPlanSentence>? sentences;

  /// 非空 = 选角表从磁盘读，书属于这个系列（空串 = 不属于任何系列）。
  late String? series;

  /// 书架上当作没有的书（没有 / 上锁）。
  late Set<String> hiddenBooks;
  late CtlLockedWorks locks;

  /// 有声书的字幕。
  late List<AudioCue> cues;

  /// 一张 [width]×[height] 的图，返回绝对路径。
  String picture(String name, int width, int height) {
    final File file = File(p.join(tmp.path, name));
    if (!file.existsSync()) {
      file.writeAsBytesSync(
        img.encodePng(img.Image(width: width, height: height)),
      );
    }
    return file.path;
  }

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    tmp = Directory.systemTemp.createTempSync('tts_studio_ops');
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
    sentences = null;
    runner = _HangingRunner();
    queue = TtsRenderQueue(
      store: File(p.join(tmp.path, 'jobs.json')),
      workRoot: Directory(p.join(tmp.path, 'work')),
      runner: runner,
    );
    booksOn = true;
    presets = const <TtsVoicePreset>[_local, _cloud, _broken];
    existing = const TtsExistingAudiobook.none();
    active = 'local';
    cast = TtsCast();
    ledger = CastVoicingLedger();
    castStore = TtsCastStore(Directory(p.join(tmp.path, 'cast')));
    seriesStore = SeriesCastStore(Directory(p.join(tmp.path, 'series')));
    annotator = (TtsCastAnnotateTask _) async {};
    annotateBlocker = null;
    aiAssigned = true;
    series = null;
    hiddenBooks = <String>{};
    locks = CtlLockedWorks.none;
    cues = <AudioCue>[];
    tasks = TtsCastAnnotateTasks(
      runner: (TtsCastAnnotateTask task) => annotator(task),
      blocker: (String _) => annotateBlocker,
    );
    final TtsStudioOpsDeps deps = TtsStudioOpsDeps(
      gates: OpGates.fake(
        moduleOn: (ModuleId m) => m != ModuleId.books || booksOn,
      ),
      queue: () => queue,
      bookRow: (String bookKey) async => switch (bookKey) {
        _ when hiddenBooks.contains(bookKey) => null,
        'b1' || 'b2' || 'gone' => _row(bookKey, 'epub'),
        'm1' => _row(bookKey, 'manga'),
        _ => null,
      },
      loadBook: (String bookKey) async =>
          bookKey == 'gone' ? null : _book(bookKey, sentences),
      existingAudiobook: (String _) async => existing,
      presets: () => presets,
      voiceCheck: _check,
      activePresetId: () => active,
      castBundle: (String bookKey) async {
        final String? key = series;
        if (key == null) return (cast: cast, series: null);
        final TtsCast stored = await castStore.load(bookKey);
        final SeriesCastProfile? profile = key.isEmpty
            ? null
            : await seriesStore.load(key);
        stored.series = profile?.voices;
        return (cast: stored, series: profile);
      },
      voicing: (String _) async => ledger,
      verifySupported: () => true,
      castStore: () => castStore,
      seriesStore: () => seriesStore,
      annotateTasks: () => tasks,
      aiAssigned: () => aiAssigned,
      avatarDir: () => Directory(p.join(tmp.path, 'avatars')),
      volumes: (String bookKey, SeriesCastProfile? profile) async =>
          <TtsCastVolume>[
            (bookKey: 'b1', title: 'One'),
            if (profile != null) (bookKey: 'b2', title: 'Two'),
          ],
      illustrations: (String bookKey) async => <TtsCastBookImage>[
        (
          path: picture('$bookKey.png', 40, 60),
          section: 2,
          width: 40,
          height: 60,
        ),
      ],
      lockedWorks: () async => locks,
      cues: (String _) async => cues,
    );
    ops = buildTtsStudioOpsFor(
      OpDescribeKit(OpContext(ref: _UnusedRef())),
      deps,
    );
    routes = <CtlRoute>[for (final FushiOp op in ops) op.route];
  });

  tearDown(() async {
    await queue.close();
    PrivateFingerprint.debugForget();
    SettingMap.debugOverride = null;
    enginePaths = const UninstalledEnginePaths();
    tmp.deleteSync(recursive: true);
  });

  FushiOp opOf(OpSpec spec) =>
      ops.singleWhere((FushiOp op) => identical(op.decl, spec));

  Future<Map<Object?, Object?>> render(
    String bookKey, [
    Map<String, Object?> body = const <String, Object?>{},
  ]) async =>
      await _call(
            routes,
            'POST',
            _path(bookKey, '/render'),
            body: <String, Object?>{...body, 'confirm': true},
          )
          as Map<Object?, Object?>;

  test('声明里的枚举与档位与引擎一致', () {
    expect(TtsStudioOps.pausePresets, <String>[
      for (final TtsPausePreset v in TtsPausePreset.values) v.name,
    ]);
    expect(TtsStudioOps.rateLimitActions, <String>[
      for (final TtsRateLimitAction v in TtsRateLimitAction.values) v.name,
    ]);
    expect(
      TtsStudioOps.onlineConcurrencyChoices,
      kTtsRenderOnlineConcurrencyChoices,
    );
    expect(TtsStudioOps.maxSentenceGapMs, kTtsRenderMaxSentenceGapMs);
    expect(TtsStudioOps.moods, <String>[
      for (final BookMood m in BookMood.values) m.name,
    ]);
  });

  test('自定义 HTTP 选了在线服务模板：voices 报在线、进 onlineVoices；自己填地址的不算', () async {
    presets = const <TtsVoicePreset>[_template, _selfHosted];
    final Map<Object?, Object?> r =
        await _call(routes, 'GET', '${TtsStudioOps.root}/voices')
            as Map<Object?, Object?>;
    final List<Object?> voices = r['voices']! as List<Object?>;
    expect(voices[0], containsPair('online', true));
    expect(voices[1], containsPair('online', false));

    Future<Object?> onlineVoices(String voice) async {
      active = voice;
      final Map<Object?, Object?> overview =
          await _call(routes, 'GET', _path('b1')) as Map<Object?, Object?>;
      return overview['onlineVoices'];
    }

    expect(await onlineVoices('template'), <String>['template']);
    expect(await onlineVoices('self'), isEmpty);
  });

  test('voices：在线 / 可用 / 缺什么', () async {
    final Map<Object?, Object?> r =
        await _call(routes, 'GET', '${TtsStudioOps.root}/voices')
            as Map<Object?, Object?>;
    final List<Object?> voices = r['voices']! as List<Object?>;
    expect(voices, hasLength(3));
    expect(voices[0], containsPair('online', false));
    expect(voices[1], containsPair('online', true));
    expect(voices[2], containsPair('usable', false));
    expect(voices[2], containsPair('problem', 'voice_incomplete'));
    expect(voices[2], containsPair('missing', <String>['apiKey']));
    expect(r['active'], 'local');
  });

  test('book：章节（目录章名优先，空章不列）、默认声音、在线声音、已有有声书', () async {
    cast.voices['Alice'] = 'cloud';
    existing = const TtsExistingAudiobook.imported();
    ledger.recordFailure(
      lineId: '1:0',
      text: 'いち',
      voice: 'local',
      code: 'network',
    );
    final Map<Object?, Object?> r =
        await _call(routes, 'GET', _path('b1')) as Map<Object?, Object?>;
    expect(r['key'], 'book:b1');
    expect(r['title'], 'Stored b1');
    expect(r['hasAudiobook'], isTrue);
    expect(r['audiobook'], 'imported');
    expect(r['defaultSections'], <int>[1, 2]);
    expect(r['chapters'], <Map<String, Object?>>[
      <String, Object?>{
        'section': 1,
        'label': 'First',
        'sentences': 2,
        'chars': 4,
        'hasAudio': false,
      },
      <String, Object?>{
        'section': 2,
        'label': t.auto_chapter(n: 2),
        'sentences': 1,
        'chars': 4,
        'hasAudio': false,
      },
    ]);
    expect(r['sentences'], 3);
    expect(r['defaults'], containsPair('voice', 'local'));
    expect(r['defaults'], containsPair('pause', 'standard'));
    expect(r['onlineVoices'], <String>['cloud']);
    expect(r['unvoiced'], 1);
    expect(r['job'], isNull);
  });

  test('条目键：格式不对 400、没有 404、不是 EPUB 422、解包文件不在 422', () async {
    await expectLater(
      () => _call(routes, 'GET', TtsStudioOps.book.replaceFirst(':key', 'x')),
      _failure(400),
    );
    await expectLater(() => _call(routes, 'GET', _path('none')), _failure(404));
    await expectLater(() => _call(routes, 'GET', _path('m1')), _failure(422));
    await expectLater(() => _call(routes, 'GET', _path('gone')), _failure(422));
  });

  test('render：没表态 400；全选记成全书；默认声音 = 当前朗读声音；任务 id 认得出这一次', () async {
    await expectLater(
      () => _call(routes, 'POST', _path('b1', '/render')),
      _failure(400, 'confirm_required'),
    );
    expect(queue.jobs, isEmpty);

    existing = const TtsExistingAudiobook.imported();
    final Map<Object?, Object?> r = await render('b1');
    final TtsRenderJob job = queue.latestFor('b1')!;
    expect(job.sections, isEmpty);
    expect(job.presetId, 'local');
    expect(job.verify, isTrue);
    expect(job.title, 'Stored b1');
    expect(r['taskId'], 'book:b1@${job.id}');
    expect(r['replacesAudiobook'], isTrue);
    expect(r['keptSections'], isEmpty);
    // 屏障：渲染器已接手这个任务（runs == 1），随后查的是「在跑」时的任务状态。
    await _until(() => runner.runs == 1);

    final OpTaskStatus running = await opOf(TtsStudioOps.render).taskStatus!(
      'book:b1@${job.id}',
    );
    expect(running.terminal, isFalse);

    // 同一本书已有在跑的任务：拒绝，不静默返回旧任务。
    await expectLater(() => render('b1'), _failure(409, 'busy'));
  });

  test('制作出来的有声书按章合并：book 列出各章有无音频与默认章；render 不给章 = 还没有音频的章，其余章保留', () async {
    existing = _generated(<int>[1]);
    final Map<Object?, Object?> book =
        await _call(routes, 'GET', _path('b1')) as Map<Object?, Object?>;
    expect(book['audiobook'], 'generated');
    expect(book['defaultSections'], <int>[2]);
    expect(
      (book['chapters']! as List<Object?>).map(
        (Object? c) => (c! as Map<Object?, Object?>)['hasAudio'],
      ),
      <bool>[true, false],
    );

    final Map<Object?, Object?> r = await render('b1');
    expect(queue.latestFor('b1')!.sections, <int>[2]);
    expect(r['replacesAudiobook'], isFalse);
    expect(r['keptSections'], <int>[1]);
  });

  test('render：只做选中的章；校验与「开始」同一套', () async {
    await expectLater(
      () => render('b1', <String, Object?>{
        'sections': <String>['9'],
      }),
      _failure(400, 'unknown_chapters'),
    );
    await expectLater(
      () => render('b1', <String, Object?>{
        'sections': <String>['x'],
      }),
      _failure(400),
    );
    await expectLater(
      () => render('b1', <String, Object?>{'voice': 'nope'}),
      _failure(400),
    );
    await expectLater(
      () => render('b1', <String, Object?>{'voice': 'broken'}),
      _failure(422, 'voice_incomplete'),
    );
    await expectLater(
      () => render('b1', <String, Object?>{'onlineConcurrency': 3}),
      _failure(400, 'bad_options'),
    );
    await expectLater(
      () => render('b1', <String, Object?>{'sentenceGapMs': 5000}),
      _failure(400, 'bad_options'),
    );
    await expectLater(
      () => render('b1', <String, Object?>{'pause': 'slow'}),
      _failure(400),
    );
    expect(queue.jobs, isEmpty);

    final Map<Object?, Object?> r = await render('b1', <String, Object?>{
      'sections': <Object?>[2],
      'voice': 'cloud',
      'verify': false,
      'pause': 'literary',
      'loudness': false,
      'onlineConcurrency': 2,
      'sentenceGapMs': 300,
      'onRateLimit': 'pause',
    });
    final TtsRenderJob job = queue.latestFor('b1')!;
    expect(job.sections, <int>[2]);
    expect(job.presetId, 'cloud');
    expect(job.verify, isFalse);
    expect(job.pausePreset, 'literary');
    expect(job.normalizeLoudness, isFalse);
    expect(job.onlineConcurrency, 2);
    expect(job.sentenceGapMs, 300);
    expect(job.rateLimitAction, TtsRateLimitAction.pause);
    expect(r['onlineVoices'], <String>['cloud']);
  });

  test('render：没给的选项沿用上一次任务（与制作台打开时同一规则）', () async {
    await render('b1', <String, Object?>{
      'voice': 'cloud',
      'pause': 'brisk',
      'loudness': false,
    });
    await _until(() => runner.runs == 1);
    await _call(routes, 'POST', _path('b1', '/render/cancel'));
    await _until(
      () => queue.latestFor('b1')!.status == TtsRenderJobStatus.cancelled,
    );
    await render('b1');
    final TtsRenderJob job = queue.latestFor('b1')!;
    expect(job.presetId, 'cloud');
    expect(job.pausePreset, 'brisk');
    expect(job.normalizeLoudness, isFalse);
  });

  test('cancel：撤销 = 重新排上；被新任务取代后撤销报 superseded', () async {
    await expectLater(
      () => _call(routes, 'POST', _path('b1', '/render/cancel')),
      _failure(404),
    );
    await render('b1');
    await _until(() => runner.runs == 1);
    final Map<Object?, Object?> cancelled =
        await _call(routes, 'POST', _path('b1', '/render/cancel'))
            as Map<Object?, Object?>;
    final String id = queue.latestFor('b1')!.id;
    await _until(
      () => queue.latestFor('b1')!.status == TtsRenderJobStatus.cancelled,
    );
    final OpTaskStatus ended = await opOf(TtsStudioOps.render).taskStatus!(
      'book:b1@$id',
    );
    expect(ended.terminal, isTrue);
    expect(ended.succeeded, isFalse);

    // 起了任务之后书才上锁：读数只剩状态。
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.insertEpubBook(_row('b1', 'epub').toCompanion(true));
    await db.setMediaLocked(TagHostKind.epub, 'b1', true);
    locks = await CtlLockedWorks.load(db);
    final OpTaskStatus shown = await opOf(TtsStudioOps.render).taskStatus!(
      'book:b1@$id',
    );
    expect(shown.summary, startsWith('render cancelled'));
    expect((shown.data! as Map<String, Object?>)['locked'], isTrue);
    expect((shown.data! as Map<String, Object?>)['voice'], isNull);
    locks = CtlLockedWorks.none;

    final OpUndo undo = opOf(TtsStudioOps.cancel).undo!;
    final Map<String, Object?> payload = <String, Object?>{
      'key': cancelled['key'],
      'id': id,
    };
    expect((await undo.revert(payload)).status, OpUndoStatus.done);
    // 屏障：撤销取消后渲染器重新接手了原任务（第 2 次 run），队列里最新的就是它。
    await _until(() => runner.runs == 2);
    expect(queue.latestFor('b1')!.id, id);

    // 再取消、再起一个新任务：旧任务被取代，撤销那次取消不能把新任务当成它。
    await _call(routes, 'POST', _path('b1', '/render/cancel'));
    await _until(
      () => queue.latestFor('b1')!.status == TtsRenderJobStatus.cancelled,
    );
    await render('b1');
    expect((await undo.revert(payload)).status, OpUndoStatus.superseded);
    final OpTaskStatus gone = await opOf(TtsStudioOps.render).taskStatus!(
      'book:b1@$id',
    );
    expect(gone.terminal, isTrue);
  });

  test('retry：只收失败 / 已取消的任务，从停下处接着做', () async {
    await expectLater(
      () => _call(routes, 'POST', _path('b1', '/render/retry')),
      _failure(404),
    );
    await render('b1');
    await _until(() => runner.runs == 1);
    await expectLater(
      () => _call(routes, 'POST', _path('b1', '/render/retry')),
      _failure(404),
    );
    await _call(routes, 'POST', _path('b1', '/render/cancel'));
    // 屏障：任务已停在「已取消」，retry 才收；随后读的是 retry 新排进队列的任务。
    await _until(
      () => queue.latestFor('b1')!.status == TtsRenderJobStatus.cancelled,
    );
    final Map<Object?, Object?> r =
        await _call(routes, 'POST', _path('b1', '/render/retry'))
            as Map<Object?, Object?>;
    final TtsRenderJob job = queue.latestFor('b1')!;
    expect(r['taskId'], 'book:b1@${job.id}');
    await _until(() => runner.runs == 2);
  });

  test('status / unvoiced：账本里计划已找不到的行不列；分页', () async {
    for (final String id in <String>['1:0', '1:10', '2:0', '9:0']) {
      ledger.recordFailure(lineId: id, text: id, voice: 'local', code: 'x');
    }
    cast.setLineOverrides(1, 10, voice: null, say: 'ニイ');
    final Map<Object?, Object?> s =
        await _call(routes, 'GET', _path('b1', '/status'))
            as Map<Object?, Object?>;
    expect(s['job'], isNull);
    expect(s['unvoiced'], 4);
    final Map<Object?, Object?> page1 =
        await _call(
              routes,
              'GET',
              _path('b1', '/unvoiced'),
              query: <String, String>{'limit': '2'},
            )
            as Map<Object?, Object?>;
    expect(page1['total'], 3);
    expect(
      <Object?>[
        for (final Object? l in page1['lines']! as List<Object?>)
          (l! as Map<Object?, Object?>)['lineId'],
      ],
      <String>['1:0', '1:10'],
    );
    expect((page1['lines']! as List<Object?>)[1], containsPair('text', 'ニイ'));
    expect(page1['nextOffset'], 2);
    final Map<Object?, Object?> page2 =
        await _call(
              routes,
              'GET',
              _path('b1', '/unvoiced'),
              query: <String, String>{'offset': '2'},
            )
            as Map<Object?, Object?>;
    expect(page2['lines'], hasLength(1));
    expect(page2['nextOffset'], isNull);
  });

  test('书架模块关着：全部拒绝，不排任务', () async {
    booksOn = false;
    await expectLater(
      () => _call(routes, 'GET', '${TtsStudioOps.root}/voices'),
      throwsA(isA<CtlFailure>()),
    );
    await expectLater(() => render('b1'), throwsA(isA<CtlFailure>()));
    expect(queue.jobs, isEmpty);
  });

  /// 过操作目录入口执行，带回撤销凭据。
  Future<({Map<Object?, Object?> result, Map<String, Object?> receipt})> edit(
    OpSpec spec,
    String method,
    String path,
    Map<String, Object?> body,
  ) async {
    final FushiOp op = opOf(spec);
    final OpArgs call = op.parse(
      CtlCall(
        method: method,
        path: path,
        params: op.route.match(path)!,
        body: body,
      ),
    );
    final Map<String, Object?> before =
        await op.undo!.capture?.call(call) ?? const <String, Object?>{};
    final Object? result = await op.route.invoke(call);
    // 与记进操作记录表一致：过一遍 JSON。
    return (
      result: result! as Map<Object?, Object?>,
      receipt:
          jsonDecode(jsonEncode(op.undo!.record(call, before, result).payload))
              as Map<String, Object?>,
    );
  }

  /// 第 1 章两句：一句 AI 标给 Alice、一句说话人不明；Alice 有别名。
  Future<void> seedCast() => castStore.update('b1', (TtsCast c) {
    c.roster['Alice'] = const TtsCastCharacter(
      name: 'Alice',
      aliases: <String>['アリス'],
      gender: 'female',
    );
    c.lines[ttsLineKey(1, 0)] = const TtsCastLine(
      speaker: 'Alice',
      source: TtsCastSource.llm,
      confidence: 0.9,
    );
    c.lines[ttsLineKey(1, 10)] = const TtsCastLine(
      speaker: kTtsUnknown,
      source: TtsCastSource.llm,
    );
    c.annotatedSections = <int>{...c.annotatedSections, 1};
  });

  Future<Map<Object?, Object?>> annotate([
    Map<String, Object?> body = const <String, Object?>{},
  ]) async =>
      await _call(
            routes,
            'POST',
            _path('b1', '/cast/annotate'),
            body: <String, Object?>{'consentUpload': true, ...body},
          )
          as Map<Object?, Object?>;

  /// 整本每一句现在的样子（行 id → 行）。
  Future<Map<String, Map<Object?, Object?>>> readLines() async {
    final Map<Object?, Object?> page =
        await _call(
              routes,
              'GET',
              _path('b1', '/cast/lines'),
              query: const <String, String>{'all': 'true'},
            )
            as Map<Object?, Object?>;
    return <String, Map<Object?, Object?>>{
      for (final Object? l in page['lines']! as List<Object?>)
        '${(l! as Map<Object?, Object?>)['lineId']}':
            l as Map<Object?, Object?>,
    };
  }

  /// 每句补上刚读到的指纹（没有的句子随便给一个）。
  Future<List<Map<String, Object?>>> withRevs(
    List<Map<String, Object?>> lines,
  ) async {
    final Map<String, Map<Object?, Object?>> now = await readLines();
    return <Map<String, Object?>>[
      for (final Map<String, Object?> l in lines)
        <String, Object?>{'rev': now[l['line']]?['rev'] ?? 'none', ...l},
    ];
  }

  List<Object?> lineIds(Map<Object?, Object?> page) => <Object?>[
    for (final Object? l in page['lines']! as List<Object?>)
      (l! as Map<Object?, Object?>)['lineId'],
  ];

  test('声明里的声音层与选角表一致', () {
    expect(TtsStudioOps.voiceScopes.toSet(), <String>{
      for (final TtsVoiceScope v in TtsVoiceScope.values) v.name,
    });
    expect(TtsStudioOps.narrator, 'narrator');
    expect(TtsStudioOps.unknown, 'unknown');
  });

  test('cast：角色、声音来自哪一层、标注过的章、不明句数', () async {
    series = 's1';
    await seedCast();
    await seriesStore.update('s1', (SeriesCastProfile s) {
      s.title = 'Series';
      s.voices.byCharacter['Alice'] = 'cloud';
    });
    final Map<Object?, Object?> r =
        await _call(routes, 'GET', _path('b1', '/cast'))
            as Map<Object?, Object?>;
    expect(r['series'], 'Series');
    expect(r['aiAssigned'], isTrue);
    expect(r['annotatedSections'], <int>[1]);
    expect(r['pendingSections'], <int>[2]);
    expect(r['unknown'], containsPair('lines', 1));
    expect(r['annotate'], isNull);
    final Map<Object?, Object?> alice =
        (r['characters']! as List<Object?>).single! as Map<Object?, Object?>;
    expect(alice, containsPair('name', 'Alice'));
    expect(alice, containsPair('lines', 1));
    expect(alice, containsPair('voice', 'cloud'));
    expect(alice, containsPair('voiceFrom', 'series'));
  });

  test('cast.lines：默认只列标注过的；按章 / 说话人（含别名）/ 复核筛；分页', () async {
    series = '';
    await seedCast();
    Future<Map<Object?, Object?>> lines([
      Map<String, String> query = const <String, String>{},
    ]) async =>
        await _call(routes, 'GET', _path('b1', '/cast/lines'), query: query)
            as Map<Object?, Object?>;
    expect(lineIds(await lines()), <String>['1:0', '1:10']);
    expect(lineIds(await lines(<String, String>{'all': 'true'})), <String>[
      '1:0',
      '1:10',
      '2:0',
    ]);
    expect(lineIds(await lines(<String, String>{'speaker': 'アリス'})), <String>[
      '1:0',
    ]);
    expect(lineIds(await lines(<String, String>{'review': 'true'})), <String>[
      '1:10',
    ]);
    expect((await lines(<String, String>{'section': '2'}))['total'], 0);
    final Map<Object?, Object?> page = await lines(<String, String>{
      'limit': '1',
    });
    expect(page['nextOffset'], 1);
    await expectLater(
      () => lines(<String, String>{'section': '9'}),
      _failure(400),
    );
    await expectLater(
      () => lines(<String, String>{'speaker': 'Nobody'}),
      _failure(404),
    );
  });

  test('annotate：没同意发送正文不跑；没指派提供商 / 章不存在 / 都标过 / 被占用各自拒绝', () async {
    series = '';
    int runs = 0;
    annotator = (TtsCastAnnotateTask _) async => runs++;
    await expectLater(
      () => annotate(<String, Object?>{'consentUpload': false}),
      _failure(400, 'consent_required'),
    );
    aiAssigned = false;
    await expectLater(annotate, _failure(422, 'no_ai_provider'));
    aiAssigned = true;
    await expectLater(
      () => annotate(<String, Object?>{
        'sections': <String>['9'],
      }),
      _failure(400, 'unknown_chapters'),
    );
    await seedCast();
    await expectLater(
      () => annotate(<String, Object?>{
        'sections': <String>['1'],
      }),
      _failure(422, 'already_annotated'),
    );
    annotateBlocker = kTtsCastPackageBusyCode;
    await expectLater(annotate, _failure(409, kTtsCastPackageBusyCode));
    expect(runs, 0);
    expect(tasks.taskFor('b1'), isNull);
  });

  test('annotate：只标没标过的章，可查可停；再起一次报 409；撤销在跑的 = 停下并退回', () async {
    series = '';
    await seedCast();
    annotator = (TtsCastAnnotateTask task) async {
      expect(task.request.sections, <int>{2});
      task.reportPhase('lines', 0, 1);
      // 与真实标注器同一顺序：存盘之后才报改动。
      List<TtsCastChange> changes = const <TtsCastChange>[];
      await castStore.update('b1', (TtsCast c) {
        changes = recordTtsCastChanges(c, (TtsCast c) {
          c.lines[ttsLineKey(2, 0)] = const TtsCastLine(
            speaker: 'Bob',
            source: TtsCastSource.llm,
          );
          c.annotatedSections = <int>{...c.annotatedSections, 2};
        });
      });
      task.reportChanges(changes);
      await task.cancelled;
      throw const TtsCastAnnotateFailure('cancelled');
    };
    final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) r =
        await edit(
          TtsStudioOps.annotate,
          'POST',
          _path('b1', '/cast/annotate'),
          <String, Object?>{'consentUpload': true},
        );
    expect(r.result['sections'], <int>[2]);
    final String id = r.result['taskId']! as String;
    await expectLater(annotate, _failure(409, kTtsCastEditingCode));
    // 屏障：标注器先存盘再报改动，报出来时选角表已经落库。
    await _until(() => tasks.taskFor('b1')!.changes.isNotEmpty);
    expect(
      (await opOf(TtsStudioOps.annotate).taskStatus!(id)).terminal,
      isFalse,
    );
    expect((await castStore.load('b1')).lines, contains('2:0'));

    // 'tts.studio.cast.annotate' 的条件撤销：第一次退回，用掉之后没有可退的。
    final OpUndo undo = opOf(TtsStudioOps.annotate).undo!;
    expect((await undo.revert(r.receipt)).status, OpUndoStatus.done);
    final TtsCast after = await castStore.load('b1');
    expect(after.lines, isNot(contains('2:0')));
    expect(after.annotatedSections, <int>{1});
    expect(after.lines['1:0']!.speaker, 'Alice');
    final OpTaskStatus ended = await opOf(TtsStudioOps.annotate).taskStatus!(
      id,
    );
    expect(ended.terminal, isTrue);
    expect(ended.succeeded, isFalse);
  });

  test('annotate 撤销：标过的句子之后被手改 / 任务被取代 → superseded，不覆盖', () async {
    series = '';
    annotator = (TtsCastAnnotateTask task) =>
        castStore.update('b1', (TtsCast c) {
          task.reportChanges(
            recordTtsCastChanges(
              c,
              (TtsCast c) => c.lines[ttsLineKey(1, 0)] = const TtsCastLine(
                speaker: 'Bob',
                source: TtsCastSource.llm,
              ),
            ),
          );
        });
    final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) r =
        await edit(
          TtsStudioOps.annotate,
          'POST',
          _path('b1', '/cast/annotate'),
          <String, Object?>{'consentUpload': true},
        );
    await tasks.taskFor('b1')!.finished;
    await castStore.update(
      'b1',
      (TtsCast c) => c.setUserSpeaker(1, 0, 'Carol'),
    );
    final OpUndo undo = opOf(TtsStudioOps.annotate).undo!;
    expect((await undo.revert(r.receipt)).status, OpUndoStatus.superseded);
    expect((await castStore.load('b1')).lines['1:0']!.speaker, 'Carol');

    await annotate();
    await tasks.taskFor('b1')!.finished;
    expect((await undo.revert(r.receipt)).status, OpUndoStatus.superseded);
  });

  test('annotate-cancel：停下在跑的；没有在跑 404', () async {
    series = '';
    await expectLater(
      () => _call(routes, 'POST', _path('b1', '/cast/annotate/cancel')),
      _failure(404),
    );
    annotator = (TtsCastAnnotateTask task) async {
      await task.cancelled;
      throw const TtsCastAnnotateFailure('cancelled');
    };
    await annotate();
    await _call(routes, 'POST', _path('b1', '/cast/annotate/cancel'));
    await tasks.taskFor('b1')!.finished;
    expect(tasks.taskFor('b1')!.status, TtsCastAnnotateStatus.cancelled);
  });

  // 'tts.studio.cast.voice.set'
  test('voice.set：默认写系列（别名也认）；撤销退回；之后又改过 → superseded', () async {
    series = 's1';
    await seedCast();
    await castStore.update('b1', (TtsCast c) => c.voices['Alice'] = 'local');
    final String path = _path(
      'b1',
      '/cast/voices/${Uri.encodeComponent('アリス')}',
    );
    Future<({Map<Object?, Object?> result, Map<String, Object?> receipt})> set(
      Map<String, Object?> body,
    ) => edit(TtsStudioOps.setVoice, 'PUT', path, body);

    final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) r =
        await set(<String, Object?>{'voice': 'cloud'});
    expect(r.result['scope'], 'series');
    expect(r.result['character'], <String, Object?>{
      'name': 'Alice',
      'voice': 'cloud',
      'voiceFrom': 'series',
    });
    expect((await seriesStore.load('s1')).voices.byCharacter, <String, String>{
      'Alice': 'cloud',
    });
    final OpUndo undo = opOf(TtsStudioOps.setVoice).undo!;
    expect((await undo.revert(r.receipt)).status, OpUndoStatus.done);
    expect((await seriesStore.load('s1')).voices.byCharacter, isEmpty);
    expect((await castStore.load('b1')).voices['Alice'], 'local');

    final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) again =
        await set(<String, Object?>{'voice': 'cloud'});
    await set(<String, Object?>{'voice': 'broken'});
    expect((await undo.revert(again.receipt)).status, OpUndoStatus.superseded);
    expect(
      (await seriesStore.load('s1')).voices.byCharacter['Alice'],
      'broken',
    );

    final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) book =
        await set(<String, Object?>{'voice': 'local', 'scope': 'book'});
    expect(book.result['character'], containsPair('voiceFrom', 'book'));
    // 空串 = 清掉。
    await set(<String, Object?>{'voice': '', 'scope': 'book'});
    expect((await castStore.load('b1')).voices, isNot(contains('Alice')));
  });

  test('voice.set：旁白；声音 / 角色不存在、没有系列却写系列、AI 正在改 → 拒绝', () async {
    series = '';
    await seedCast();
    Future<Object?> set(String name, Map<String, Object?> body) =>
        _call(routes, 'PUT', _path('b1', '/cast/voices/$name'), body: body);
    await set('narrator', <String, Object?>{'voice': 'cloud'});
    expect((await castStore.load('b1')).voices[kTtsNarrator], 'cloud');
    await expectLater(
      () => set('Alice', <String, Object?>{'voice': 'nope'}),
      _failure(400),
    );
    await expectLater(
      () => set('Nobody', <String, Object?>{'voice': 'cloud'}),
      _failure(404),
    );
    await expectLater(
      () =>
          set('Alice', <String, Object?>{'voice': 'cloud', 'scope': 'series'}),
      _failure(422),
    );
    await runTtsCastAiEdit('b1', () async {
      await expectLater(
        () => set('Alice', <String, Object?>{'voice': 'cloud'}),
        _failure(409, kTtsCastEditingCode),
      );
    });
    expect((await castStore.load('b1')).voices, isNot(contains('Alice')));
  });

  // 'tts.studio.cast.line.set'
  test('line.set：已有角色直接改；新角色要 newCharacter；撤销只退这一句', () async {
    series = '';
    await seedCast();
    final String path = _path(
      'b1',
      '/cast/lines/${Uri.encodeComponent('1:10')}',
    );
    await expectLater(
      () => _call(
        routes,
        'PUT',
        path,
        body: <String, Object?>{'speaker': 'Dave'},
      ),
      _failure(400),
    );
    await expectLater(
      () => _call(
        routes,
        'PUT',
        _path('b1', '/cast/lines/9%3A0'),
        body: <String, Object?>{'speaker': 'Alice'},
      ),
      _failure(404),
    );
    final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) r =
        await edit(TtsStudioOps.setLine, 'PUT', path, <String, Object?>{
          'speaker': 'アリス',
        });
    expect(r.result['line'], containsPair('speaker', 'Alice'));
    expect(r.result['line'], containsPair('source', 'user'));
    await castStore.update('b1', (TtsCast c) => c.setUserSpeaker(1, 0, 'Bob'));
    final OpUndo undo = opOf(TtsStudioOps.setLine).undo!;
    expect((await undo.revert(r.receipt)).status, OpUndoStatus.done);
    TtsCast stored = await castStore.load('b1');
    expect(stored.lines['1:10']!.speaker, kTtsUnknown);
    expect(stored.lines['1:0']!.speaker, 'Bob');

    final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) dave =
        await edit(TtsStudioOps.setLine, 'PUT', path, <String, Object?>{
          'speaker': 'Dave',
          'newCharacter': true,
        });
    await castStore.update('b1', (TtsCast c) => c.setUserSpeaker(1, 10, 'Bob'));
    expect((await undo.revert(dave.receipt)).status, OpUndoStatus.superseded);
    stored = await castStore.load('b1');
    expect(stored.lines['1:10']!.speaker, 'Bob');
  });

  // 'tts.studio.cast.cues' / 'tts.studio.cast.cues.set'
  test('没对上正文的字幕：列出、写回、读取后变了的退回、可撤销；改名跟着走', () async {
    series = '';
    await seedCast();
    AudioCue cue(int i, String text, {int? section, int file = 0}) => AudioCue()
      ..bookKey = 'b1'
      ..chapterHref = ''
      ..sentenceIndex = i
      ..text = text
      ..startMs = i * 1000
      ..endMs = i * 1000 + 900
      ..audioFileIndex = file
      ..textFragmentId = section == null
          ? ''
          : SubtitleRematchCodec.encodeHit(
              sectionIndex: section,
              normCharStart: 0,
              normCharEnd: 2,
            );
    cues = <AudioCue>[
      cue(2, '「おい」'),
      cue(0, '第一章'),
      cue(1, 'いち', section: 1),
      cue(0, 'おわり', file: 1),
    ];
    final String path = _path('b1', '/cast/cues');
    Future<List<Map<Object?, Object?>>> read([
      Map<String, String> query = const <String, String>{},
    ]) async {
      final Map<Object?, Object?> page =
          (await _call(routes, 'GET', path, query: query))!
              as Map<Object?, Object?>;
      expect(page['total'], (page['cues']! as List<Object?>).length);
      return (page['cues']! as List<Object?>).cast<Map<Object?, Object?>>();
    }

    List<Map<Object?, Object?>> rows = await read();
    expect(
      <Object?>[for (final Map<Object?, Object?> r in rows) r['cue']],
      <String>['0:0:0', '0:2000:2', '1:0:0'],
    );
    expect(
      <Object?>[for (final Map<Object?, Object?> r in rows) r['section']],
      <int?>[null, 1, 1],
    );
    expect(<Object?>[
      for (final Map<Object?, Object?> r in rows) r['speaker'],
    ], everyElement(isNull));
    expect(await read(<String, String>{'all': 'true'}), hasLength(4));
    expect(await read(<String, String>{'section': '1'}), hasLength(2));

    Map<String, Object?> item(int i, String? speaker) => <String, Object?>{
      'cue': rows[i]['cue'],
      'rev': rows[i]['rev'],
      'speaker': speaker,
    };
    final Map<String, Object?> before = (await castStore.load('b1')).toJson();
    await expectLater(
      () => _call(
        routes,
        'PUT',
        path,
        body: <String, Object?>{
          'cues': <Object?>[item(0, 'narrator'), item(1, 'Dave')],
        },
      ),
      _failure(400),
    );
    expect((await castStore.load('b1')).toJson(), before);

    final Map<String, Object?> batch = <String, Object?>{
      'cues': <Object?>[item(0, 'narrator'), item(1, 'Dave')],
      'newCharacters': <String>['Dave'],
    };
    ({Map<Object?, Object?> result, Map<String, Object?> receipt}) r =
        await edit(TtsStudioOps.setCueLines, 'PUT', path, batch);
    expect(r.result['set'], 2);
    expect(r.result['changed'], 2);
    rows = await read();
    expect(
      <Object?>[for (final Map<Object?, Object?> r in rows) r['speaker']],
      <String?>['narrator', 'Dave', null],
    );
    expect((await castStore.load('b1')).roster, contains('Dave'));

    // 拿旧 rev 再写：退回，不覆盖。
    r = await edit(TtsStudioOps.setCueLines, 'PUT', path, batch);
    expect(r.result['set'], 0);
    expect(
      <Object?>[
        for (final Object? x in r.result['rejected']! as List<Object?>)
          (x! as Map<Object?, Object?>)['reason'],
      ],
      <String>['changed_since_read', 'changed_since_read'],
    );

    // 清掉一条、撤销、撤销前角色改过名 → 不覆盖。
    r = await edit(TtsStudioOps.setCueLines, 'PUT', path, <String, Object?>{
      'cues': <Object?>[item(1, null)],
    });
    expect((await castStore.load('b1')).cueLines, hasLength(1));
    final OpUndo undo = opOf(TtsStudioOps.setCueLines).undo!;
    expect((await undo.revert(r.receipt)).status, OpUndoStatus.done);
    expect((await castStore.load('b1')).cueLines, hasLength(2));
    await castStore.update('b1', (TtsCast c) => c.renameSpeaker('Dave', 'Bob'));
    expect((await read())[1]['speaker'], 'Bob');

    // 重新匹配后对上了正文：该按正文那一句改。
    rows = await read();
    final Map<String, Object?> late = <String, Object?>{
      'cues': <Object?>[item(1, 'Alice')],
    };
    cues[0].textFragmentId = SubtitleRematchCodec.encodeHit(
      sectionIndex: 2,
      normCharStart: 0,
      normCharEnd: 4,
    );
    r = await edit(TtsStudioOps.setCueLines, 'PUT', path, late);
    expect(
      ((r.result['rejected']! as List<Object?>).single!
          as Map<Object?, Object?>)['reason'],
      'aligned',
    );
  });

  // 'tts.studio.cast.lines.set'
  test('lines.set：整批写回；有一条认不出就都不写；撤销整批退回，之后改过 → superseded', () async {
    series = '';
    await seedCast();
    final String path = _path('b1', '/cast/lines');
    Future<Map<String, Object?>> body(Map<String, String> lines) async =>
        <String, Object?>{
          'lines': await withRevs(<Map<String, Object?>>[
            for (final MapEntry<String, String> e in lines.entries)
              <String, Object?>{'line': e.key, 'speaker': e.value},
          ]),
        };
    final Map<String, Object?> before = (await castStore.load('b1')).toJson();
    await expectLater(
      () async => _call(
        routes,
        'PUT',
        path,
        body: await body(<String, String>{'1:10': 'Alice', '9:0': 'Alice'}),
      ),
      _failure(404),
    );
    await expectLater(
      () async => _call(
        routes,
        'PUT',
        path,
        body: await body(<String, String>{'1:10': 'Alice', '2:0': 'Dave'}),
      ),
      _failure(400),
    );
    expect((await castStore.load('b1')).toJson(), before);

    final Map<String, Object?> batch = <String, Object?>{
      ...await body(<String, String>{
        '1:0': 'narrator',
        '1:10': 'アリス',
        '2:0': 'Dave',
      }),
      'newCharacters': <String>['Dave'],
    };
    ({Map<Object?, Object?> result, Map<String, Object?> receipt}) r =
        await edit(TtsStudioOps.setLines, 'PUT', path, batch);
    expect(r.result['set'], 3);
    TtsCast stored = await castStore.load('b1');
    expect(stored.lines['1:0']!.speaker, kTtsNarrator);
    expect(stored.lines['1:10']!.speaker, 'Alice');
    expect(stored.lines['2:0']!.speaker, 'Dave');
    expect(stored.lines['2:0']!.source, TtsCastSource.user);

    final OpUndo undo = opOf(TtsStudioOps.setLines).undo!;
    expect((await undo.revert(r.receipt)).status, OpUndoStatus.done);
    expect((await castStore.load('b1')).toJson(), before);

    r = await edit(TtsStudioOps.setLines, 'PUT', path, batch);
    await castStore.update('b1', (TtsCast c) => c.setUserSpeaker(2, 0, 'Bob'));
    expect((await undo.revert(r.receipt)).status, OpUndoStatus.superseded);
    stored = await castStore.load('b1');
    expect(stored.lines['1:10']!.speaker, 'Alice');
  });

  test('lines.set 带 emotion：读得到、只改给了的句子、none / null 清掉、认不出整批不写、可撤销', () async {
    series = '';
    await seedCast();
    await castStore.update(
      'b1',
      (TtsCast c) => c.lines['1:0'] = const TtsCastLine(
        speaker: 'Alice',
        source: TtsCastSource.llm,
        emotion: CastEmotion.anger,
        intensity: 80,
        tone: 'low',
      ),
    );
    for (final CastEmotion e in CastEmotion.values) {
      expect(TtsStudioOps.assignments.description, contains(e.wire));
    }
    final String path = _path('b1', '/cast/lines');
    Future<Map<String, Object?>> body(List<Map<String, Object?>> lines) async =>
        <String, Object?>{'lines': await withRevs(lines)};
    Future<Map<String, Object?>> emotions() async {
      final Map<Object?, Object?> page =
          (await _call(
                routes,
                'GET',
                path,
                query: const <String, String>{'all': 'true'},
              ))!
              as Map<Object?, Object?>;
      return <String, Object?>{
        for (final Object? l in page['lines']! as List<Object?>)
          if ((l! as Map<Object?, Object?>)['emotion'] case final Object e)
            '${(l as Map<Object?, Object?>)['lineId']}': e,
      };
    }

    expect(await emotions(), <String, Object?>{'1:0': 'anger'});
    final Map<String, Object?> before = (await castStore.load('b1')).toJson();
    for (final Object bad in <Object>['happy', '', 3]) {
      await expectLater(
        () async => _call(
          routes,
          'PUT',
          path,
          body: await body(<Map<String, Object?>>[
            <String, Object?>{'line': '1:0', 'speaker': 'Alice'},
            <String, Object?>{
              'line': '1:10',
              'speaker': 'Alice',
              'emotion': bad,
            },
          ]),
        ),
        _failure(400),
      );
    }
    expect((await castStore.load('b1')).toJson(), before);

    final ({Map<Object?, Object?> result, Map<String, Object?> receipt})
    r = await edit(
      TtsStudioOps.setLines,
      'PUT',
      path,
      await body(<Map<String, Object?>>[
        // 没给 emotion：情绪与强度都不动。
        <String, Object?>{'line': '1:0', 'speaker': 'Alice'},
        <String, Object?>{'line': '1:10', 'speaker': 'Alice', 'emotion': 'joy'},
      ]),
    );
    expect(await emotions(), <String, Object?>{'1:0': 'anger', '1:10': 'joy'});
    expect((await castStore.load('b1')).lines['1:0']!.intensity, 80);
    final OpUndo undo = opOf(TtsStudioOps.setLines).undo!;
    expect((await undo.revert(r.receipt)).status, OpUndoStatus.done);
    expect((await castStore.load('b1')).toJson(), before);

    await edit(
      TtsStudioOps.setLines,
      'PUT',
      path,
      await body(<Map<String, Object?>>[
        <String, Object?>{
          'line': '1:10',
          'speaker': 'Alice',
          'emotion': 'none',
        },
      ]),
    );
    expect(await emotions(), <String, Object?>{'1:0': 'anger'});
    final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) clear =
        await edit(
          TtsStudioOps.setLines,
          'PUT',
          path,
          await body(<Map<String, Object?>>[
            <String, Object?>{
              'line': '1:0',
              'speaker': 'Alice',
              'emotion': null,
            },
          ]),
        );
    expect(await emotions(), isEmpty);
    final TtsCastLine cleared = (await castStore.load('b1')).lines['1:0']!;
    expect(cleared.intensity, isNull);
    expect(cleared.tone, 'low');
    await castStore.update(
      'b1',
      (TtsCast c) => c.setUserEmotion(1, 0, CastEmotion.sadness),
    );
    expect((await undo.revert(clear.receipt)).status, OpUndoStatus.superseded);
    expect(await emotions(), <String, Object?>{'1:0': 'sadness'});
  });

  test('lines.set：必须带 rev；读取之后被改过的退回并附现状，其余照写；认不出的字段 400', () async {
    series = '';
    await seedCast();
    final String path = _path('b1', '/cast/lines');
    Future<Object?> put(Map<String, Object?> body) =>
        _call(routes, 'PUT', path, body: body);
    await expectLater(
      () => put(<String, Object?>{
        'lines': <Object?>[
          <String, Object?>{'line': '1:0', 'speaker': 'Alice'},
        ],
      }),
      _failure(400),
    );
    await expectLater(() => put(<String, Object?>{}), _failure(400));
    for (final String field in <String>['tone', 'nope']) {
      await expectLater(
        () async => put(<String, Object?>{
          'lines': await withRevs(<Map<String, Object?>>[
            <String, Object?>{'line': '1:0', 'speaker': 'Alice', field: 'x'},
          ]),
        }),
        _failure(400),
      );
    }

    final List<Map<String, Object?>> lines = await withRevs(
      <Map<String, Object?>>[
        <String, Object?>{'line': '1:0', 'speaker': 'unknown'},
        <String, Object?>{'line': '1:10', 'speaker': 'Alice'},
      ],
    );
    await castStore.update('b1', (TtsCast c) => c.setUserSpeaker(1, 0, 'Bob'));
    final Map<Object?, Object?> r =
        await put(<String, Object?>{'lines': lines}) as Map<Object?, Object?>;
    expect(r['set'], 1);
    final Map<Object?, Object?> rejected =
        (r['rejected']! as List<Object?>).single! as Map<Object?, Object?>;
    expect(rejected['line'], '1:0');
    expect(rejected['reason'], 'changed_since_read');
    expect(rejected['current'], (await readLines())['1:0']);
    final TtsCast stored = await castStore.load('b1');
    expect(stored.lines['1:0']!.speaker, 'Bob');
    expect(stored.lines['1:10']!.speaker, 'Alice');
    // 单句声音 / 念法不算改了标注：写回保留它们，不必重读。
    final String rev = '${(await readLines())['1:10']!['rev']}';
    await castStore.update(
      'b1',
      (TtsCast c) => c.setLineOverrides(1, 10, voice: 'local', say: 'x'),
    );
    expect((await readLines())['1:10']!['rev'], rev);
  });

  group('lines.set 当标注存（外部 AI 自己标整章）', () {
    final String path = _path('b1', '/cast/lines');

    setUp(() {
      series = '';
      sentences = <TtsPlanSentence>[
        _s(1, 0, '僕は振り向いた。'),
        _s(1, 10, '「誰だ？」'),
        _s(1, 20, '「私よ、昴くん」と少女が言った。'),
        _s(1, 30, '「『星の本』は？」'),
        _s(2, 0, '翌日。'),
      ];
    });

    /// 一章的标注：角色、每句、收尾。
    Future<Map<String, Object?>> chapter() async => <String, Object?>{
      'annotation': true,
      'characters': <Object?>[
        <String, Object?>{
          'op': 'add',
          'name': 'スバル',
          'aliases': <String>['昴', '僕'],
          'gender': 'male',
          'desc': '少し乱暴',
          'pov': true,
          'self': <String>['僕'],
          'section': 1,
        },
        <String, Object?>{'op': 'add', 'name': 'エミリア', 'age': 'teen'},
      ],
      'lines': await withRevs(<Map<String, Object?>>[
        <String, Object?>{
          'line': '1:10',
          'speaker': '僕',
          'kind': 'shout',
          'emotion': 'anger',
          'intensity': 70,
          'beat': 300,
          'tone': '鋭く',
          'confidence': 0.95,
          'evidence': 'explicit',
        },
        <String, Object?>{
          'line': '1:20',
          'speaker': 'エミリア',
          'confidence': 0.5,
          'evidence': 'implicit',
        },
      ]),
      'finishedSections': <String>['1'],
    };

    test('写下来的选角表与内置标注从同样的回答得到的一模一样', () async {
      final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) r =
          await edit(TtsStudioOps.setLines, 'PUT', path, await chapter());
      expect(r.result['set'], 2);
      expect(r.result['rejected'], isEmpty);
      expect(r.result['characters'], 2);
      expect(r.result['rejectedCharacters'], isEmpty);
      expect(r.result['finishedSections'], <int>[1]);
      expect(r.result['unlabelled'], 1);
      // 把握 0.5 的那句 + 没标的那句。
      expect(r.result['review'], 2);

      final TtsCast stored = TtsCast();
      final TtsCast builtIn = await runTtsCastPasses(
        cast: TtsCast(),
        bySection: <int, List<TtsPlanSentence>>{1: sentences!.sublist(0, 4)},
        todo: const <int>[1],
        substitutions: const <CastTextSubstitution>[],
        ask: (String system, String user) async {
          final TtsCastReply reply = (
            text: jsonEncode(
              user.contains('[lines to label]')
                  ? <Object?>[
                      <String, Object?>{
                        'i': 2,
                        's': '僕',
                        'k': 'shout',
                        'e': 'anger',
                        'ei': 70,
                        'beat': 300,
                        'tone': '鋭く',
                        'c': 0.95,
                        'ev': 'explicit',
                      },
                      <String, Object?>{
                        'i': 3,
                        's': 'エミリア',
                        'c': 0.5,
                        'ev': 'implicit',
                      },
                    ]
                  : <Object?>[
                      <String, Object?>{
                        'op': 'add',
                        'name': 'スバル',
                        'aliases': <String>['昴', '僕'],
                        'gender': 'male',
                        'desc': '少し乱暴',
                        'pov': true,
                        'self': <String>['僕'],
                      },
                      <String, Object?>{
                        'op': 'add',
                        'name': 'エミリア',
                        'age': 'teen',
                      },
                    ],
            ),
            truncated: false,
          );
          return reply;
        },
        commit: (void Function(TtsCast target) apply) async {
          apply(stored);
          return stored;
        },
        onProgress: (int _, int _) {},
        isCancelled: () => false,
      );
      expect((await castStore.load('b1')).toJson(), builtIn.toJson());

      final Map<Object?, Object?> shown =
          await _call(routes, 'GET', _path('b1', '/cast'))
              as Map<Object?, Object?>;
      expect(shown['narrators'], <Object?>[
        <String, Object?>{
          'section': 1,
          'name': 'スバル',
          'self': <String>['僕'],
        },
      ]);
      expect((await readLines())['1:30'], containsPair('speaker', 'unknown'));

      final OpUndo undo = opOf(TtsStudioOps.setLines).undo!;
      expect((await undo.revert(r.receipt)).status, OpUndoStatus.done);
      expect((await castStore.load('b1')).toJson(), TtsCast().toJson());
    });

    test('dryRun：报告一样、什么都不写', () async {
      final Map<String, Object?> body = await chapter();
      final Map<Object?, Object?> dry =
          await _call(
                routes,
                'PUT',
                path,
                body: <String, Object?>{...body, 'dryRun': true},
              )
              as Map<Object?, Object?>;
      expect((await castStore.load('b1')).toJson(), TtsCast().toJson());
      final Map<Object?, Object?> real =
          await _call(routes, 'PUT', path, body: body) as Map<Object?, Object?>;
      expect(dry, <Object?, Object?>{...real, 'dryRun': true});
    });

    test('用户手改过的句子不动；读取之后被改过的那一章不算标完', () async {
      await castStore.update(
        'b1',
        (TtsCast c) => c.setUserSpeaker(1, 10, 'Bob'),
      );
      final Map<String, Object?> body = await chapter();
      await castStore.update(
        'b1',
        (TtsCast c) => c.setUserSpeaker(1, 20, 'Bob'),
      );
      final Map<Object?, Object?> r =
          await _call(routes, 'PUT', path, body: body) as Map<Object?, Object?>;
      expect(
        <Object?>[
          for (final Object? e in r['rejected']! as List<Object?>)
            '${(e! as Map<Object?, Object?>)['line']} '
                '${(e as Map<Object?, Object?>)['reason']}',
        ],
        <String>['1:10 edited_by_user', '1:20 changed_since_read'],
      );
      expect(r['finishedSections'], isEmpty);
      final TtsCast stored = await castStore.load('b1');
      expect(stored.annotatedSections, isEmpty);
      expect(stored.lines['1:10']!.speaker, 'Bob');
      expect(stored.lines['1:20']!.speaker, 'Bob');
      expect(stored.roster.keys, containsAll(<String>['スバル', 'エミリア']));
    });

    test('没收的角色列出原因；写错的字段整批拒绝；单句声音留着', () async {
      final Map<Object?, Object?> r =
          await _call(
                routes,
                'PUT',
                path,
                body: <String, Object?>{
                  'characters': <Object?>[
                    <String, Object?>{'op': 'add', 'name': '僕'},
                    <String, Object?>{
                      'op': 'merge',
                      'name': 'スバル',
                      'into': '誰か',
                    },
                    <String, Object?>{'op': 'rename', 'name': 'スバル'},
                    <String, Object?>{'op': 'add', 'name': 'スバル'},
                  ],
                },
              )
              as Map<Object?, Object?>;
      expect(r['characters'], 1);
      expect(
        <Object?>[
          for (final Object? e in r['rejectedCharacters']! as List<Object?>)
            (e! as Map<Object?, Object?>)['reason'],
        ],
        <String>['not_a_name', 'unknown_into', 'invalid'],
      );
      await castStore.update(
        'b1',
        (TtsCast c) => c.setLineOverrides(1, 10, voice: 'local', say: null),
      );
      Future<Object?> annotate(Map<String, Object?> line) async => _call(
        routes,
        'PUT',
        path,
        body: <String, Object?>{
          'annotation': true,
          'lines': await withRevs(<Map<String, Object?>>[
            <String, Object?>{'line': '1:10', 'speaker': 'スバル', ...line},
          ]),
        },
      );
      for (final Map<String, Object?> bad in <Map<String, Object?>>[
        <String, Object?>{'kind': 'narration'},
        <String, Object?>{'evidence': 'guess'},
        <String, Object?>{'confidence': 'high'},
        <String, Object?>{'emotion': 'happy'},
      ]) {
        await expectLater(() => annotate(bad), _failure(400));
      }
      await annotate(<String, Object?>{'emotion': 'joy'});
      final TtsCastLine line = (await castStore.load('b1')).lines['1:10']!;
      expect(line.voice, 'local');
      expect(line.emotion, CastEmotion.joy);
      expect(line.source, TtsCastSource.llm);
      await expectLater(
        () => _call(
          routes,
          'PUT',
          path,
          body: <String, Object?>{
            'finishedSections': <String>['9'],
          },
        ),
        _failure(400, 'unknown_chapters'),
      );
    });

    test('系列：认得别卷的角色，新角色学回系列', () async {
      series = 's1';
      await seriesStore.update(
        's1',
        (SeriesCastProfile s) =>
            s.roster['レム'] = const TtsCastCharacter(name: 'レム'),
      );
      final Map<Object?, Object?> shown =
          await _call(routes, 'GET', _path('b1', '/cast'))
              as Map<Object?, Object?>;
      expect(
        (shown['characters']! as List<Object?>).single,
        allOf(containsPair('name', 'レム'), containsPair('fromSeries', true)),
      );
      await _call(routes, 'PUT', path, body: await chapter());
      expect(
        (await seriesStore.load('s1')).roster.keys,
        containsAll(<String>['レム', 'スバル', 'エミリア']),
      );
    });

    test('隐私换词：给出去的是标记，交回来的标记还原成原名；假标记 400', () async {
      SettingMap.debugOverride = SettingMap.parse(
        'id\tsource\treplacement\nHERO\tスバル\t太郎\n',
      );
      sentences = <TtsPlanSentence>[_s(1, 0, '「スバル！」')];
      await castStore.update('b1', (TtsCast c) {
        c.roster['スバル'] = const TtsCastCharacter(
          name: 'スバル',
          description: 'スバルの口癖',
        );
        c.setUserSpeaker(1, 0, 'スバル');
      });
      final Object? cast = await _call(routes, 'GET', _path('b1', '/cast'));
      final Map<String, Map<Object?, Object?>> lines = await readLines();
      expect('${jsonEncode(cast)}${jsonEncode(lines)}', isNot(contains('スバル')));
      expect(lines['1:0']!['speaker'], '[[SETTING_HERO]]');
      await _call(
        routes,
        'PUT',
        path,
        body: <String, Object?>{
          'lines': await withRevs(<Map<String, Object?>>[
            <String, Object?>{'line': '1:0', 'speaker': '[[SETTING_HERO]]'},
          ]),
        },
      );
      expect((await castStore.load('b1')).lines['1:0']!.speaker, 'スバル');
      await expectLater(
        () async => _call(
          routes,
          'PUT',
          path,
          body: <String, Object?>{
            'lines': await withRevs(<Map<String, Object?>>[
              <String, Object?>{'line': '1:0', 'speaker': '[[SETTING_NOPE]]'},
            ]),
          },
        ),
        _failure(400),
      );
    });
  });

  test('隐私换词：占位标记放进每个可提交字段（含超长、连字），响应与随后读取都不露原词', () async {
    SettingMap.debugOverride = leakSettingMap();
    // 读磁盘上的选角表：默认夹具给的是内存里那份空的，写进去的读不回来。
    series = '';
    sentences = <TtsPlanSentence>[
      _s(1, 0, '「$kLeakSecret！」'),
      _s(1, 20, '「はい」'),
    ];
    final String path = _path('b1', '/cast/lines');
    TtsCast clean() =>
        TtsCast()
          ..roster[kLeakSecret] = const TtsCastCharacter(name: kLeakSecret);
    final List<String> leaks = <String>[];
    Future<void> submit(String where, Map<String, Object?> body) async {
      await castStore.save('b1', clean());
      final Object? rev = (await readLines())['1:0']!['rev'];
      final Map<String, Object?> sent = <String, Object?>{
        ...body,
        if (body['lines'] case final List<Map<String, Object?>> lines)
          'lines': <Map<String, Object?>>[
            for (final Map<String, Object?> l in lines)
              <String, Object?>{'rev': rev, ...l},
          ],
      };
      for (final bool dryRun in <bool>[true, false]) {
        final String shown = await visibleOf(
          () async => _call(
            routes,
            'PUT',
            path,
            body: <String, Object?>{...sent, 'dryRun': dryRun},
          ),
          jsonEncode,
        );
        final String after = jsonEncode(<Object?>[
          await _call(routes, 'GET', _path('b1', '/cast')),
          await readLines(),
        ]);
        for (final (String side, String text) in <(String, String)>[
          ('响应', shown),
          ('读取', after),
        ]) {
          final Set<String> found = leakedIn(text);
          if (found.isNotEmpty) {
            leaks.add('$where dryRun=$dryRun $side：$found');
          }
        }
      }
    }

    for (final (int i, String text) in kLeakTexts.indexed) {
      const Map<String, Object?> base = <String, Object?>{
        'line': '1:0',
        'speaker': kLeakMarker,
      };
      for (final bool annotation in <bool>[true, false]) {
        for (final String field in <String>[
          'line',
          'rev',
          'speaker',
          ...kTtsCastLineFields,
          text,
        ]) {
          await submit(
            'lines.$field#$i annotation=$annotation',
            <String, Object?>{
              'annotation': annotation,
              'lines': <Map<String, Object?>>[
                <String, Object?>{...base, field: text},
              ],
            },
          );
        }
        await submit('newCharacters#$i', <String, Object?>{
          'annotation': annotation,
          'newCharacters': <String>[text],
          'lines': <Map<String, Object?>>[
            <String, Object?>{...base, 'speaker': text},
          ],
        });
      }
      for (final String op in <String>['add', 'update', 'merge']) {
        final Map<String, Object?> item = <String, Object?>{
          'op': op,
          'name': '太郎',
          'into': kLeakMarker,
          'pov': true,
          'section': 1,
        };
        for (final String field in <String>[
          'op',
          'name',
          'into',
          'aliases',
          'gender',
          'age',
          'desc',
          'self',
          'section',
          text,
        ]) {
          await submit('characters.$op.$field#$i', <String, Object?>{
            'characters': <Object?>[
              <String, Object?>{
                ...item,
                field: field == 'aliases' || field == 'self'
                    ? <String>[text]
                    : text,
              },
            ],
          });
        }
      }
    }
    expect(leaks, isEmpty, reason: leaks.join('\n'));
    // 上面不是空跑：语气真的写进去、读得回占位标记；超长的截在原词之前。
    for (final (String tone, String kept) in <(String, String)>[
      (kLeakTexts[3], kLeakTexts[3]),
      (kLeakTexts[4], kLeakTexts[4].replaceAll(kLeakMarker, '')),
    ]) {
      await submit('tone', <String, Object?>{
        'annotation': true,
        'lines': <Map<String, Object?>>[
          <String, Object?>{
            'line': '1:0',
            'speaker': kLeakMarker,
            'tone': tone,
          },
        ],
      });
      expect((await readLines())['1:0'], containsPair('tone', kept));
      expect((await readLines())['1:0'], containsPair('speaker', kLeakMarker));
    }
    // 词表字段不还原：原词恰好是合法取值时，也不能借此探出来。
    SettingMap.debugOverride = SettingMap.parse(
      'id\tsource\treplacement\nSECRET\tshout\tx\nG\tfemale\tx\n',
    );
    await castStore.save('b1', TtsCast());
    await expectLater(
      () async => _call(
        routes,
        'PUT',
        path,
        body: <String, Object?>{
          'annotation': true,
          'lines': await withRevs(<Map<String, Object?>>[
            <String, Object?>{
              'line': '1:0',
              'speaker': 'narrator',
              'kind': kLeakMarker,
            },
          ]),
        },
      ),
      _failure(400),
    );
    await _call(
      routes,
      'PUT',
      path,
      body: <String, Object?>{
        'characters': <Object?>[
          <String, Object?>{
            'op': 'add',
            'name': '太郎',
            'gender': '[[SETTING_G]]',
          },
        ],
      },
    );
    expect((await castStore.load('b1')).roster['太郎']!.gender, isNull);
  });

  group('角色头像', () {
    Directory avatarDir() => Directory(p.join(tmp.path, 'avatars'));
    Set<String> files() => avatarDir().existsSync()
        ? <String>{
            for (final FileSystemEntity e in avatarDir().listSync())
              p.basename(e.path),
          }
        : <String>{};
    final String avatars = _path('b1', '/cast/avatars/Alice');

    Future<({Map<Object?, Object?> result, Map<String, Object?> receipt})> set(
      Map<String, Object?> body,
    ) => edit(TtsStudioOps.setAvatar, 'POST', avatars, body);

    List<Map<Object?, Object?>> listed(Map<Object?, Object?> result) =>
        ((result['character']! as Map<Object?, Object?>)['avatars']!
                as List<Object?>)
            .cast<Map<Object?, Object?>>();

    // 'tts.studio.cast.illustrations'
    test('illustrations：编号、尺寸、章，能看同系列别的卷；不在系列里 404', () async {
      series = 's1';
      final Map<Object?, Object?> r =
          await _call(
                routes,
                'GET',
                _path('b1', '/cast/illustrations'),
                query: const <String, String>{'volume': 'book:b2'},
              )
              as Map<Object?, Object?>;
      expect(r['volume'], 'book:b2');
      expect(r['volumes'], hasLength(2));
      expect(r['illustrations'], <Map<String, Object?>>[
        <String, Object?>{
          'illustration': 1,
          'path': p.join(tmp.path, 'b2.png'),
          'section': 2,
          'width': 40,
          'height': 60,
        },
      ]);
      await expectLater(
        () => _call(
          routes,
          'GET',
          _path('b1', '/cast/illustrations'),
          query: const <String, String>{'volume': 'book:zz'},
        ),
        _failure(404),
      );
    });

    test('系列里上锁的一卷：不列、点不到名，头像也不说从它起用', () async {
      series = 's1';
      await seedCast();
      await set(<String, Object?>{'illustration': 1, 'volume': 'book:b2'});
      hiddenBooks = <String>{'b2'};
      final Map<Object?, Object?> r =
          await _call(routes, 'GET', _path('b1', '/cast/illustrations'))
              as Map<Object?, Object?>;
      expect(r['volumes'], <Map<String, Object?>>[
        <String, Object?>{'volume': 'book:b1', 'title': 'One'},
      ]);
      await expectLater(
        () => _call(
          routes,
          'GET',
          _path('b1', '/cast/illustrations'),
          query: const <String, String>{'volume': 'book:b2'},
        ),
        _failure(404),
      );
      final Object? cast = await _call(routes, 'GET', _path('b1', '/cast'));
      expect('$cast', contains('series'));
      expect('$cast', isNot(contains('book:b2')));
    });

    // 'tts.studio.cast.avatar.set'
    test('avatar.set：插画写进系列、从它的卷章起用；cast 列得出；撤销删掉记录与图片', () async {
      series = 's1';
      await seedCast();
      final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) r =
          await set(<String, Object?>{'illustration': 1, 'volume': 'book:b2'});
      expect(r.result['scope'], 'series');
      final String name = r.result['avatar']! as String;
      expect((await seriesStore.load('s1')).voices.avatars, <String, Object?>{
        'Alice': <CastAvatar>[CastAvatar(file: name, book: 'b2', section: 2)],
      });
      final Map<Object?, Object?> cast =
          await _call(routes, 'GET', _path('b1', '/cast'))
              as Map<Object?, Object?>;
      final Map<Object?, Object?> alice =
          (cast['characters']! as List<Object?>).single!
              as Map<Object?, Object?>;
      expect(alice['avatars'], <Map<String, Object?>>[
        <String, Object?>{
          'avatar': name,
          'path': p.join(avatarDir().path, name),
          'from': 'series',
          'startVolume': 'book:b2',
          'startSection': 2,
          'moods': <String>[],
        },
      ]);
      expect(cast['narrator'], containsPair('avatars', isEmpty));

      final OpUndo undo = opOf(TtsStudioOps.setAvatar).undo!;
      expect((await undo.revert(r.receipt)).status, OpUndoStatus.done);
      expect((await seriesStore.load('s1')).voices.avatars, isEmpty);
      expect(files(), isEmpty);
    });

    test('avatar.set：换掉同一起点的，旧图与表情图移进备份，撤销原样放回；之后又改过 → superseded', () async {
      series = '';
      await seedCast();
      final String image = picture('face.png', 30, 30);
      final Map<Object?, Object?> first = (await set(<String, Object?>{
        'image': image,
      })).result;
      final String a = first['avatar']! as String;
      expect(first['scope'], 'book');
      expect(listed(first).single, containsPair('startSection', 0));
      await edit(
        TtsStudioOps.setMood,
        'PUT',
        '$avatars/moods/smile',
        <String, Object?>{'image': image},
      );
      final Set<String> before = files();
      expect(before, <String>{a, '$a.smile.png'});
      final Map<String, Object?> castBefore = (await castStore.load(
        'b1',
      )).toJson();

      final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) r =
          await set(<String, Object?>{'image': image, 'crop': '5,5,20'});
      final String b = r.result['avatar']! as String;
      expect(files(), <String>{b});
      expect(
        img
            .decodePng(File(p.join(avatarDir().path, b)).readAsBytesSync())!
            .width,
        20,
      );
      final OpUndo undo = opOf(TtsStudioOps.setAvatar).undo!;

      // 之后给新头像加了表情图：不能把它一起撤掉。
      final Map<String, Object?> mood = (await edit(
        TtsStudioOps.setMood,
        'PUT',
        '$avatars/moods/sad',
        <String, Object?>{'image': image},
      )).receipt;
      expect((await undo.revert(r.receipt)).status, OpUndoStatus.superseded);
      expect(
        (await opOf(TtsStudioOps.setMood).undo!.revert(mood)).status,
        OpUndoStatus.done,
      );

      // 记录之后又被改过：不覆盖，也不把旧图留在头像目录里。
      const CastAvatar other = CastAvatar(
        file: 'x.png',
        book: 'b1',
        section: 1,
      );
      await castStore.update(
        'b1',
        (TtsCast c) => addCastAvatar(c.avatars, 'Alice', other),
      );
      expect((await undo.revert(r.receipt)).status, OpUndoStatus.superseded);
      expect(files(), <String>{b});
      await castStore.update(
        'b1',
        (TtsCast c) => removeCastAvatar(c.avatars, 'Alice', other),
      );

      expect((await undo.revert(r.receipt)).status, OpUndoStatus.done);
      expect(files(), before);
      expect((await castStore.load('b1')).toJson(), castBefore);
    });

    test('avatar.set：参数不对、图片读不出、正在标注 → 拒绝，不留图片', () async {
      series = '';
      await seedCast();
      final String image = picture('face.png', 30, 30);
      final File text = File(p.join(tmp.path, 'a.txt'))..writeAsStringSync('x');
      for (final (Map<String, Object?> body, int status)
          in <(Map<String, Object?>, int)>[
            (<String, Object?>{}, 400),
            (<String, Object?>{'image': image, 'illustration': 1}, 400),
            (<String, Object?>{'image': 'face.png'}, 400),
            (<String, Object?>{'image': '$image.none'}, 404),
            (<String, Object?>{'image': text.path}, 422),
            (<String, Object?>{'image': image, 'crop': '20,20,20'}, 400),
            (<String, Object?>{'image': image, 'crop': 'left'}, 400),
            (<String, Object?>{'image': image, 'startSection': 3}, 400),
            (<String, Object?>{'image': image, 'startVolume': 'book:b2'}, 404),
            (<String, Object?>{'image': image, 'scope': 'series'}, 422),
            (<String, Object?>{'illustration': 2}, 404),
          ]) {
        await expectLater(
          () => _call(routes, 'POST', avatars, body: body),
          _failure(status),
          reason: '$body',
        );
      }
      await runTtsCastAiEdit('b1', () async {
        await expectLater(
          () => _call(
            routes,
            'POST',
            avatars,
            body: <String, Object?>{'image': image},
          ),
          _failure(409, kTtsCastEditingCode),
        );
      });
      series = 's1';
      await expectLater(
        () => _call(
          routes,
          'POST',
          avatars,
          body: <String, Object?>{
            'image': image,
            'scope': 'book',
            'startVolume': 'book:b2',
          },
        ),
        _failure(400),
      );
      expect(files(), isEmpty);
    });

    // 'tts.studio.cast.avatar.remove'
    test('avatar.remove：多张要指明；撤销连表情图一起放回；备份过期清掉 → superseded', () async {
      series = 's1';
      await seedCast();
      final String image = picture('face.png', 30, 30);
      final String a =
          (await set(<String, Object?>{'image': image})).result['avatar']!
              as String;
      final String b =
          (await set(<String, Object?>{
                'image': image,
                'scope': 'book',
                'startSection': 1,
              })).result['avatar']!
              as String;
      await edit(
        TtsStudioOps.setMood,
        'PUT',
        '$avatars/moods/angry',
        <String, Object?>{'image': image, 'avatar': a},
      );
      final Set<String> before = files();
      await expectLater(() => _call(routes, 'DELETE', avatars), _failure(400));
      Future<({Map<Object?, Object?> result, Map<String, Object?> receipt})>
      remove(String avatar) => edit(
        TtsStudioOps.removeAvatar,
        'DELETE',
        avatars,
        <String, Object?>{'avatar': avatar},
      );
      final ({Map<Object?, Object?> result, Map<String, Object?> receipt}) r =
          await remove(a);
      expect(listed(r.result).single, containsPair('avatar', b));
      expect(files(), <String>{b});
      expect((await seriesStore.load('s1')).voices.avatars, isEmpty);
      final OpUndo undo = opOf(TtsStudioOps.removeAvatar).undo!;
      expect((await undo.revert(r.receipt)).status, OpUndoStatus.done);
      expect(files(), before);
      expect(
        (await seriesStore.load('s1')).voices.avatars['Alice']!.single.file,
        a,
      );

      final Map<String, Object?> again = (await remove(b)).receipt;
      Directory(p.join(tmp.path, 'avatar_undo')).deleteSync(recursive: true);
      expect((await undo.revert(again)).status, OpUndoStatus.superseded);
      expect((await castStore.load('b1')).avatars, isEmpty);
      await expectLater(() => remove(b), _failure(404));
    });

    // 'tts.studio.cast.avatar.mood.set' / 'tts.studio.cast.avatar.mood.remove'
    test('mood：换 / 移除都能撤销回原来那张；之后又换过 → superseded', () async {
      series = '';
      await seedCast();
      await expectLater(
        () => _call(routes, 'DELETE', '$avatars/moods/smile'),
        _failure(404),
      );
      final String a =
          (await set(<String, Object?>{
                'image': picture('face.png', 30, 30),
              })).result['avatar']!
              as String;
      final File smile = File(p.join(avatarDir().path, '$a.smile.png'));
      Future<({Map<Object?, Object?> result, Map<String, Object?> receipt})>
      mood(int size) => edit(
        TtsStudioOps.setMood,
        'PUT',
        '$avatars/moods/smile',
        <String, Object?>{'image': picture('m$size.png', size, size)},
      );
      final Map<String, Object?> first = (await mood(10)).receipt;
      final List<int> ten = smile.readAsBytesSync();
      final ({Map<Object?, Object?> result, Map<String, Object?> receipt})
      second = await mood(20);
      expect(listed(second.result).single['moods'], <String>['smile']);
      final OpUndo undo = opOf(TtsStudioOps.setMood).undo!;
      expect((await undo.revert(first)).status, OpUndoStatus.superseded);
      expect((await undo.revert(second.receipt)).status, OpUndoStatus.done);
      expect(smile.readAsBytesSync(), ten);

      final ({Map<Object?, Object?> result, Map<String, Object?> receipt})
      removed = await edit(
        TtsStudioOps.removeMood,
        'DELETE',
        '$avatars/moods/smile',
        const <String, Object?>{},
      );
      expect(smile.existsSync(), isFalse);
      expect(listed(removed.result).single['moods'], isEmpty);
      expect(
        (await opOf(
          TtsStudioOps.removeMood,
        ).undo!.revert(removed.receipt)).status,
        OpUndoStatus.done,
      );
      expect(smile.readAsBytesSync(), ten);
      expect((await undo.revert(first)).status, OpUndoStatus.done);
      expect(smile.existsSync(), isFalse);
    });
  });

  test('默认声音：上一次 / 当前选中 → 当前朗读声音 → 第一个', () {
    const List<TtsVoicePreset> presets = <TtsVoicePreset>[_local, _cloud];
    expect(
      ttsStudioDefaultPresetId(
        presets: presets,
        preferredPresetId: 'cloud',
        activePresetId: 'local',
      ),
      'cloud',
    );
    expect(
      ttsStudioDefaultPresetId(
        presets: presets,
        preferredPresetId: 'deleted',
        activePresetId: 'cloud',
      ),
      'cloud',
    );
    expect(
      ttsStudioDefaultPresetId(presets: presets, activePresetId: 'deleted'),
      'local',
    );
    expect(ttsStudioDefaultPresetId(presets: const <TtsVoicePreset>[]), isNull);
  });

  test('未配音列表：计划里找不到的行不列，手填念法优先', () {
    final CastVoicingLedger l = CastVoicingLedger()
      ..recordFailure(lineId: '2:0', text: 'a', voice: 'v', code: 'network')
      ..recordFailure(lineId: '7:0', text: 'b', voice: 'v', code: 'network');
    final TtsCast c = TtsCast()..setLineOverrides(2, 0, voice: null, say: 'ヨン');
    final List<TtsUnvoicedLineView> views = ttsUnvoicedLineViews(
      ledger: l,
      cast: c,
      sentences: _book('b1').plan.sentences,
    );
    expect(views, hasLength(1));
    expect(views.single.lineId, '2:0');
    expect(views.single.text, 'ヨン');
    expect(views.single.code, 'network');
    expect(views.single.attempts, 1);
  });
}
