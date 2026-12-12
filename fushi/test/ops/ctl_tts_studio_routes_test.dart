import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_unvoiced.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_voices.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_actions.dart';
import 'package:fushi/src/media/audiobook/tts/tts_book_plan.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_tts_studio_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';
import 'package:fushi_audio/fushi_audio.dart' show Audiobook;
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart' show EpubBookRow, StoredPath;
import 'package:fushi_engine/epub/epub_book.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_provider.dart';
import 'package:fushi_engine/tts/tts_types.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../helpers/real_until.dart';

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

TtsVoiceCheck _check(TtsVoicePreset preset) => TtsVoiceCheck(
  preset: preset,
  descriptor: _Descriptor(online: preset.providerId == 'cloud'),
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
TtsStudioBook _book(String bookKey) {
  final EpubBook book = EpubBook(
    title: 'Epub Title',
    chapters: <EpubChapter>[_chapter(0), _chapter(1), _chapter(2)],
    toc: <EpubTocItem>[EpubTocItem(label: 'First', href: 'c1.xhtml')],
  );
  final TtsBookPlan plan = TtsBookPlan(<TtsPlanSentence>[
    _s(1, 0, 'いち'),
    _s(1, 10, 'にい'),
    _s(2, 0, 'さんよん'),
  ]);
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

  setUp(() {
    LocaleSettings.setLocale(AppLocale.en);
    tmp = Directory.systemTemp.createTempSync('tts_studio_ops');
    runner = _HangingRunner();
    queue = TtsRenderQueue(
      store: File(p.join(tmp.path, 'jobs.json')),
      workRoot: Directory(p.join(tmp.path, 'work')),
      runner: runner,
    );
    booksOn = true;
    existing = const TtsExistingAudiobook.none();
    active = 'local';
    cast = TtsCast();
    ledger = CastVoicingLedger();
    final TtsStudioOpsDeps deps = TtsStudioOpsDeps(
      gates: OpGates.fake(
        moduleOn: (ModuleId m) => m != ModuleId.books || booksOn,
      ),
      queue: () => queue,
      bookRow: (String bookKey) async => switch (bookKey) {
        'b1' || 'gone' => _row(bookKey, 'epub'),
        'm1' => _row(bookKey, 'manga'),
        _ => null,
      },
      loadBook: (String bookKey) async =>
          bookKey == 'gone' ? null : _book(bookKey),
      existingAudiobook: (String _) async => existing,
      presets: () => const <TtsVoicePreset>[_local, _cloud, _broken],
      voiceCheck: _check,
      activePresetId: () => active,
      castBundle: (String _) async => (cast: cast, series: null),
      voicing: (String _) async => ledger,
      verifySupported: () => true,
    );
    ops = buildTtsStudioOpsFor(
      OpDescribeKit(OpContext(ref: _UnusedRef())),
      deps,
    );
    routes = <CtlRoute>[for (final FushiOp op in ops) op.route];
  });

  tearDown(() async {
    await queue.close();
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
