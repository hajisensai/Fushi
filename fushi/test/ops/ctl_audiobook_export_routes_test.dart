import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_pipeline.dart';
import 'package:fushi/src/media/audiobook/audiobook_clip_webview_render.dart';
import 'package:fushi/src/media/audiobook/finished_transcript_lookup.dart';
import 'package:fushi/src/media/audiobook/remote/audiobook_remote_playback.dart'
    show AudiobookTrackInput;
import 'package:fushi/src/media/audiobook/tts/studio/audiobook_export_audio_plan.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_audiobook_export.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_clip_export.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart';
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_audiobook_export_routes.dart';
import 'package:fushi/src/ops/ctl_export_target.dart';
import 'package:fushi/src/ops/ctl_library_tasks.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi_asr_core/asr_core.dart' show AsrLanguage;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/audiobook/audiobook_alignment_service.dart'
    show asrAlignedTranscriptPathFor;
import 'package:fushi_engine/media/audiobook/audiobook_transcribe_import_queue.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:material_ui/material_ui.dart' show Color;
import 'package:path/path.dart' as p;

/// 有声书导出的操作（声明 [AudiobookExportOps]，实现 `ctl_audiobook_export_routes.dart`）：
/// 认书认句、输出路径规则、任务状态与取消。真正的编码 / 画面渲染换成假件。

Matcher _failure(int status, [String? code]) => throwsA(
  isA<CtlFailure>()
      .having((CtlFailure f) => f.status, 'status', status)
      .having((CtlFailure f) => f.code, 'code', code ?? anything),
);

AudioCue _cue(String key, int i, String text, int start, int end, int file) =>
    AudioCue()
      ..bookKey = key
      ..chapterHref = SrtParser.defaultChapter
      ..sentenceIndex = i
      ..textFragmentId = '#s$i'
      ..text = text
      ..startMs = start
      ..endMs = end
      ..audioFileIndex = file;

const String _manifest = '''
{"v":1,"pageCount":2,"ocr":null,"lines":[
 {"id":"p0b0","p":0,"b":[0],"s":"A","k":"spoken","f":"a/0.wav","ms":1200,"t":"一行目"},
 {"id":"p1b0","p":1,"b":[0],"s":"A","k":"spoken","f":"a/1.wav","ms":900,"t":"","ph":true}
],"pages":{}}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late FushiDatabase db;
  late LibraryCtlTaskRegistry registry;
  late List<FushiOp> ops;
  late bool booksOn;
  late AudiobookClipMissingRuntime? missing;
  late ({String stateKey, AudioCue cue})? playing;
  late int? mangaLine;
  late AudiobookM4bExporter m4b;
  late bool synthOk;
  late List<({int startMs, int endMs, String text})> synthCalls;
  late List<Uint8List?> mangaPages;

  /// 合成期间要发生的事（模拟几分钟里别的程序动了目标）。
  late void Function() duringSynth;
  late List<AudiobookTranscribeJob> jobs;
  late FinishedTranscript? transcript;
  late List<(List<String>, AsrLanguage?)> transcriptQueries;

  String out(String name) => p.join(tmp.path, 'out', name);

  setUp(() async {
    LocaleSettings.setLocale(AppLocale.en);
    tmp = Directory.systemTemp.createTempSync('fushi_audiobook_export_ops');
    Directory(p.join(tmp.path, 'out')).createSync();
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    registry = LibraryCtlTaskRegistry();
    booksOn = true;
    missing = null;
    playing = null;
    mangaLine = null;
    synthOk = true;
    synthCalls = <({int startMs, int endMs, String text})>[];
    mangaPages = <Uint8List?>[];
    duringSynth = () {};
    jobs = <AudiobookTranscribeJob>[];
    transcript = null;
    transcriptQueries = <(List<String>, AsrLanguage?)>[];
    m4b =
        ({
          required FushiDatabase database,
          required String bookKey,
          required String outputPath,
          required void Function(AudiobookExportProgress) onProgress,
          required Future<bool> Function(AudiobookExportReencode)
          confirmReencode,
          bool aacCompatibility = false,
          TtsRenderCancelToken? cancel,
        }) async {
          if (!await confirmReencode(
            const AudiobookExportReencode(
              causes: <AudiobookReencodeCause>[],
              target: AudiobookReencodeTarget(
                sampleRate: 48000,
                channels: 1,
                bitrateKbps: 96,
              ),
            ),
          )) {
            return null;
          }
          await File(outputPath).writeAsString('m4b $bookKey');
          return outputPath;
        };

    Future<void> book(String key, {String? dir, String? format}) =>
        db.insertEpubBook(
          EpubBooksCompanion.insert(
            bookKey: key,
            title: key,
            epubPath: format == 'manga' ? 'manga.json' : 'x.epub',
            extractDir: rootRegistry.toStored(dir ?? p.join(tmp.path, key)),
            chapterCount: 2,
            chaptersJson: '[]',
            importedAt: 1,
            format: format == null
                ? const Value<String>.absent()
                : Value<String>(format),
          ),
        );
    await book('plain');
    await book('b1');
    final List<String> audio = <String>[
      for (int i = 0; i < 2; i++)
        (File(p.join(tmp.path, 'src$i.m4a'))..writeAsStringSync('a$i')).path,
    ];
    final AudiobookRepository repo = AudiobookRepository(db);
    await repo.replaceAudio(bookKey: 'b1', audioPaths: audio);
    await repo.replaceAlignment(
      bookKey: 'b1',
      format: 'srt',
      path: rootRegistry.toStored(p.join(tmp.path, 'b1.srt')),
    );
    await repo.saveCues(
      bookKey: 'b1',
      cues: <AudioCue>[
        _cue('b1', 0, '一つ目', 100, 900, 0),
        _cue('b1', 1, '二つ目', 1000, 1900, 0),
        _cue('b1', 2, '三つ目', 200, 800, 1),
        _cue('b1', 3, '長い話', 1000, 400000, 1),
      ],
    );
    final SrtBook srt = SrtBook()
      ..uid = 's1'
      ..title = 'Fables'
      ..srtPath = p.join(tmp.path, 's1.srt')
      ..importedAt = 1
      ..bookKey = 's1-body'
      ..audioPaths = <String>[audio.first];
    await SrtBookRepository(db).save(srt);
    await SrtBookRepository(
      db,
    ).saveCues(uid: 's1', cues: <AudioCue>[_cue('s1', 0, '字幕だけ', 0, 700, 0)]);

    final Directory vol = Directory(p.join(tmp.path, 'vol'))..createSync();
    Directory(p.join(vol.path, 'images')).createSync();
    for (int i = 0; i < 2; i++) {
      File(
        p.join(vol.path, 'images', 'p$i.jpg'),
      ).writeAsBytesSync(<int>[i, 7, 7]);
    }
    File(p.join(vol.path, 'manga.json')).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'pages': <Object?>[
          for (int i = 0; i < 2; i++)
            <String, Object?>{
              'url': 'p$i.jpg',
              'width': 100,
              'height': 100,
              'blocks': <Object?>[],
            },
        ],
      }),
    );
    await book('m1', dir: vol.path, format: 'manga');
    await book('m2', dir: vol.path, format: 'manga');
    final MangaRenderManifest manifest = MangaRenderManifest.fromJson(
      jsonDecode(_manifest),
    )!;
    final File manifestFile = File(p.join(vol.path, 'audio', 'manifest.json'));
    await manifest.save(manifestFile);
    await registerMangaAudio(
      db,
      bookKey: 'm1',
      manifestFile: manifestFile,
      manifest: manifest,
    );

    ops = buildAudiobookExportOpsFor(
      AudiobookExportCtlDeps(
        gates: OpGates.fake(
          moduleOn: (ModuleId m) => m != ModuleId.books || booksOn,
        ),
        database: () => db,
        tasks: () => registry,
        playing: () => playing,
        style: (String? _) => const AudiobookClipStyle(
          background: Color(0xFFFFFFFF),
          foreground: Color(0xFF000000),
          highlight: Color(0xFFFFFF00),
        ),
        playingMangaLine: (String key) => key == 'm1' ? mangaLine : null,
        mangaPadsMs: () => (head: 0, tail: 0),
        transcribeJobs: () async => jobs,
        finishedTranscript: (List<String> audio, AsrLanguage? language) async {
          transcriptQueries.add((audio, language));
          return transcript;
        },
        missingRuntime: () async => missing,
        probeDurations: (List<String> files) async => <int>[
          for (final String _ in files) 5000,
        ],
        exportM4b:
            ({
              required FushiDatabase database,
              required String bookKey,
              required String outputPath,
              required void Function(AudiobookExportProgress) onProgress,
              required Future<bool> Function(AudiobookExportReencode)
              confirmReencode,
              bool aacCompatibility = false,
              TtsRenderCancelToken? cancel,
            }) => m4b(
              database: database,
              bookKey: bookKey,
              outputPath: outputPath,
              onProgress: onProgress,
              confirmReencode: confirmReencode,
              aacCompatibility: aacCompatibility,
              cancel: cancel,
            ),
        synthClip:
            ({
              required String text,
              required AudiobookTrackInput? input,
              required int startMs,
              required int endMs,
              required AudiobookClipPlan? plan,
              required AudiobookClipStyle style,
              required String basePath,
            }) async {
              synthCalls.add((startMs: startMs, endMs: endMs, text: text));
              if (!synthOk) {
                return const AudiobookClipPipelineResult.failed(
                  AudiobookClipPipelineFailure.synth,
                );
              }
              duringSynth();
              await File('$basePath.mp4').writeAsString('clip');
              return AudiobookClipPipelineResult.success('$basePath.mp4');
            },
        synthMangaClip:
            ({
              required MangaAudioRegistration? registration,
              required int lineIndex,
              required String lineId,
              required int headPadMs,
              required int tailPadMs,
              required Future<Uint8List?> Function(int page) pageBytes,
              required Directory workDir,
            }) async {
              mangaPages.add(await pageBytes(lineIndex));
              final File f = File(p.join(workDir.path, 'clip.mp4'));
              await f.writeAsString('manga');
              return (
                result: MangaAudioClipExportResult.success(f.path),
                text: 'x',
              );
            },
      ),
      taskStatus: (String _) async => throw UnimplementedError(),
    );
  });

  tearDown(() async {
    await db.close();
    tmp.deleteSync(recursive: true);
  });

  Future<Map<Object?, Object?>> call(
    OpSpec spec,
    String key, [
    Map<String, Object?> args = const <String, Object?>{},
  ]) async {
    final CtlRoute route = ops
        .singleWhere((FushiOp op) => identical(op.decl, spec))
        .route;
    final String path = spec.pattern.replaceFirst(
      ':key',
      Uri.encodeComponent(key),
    );
    final bool get = spec.method == 'GET';
    return await route.invoke(
          CtlCall(
            method: spec.method,
            path: path,
            params: route.match(path)!,
            body: get ? const <String, Object?>{} : args,
            query: get
                ? args.map(
                    (String k, Object? v) => MapEntry<String, String>(k, '$v'),
                  )
                : const <String, String>{},
          ),
        )
        as Map<Object?, Object?>;
  }

  group('export-srt', () {
    test('多文件折到一条时间轴，缺扩展名自动补', () async {
      final Map<Object?, Object?> r = await call(
        AudiobookExportOps.srt,
        'book:b1',
        <String, Object?>{'out': out('b1')},
      );
      expect(r['path'], out('b1.srt'));
      expect(r['cues'], 4);
      final String srt = File(out('b1.srt')).readAsStringSync();
      // 第 2 个文件的 200 ms = 第 1 个文件 5000 ms 之后。
      expect(srt, contains('00:00:05,200 --> 00:00:05,800'));
      expect(Directory(p.join(tmp.path, 'out')).listSync(), hasLength(1));
    });

    test('独立字幕书也能导', () async {
      final Map<Object?, Object?> r = await call(
        AudiobookExportOps.srt,
        'srt:s1',
        <String, Object?>{'out': out('s.srt')},
      );
      expect((r['key'], r['cues']), ('srt:s1', 1));
    });

    test('同名文件要 overwrite；书自己的文件永远不覆盖', () async {
      File(out('a.srt')).writeAsStringSync('old');
      await expectLater(
        () => call(AudiobookExportOps.srt, 'book:b1', <String, Object?>{
          'out': out('a.srt'),
        }),
        _failure(409),
      );
      expect(File(out('a.srt')).readAsStringSync(), 'old');
      await call(AudiobookExportOps.srt, 'book:b1', <String, Object?>{
        'out': out('a.srt'),
        'overwrite': true,
      });
      expect(File(out('a.srt')).readAsStringSync(), contains('一つ目'));
      await expectLater(
        () => call(AudiobookExportOps.srt, 'book:b1', <String, Object?>{
          'out': p.join(tmp.path, 'b1.srt'),
          'overwrite': true,
        }),
        _failure(422),
      );
    });

    test('认不出的键 400、没有书 / 没有有声书 / 目录不存在 404、相对路径 400', () async {
      Future<Object?> run(String key, String path) =>
          call(AudiobookExportOps.srt, key, <String, Object?>{'out': path});
      await expectLater(() => run('nope', out('a')), _failure(400));
      await expectLater(() => run('book:none', out('a')), _failure(404));
      await expectLater(() => run('book:plain', out('a')), _failure(404));
      await expectLater(
        () => run('book:b1', p.join(tmp.path, 'none', 'a')),
        _failure(404),
      );
      await expectLater(() => run('book:b1', 'a.srt'), _failure(400));
    });
  });

  test('cues：过滤、分页、正在放的那句', () async {
    playing = (stateKey: 'b1', cue: _cue('b1', 2, '三つ目', 200, 800, 1));
    final Map<Object?, Object?> all = await call(
      AudiobookExportOps.cues,
      'book:b1',
      <String, Object?>{'offset': 1, 'limit': 2},
    );
    expect((all['total'], all['current']), (4, 2));
    expect(
      <Object?>[
        for (final Object? c in all['cues']! as List) (c! as Map)['index'],
      ],
      <int>[1, 2],
    );
    final Map<Object?, Object?> hit = await call(
      AudiobookExportOps.cues,
      'book:b1',
      <String, Object?>{'query': '二つ'},
    );
    expect(hit['total'], 1);
    expect(((hit['cues']! as List).single as Map)['index'], 1);
  });

  group('export-m4b', () {
    test('要重新编码而没同意：任务失败并说清怎么同意；同意后写出', () async {
      final Map<Object?, Object?> no = await call(
        AudiobookExportOps.m4b,
        'book:b1',
        <String, Object?>{'out': out('b.m4b'), 'wait': true},
      );
      expect(no['status'], 'failed');
      expect(no['error'], contains('reencode=true'));
      expect(File(out('b.m4b')).existsSync(), isFalse);

      final Map<Object?, Object?> yes = await call(
        AudiobookExportOps.m4b,
        'book:b1',
        <String, Object?>{'out': out('b.m4b'), 'wait': true, 'reencode': true},
      );
      expect((yes['status'], yes['kind']), ('done', 'export_m4b'));
      expect((yes['result']! as Map)['path'], out('b.m4b'));
      expect(File(out('b.m4b')).readAsStringSync(), 'm4b b1');
      expect(Directory(p.join(tmp.path, 'out')).listSync(), hasLength(1));
    });

    test('取消传到底层；同一本书在导时再起一个 409', () async {
      final Completer<void> started = Completer<void>();
      m4b =
          ({
            required FushiDatabase database,
            required String bookKey,
            required String outputPath,
            required void Function(AudiobookExportProgress) onProgress,
            required Future<bool> Function(AudiobookExportReencode)
            confirmReencode,
            bool aacCompatibility = false,
            TtsRenderCancelToken? cancel,
          }) async {
            final Completer<void> stop = Completer<void>();
            cancel!.onCancel(stop.complete);
            started.complete();
            await stop.future;
            cancel.throwIfCancelled();
            return outputPath;
          };
      final Map<Object?, Object?> r = await call(
        AudiobookExportOps.m4b,
        'book:b1',
        <String, Object?>{'out': out('c.m4b')},
      );
      expect(r['status'], 'running');
      await started.future;
      await expectLater(
        () => call(AudiobookExportOps.m4b, 'book:b1', <String, Object?>{
          'out': out('d.m4b'),
        }),
        _failure(409),
      );
      final LibraryCtlTask task = registry.activeFor('book:b1')!;
      registry.cancel(task);
      await task.whenDone;
      expect(task.toJson()['status'], 'cancelled');
    });

    test('独立字幕书 422；aacCompatibility 没带 reencode 400', () async {
      await expectLater(
        () => call(AudiobookExportOps.m4b, 'srt:s1', <String, Object?>{
          'out': out('s.m4b'),
        }),
        _failure(422),
      );
      await expectLater(
        () => call(AudiobookExportOps.m4b, 'book:b1', <String, Object?>{
          'out': out('s.m4b'),
          'aacCompatibility': true,
        }),
        _failure(400),
      );
    });
  });

  group('export-clip', () {
    Future<Map<Object?, Object?>> clip(Map<String, Object?> args) => call(
      AudiobookExportOps.clip,
      'book:b1',
      <String, Object?>{'out': out('c.mp4'), 'wait': true, ...args},
    );

    test('指定句子 / 缺省正在放的那句', () async {
      final Map<Object?, Object?> r = await clip(<String, Object?>{
        'from': 0,
        'to': 1,
      });
      expect(r['status'], 'done', reason: '${r['error']}');
      expect(File(out('c.mp4')).readAsStringSync(), 'clip');
      expect(synthCalls.single.text, '一つ目二つ目');

      await expectLater(() => clip(<String, Object?>{}), _failure(409));
      playing = (stateKey: 'b1', cue: _cue('b1', 1, '二つ目', 1000, 1900, 0));
      await clip(<String, Object?>{'overwrite': true});
      expect(synthCalls.last.text, '二つ目');
    });

    test('越界 400、跨文件 422、超 5 分钟 422、缺运行时 501', () async {
      await expectLater(
        () => clip(<String, Object?>{'from': 9}),
        _failure(400),
      );
      await expectLater(() => clip(<String, Object?>{'to': 1}), _failure(400));
      await expectLater(
        () => clip(<String, Object?>{'from': 1, 'to': 2}),
        _failure(422),
      );
      await expectLater(
        () => clip(<String, Object?>{'from': 3}),
        _failure(422, 'audiobook_clip_too_long'),
      );
      missing = AudiobookClipMissingRuntime.windowsWebView2;
      await expectLater(
        () => clip(<String, Object?>{'from': 0}),
        _failure(501),
      );
      expect(synthCalls, isEmpty);
    });

    test('合成失败：任务失败、不留文件', () async {
      synthOk = false;
      final Map<Object?, Object?> r = await clip(<String, Object?>{'from': 0});
      expect(r['status'], 'failed');
      expect(File(out('c.mp4')).existsSync(), isFalse);
    });
  });

  group('漫画 export-clip', () {
    Future<Map<Object?, Object?>> clip(
      String key, [
      Map<String, Object?> args = const <String, Object?>{},
    ]) => call(AudiobookExportOps.mangaClip, key, <String, Object?>{
      'out': out('m.mp4'),
      'wait': true,
      ...args,
    });

    test('指定台词 / 正在放的那句，页图取那一页的', () async {
      await expectLater(() => clip('book:m1'), _failure(409));
      mangaLine = 0;
      final Map<Object?, Object?> r = await clip('book:m1');
      expect(r['status'], 'done', reason: '${r['error']}');
      expect((r['result']! as Map)['lineId'], 'p0b0');
      expect(mangaPages.single, <int>[0, 7, 7]);
      expect(File(out('m.mp4')).readAsStringSync(), 'manga');
    });

    test('没有台词 / 没有成品 404，没配音的占位行、非漫画 422', () async {
      await expectLater(
        () => clip('book:m1', <String, Object?>{'lineId': 'zz'}),
        _failure(404),
      );
      await expectLater(
        () => clip('book:m2', <String, Object?>{'lineId': 'p0b0'}),
        _failure(404),
      );
      await expectLater(
        () => clip('book:m1', <String, Object?>{'lineId': 'p1b0'}),
        _failure(422),
      );
      await expectLater(() => clip('book:b1'), _failure(422));
    });
  });

  test('上锁的书与漫画当作没有；正文书上锁后换键也绕不过；解锁后照常', () async {
    addTearDown(MediaLockSession.instance.resetForTest);
    await db.setMediaLocked(TagHostKind.epub, 'b1', true);
    await db.setMediaLocked(TagHostKind.srt, 's1', true);
    await db.setMediaLocked(TagHostKind.epub, 'm1', true);
    await expectLater(
      () => call(AudiobookExportOps.cues, 'book:b1'),
      _failure(404),
    );
    for (final (OpSpec spec, String key) in <(OpSpec, String)>[
      (AudiobookExportOps.m4b, 'book:b1'),
      (AudiobookExportOps.srt, 'srt:s1'),
      (AudiobookExportOps.clip, 'book:b1'),
      (AudiobookExportOps.mangaClip, 'book:m1'),
    ]) {
      await expectLater(
        () => call(spec, key, <String, Object?>{'out': out('locked')}),
        _failure(404),
        reason: spec.id,
      );
    }
    MediaLockSession.instance.unlock();
    expect((await call(AudiobookExportOps.cues, 'book:b1'))['total'], 4);
  });

  test('上锁与不存在回同一句话，没挂有声书的也不例外', () async {
    addTearDown(MediaLockSession.instance.resetForTest);
    Future<String?> message(String key) async {
      try {
        await call(AudiobookExportOps.cues, key);
      } on CtlFailure catch (e) {
        expect(e.status, 404);
        return e.message;
      }
      fail('$key 应当 404');
    }

    expect(await message('book:none'), '书架里没有 book:none');
    expect(await message('srt:none'), '书架里没有 srt:none');
    expect(await message('book:plain'), 'book:plain 没有有声书');
    await db.setMediaLocked(TagHostKind.epub, 'plain', true);
    await db.setMediaLocked(TagHostKind.srt, 's1', true);
    expect(await message('book:plain'), '书架里没有 book:plain');
    expect(await message('srt:s1'), '书架里没有 srt:s1');
  });

  test('片段视频不许写到书自己的音频上，带 overwrite 也不行', () async {
    final File own = File(p.join(tmp.path, 'own.mp4'))..writeAsStringSync('a');
    await AudiobookRepository(
      db,
    ).replaceAudio(bookKey: 'b1', audioPaths: <String>[own.path]);
    await expectLater(
      () => call(AudiobookExportOps.clip, 'book:b1', <String, Object?>{
        'out': own.path,
        'from': 0,
        'overwrite': true,
      }),
      _failure(422),
    );
    expect(own.readAsStringSync(), 'a');
    expect(synthCalls, isEmpty);
  });

  group('落点', () {
    Future<Map<Object?, Object?>> clip(String path, {bool overwrite = false}) =>
        call(AudiobookExportOps.clip, 'book:b1', <String, Object?>{
          'out': path,
          'from': 0,
          'wait': true,
          if (overwrite) 'overwrite': true,
        });

    test('合成期间冒出同名文件：不覆盖，任务失败，结果留在草稿里', () async {
      final File target = File(out('c.mp4'));
      duringSynth = () => target.writeAsStringSync('someone else');
      final Map<Object?, Object?> r = await clip(target.path);
      expect(r['status'], 'failed');
      expect(target.readAsStringSync(), 'someone else');
      final File kept = Directory(p.dirname(target.path))
          .listSync()
          .whereType<File>()
          .singleWhere((File f) => f.path != target.path);
      expect(kept.readAsStringSync(), 'clip');
      expect('${r['error']}', contains(kept.path));
    });

    test('合成期间取消：不写出，也不留草稿', () async {
      duringSynth = () => registry.cancel(registry.activeFor('book:b1')!);
      final Map<Object?, Object?> r = await clip(out('c.mp4'));
      expect(r['status'], 'cancelled');
      expect(Directory(p.join(tmp.path, 'out')).listSync(), isEmpty);
    });

    test('用户自己的 <文件>.part 不受影响', () async {
      final File part = File(out('c.mp4.part'))..writeAsStringSync('mine');
      expect((await clip(out('c.mp4')))['status'], 'done');
      expect(part.readAsStringSync(), 'mine');
    });

    // 不分大小写的卷上 Own.mp4 与 own.mp4 是同一个文件；这里用目录链接造出同一情形：路径
    // 字符串不同、磁盘上同一个文件。
    test('换一种写法指向书自己的文件也拒绝', () async {
      final Directory real = Directory(p.join(tmp.path, 'real'))..createSync();
      final File own = File(p.join(real.path, 'own.mp4'))
        ..writeAsStringSync('a');
      final Link alias = Link(p.join(tmp.path, 'alias'))..createSync(real.path);
      await AudiobookRepository(
        db,
      ).replaceAudio(bookKey: 'b1', audioPaths: <String>[own.path]);
      await expectLater(
        () => clip(p.join(alias.path, 'own.mp4'), overwrite: true),
        _failure(422),
      );
      expect(own.readAsStringSync(), 'a');
      expect(synthCalls, isEmpty);
    });

    test('书库里别的书、视频的文件：带 overwrite 也拒绝', () async {
      final File other = File(p.join(tmp.path, 'other.mp4'))
        ..writeAsStringSync('o');
      await AudiobookRepository(
        db,
      ).replaceAudio(bookKey: 'plain', audioPaths: <String>[other.path]);
      final File video = File(p.join(tmp.path, 'video.mp4'))
        ..writeAsStringSync('v');
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'v1',
          title: 'v1',
          videoPath: rootRegistry.toStored(video.path),
        ),
      );
      // 多集视频：不是当前那一集的也登记着。
      final File episode2 = File(p.join(tmp.path, 'ep2.mp4'))
        ..writeAsStringSync('2');
      await db.upsertVideoBook(
        VideoBooksCompanion.insert(
          bookUid: 'v2',
          title: 'v2',
          videoPath: rootRegistry.toStored(p.join(tmp.path, 'ep1.mp4')),
          playlistJson: Value<List<StoredPlaylistEntry>?>(<StoredPlaylistEntry>[
            for (final String name in <String>['ep1.mp4', 'ep2.mp4'])
              StoredPlaylistEntry(
                title: name,
                path: rootRegistry.toStored(p.join(tmp.path, name)),
              ),
          ]),
        ),
      );
      for (final File f in <File>[other, video, episode2]) {
        await expectLater(
          () => clip(f.path, overwrite: true),
          _failure(422),
          reason: f.path,
        );
      }
      expect((other.readAsStringSync(), video.readAsStringSync()), ('o', 'v'));
    });

    test('写完才发现目标成了书库里的文件：不覆盖，结果留着并报出位置', () async {
      final File target = File(p.join(tmp.path, 'late.srt'))
        ..writeAsStringSync('old');
      bool registered = false;
      final CtlExportTarget export = await CtlExportTarget.resolve(
        raw: target.path,
        paramName: 'out',
        extension: '.srt',
        overwrite: true,
        sources: const <String>[],
        libraryFiles: () async => <String>[if (registered) target.path],
      );
      CtlFailure? failure;
      try {
        await export.publish((File draft) async {
          await draft.writeAsString('hours of work');
          registered = true;
        });
      } on CtlFailure catch (e) {
        failure = e;
      }
      expect(failure?.status, 422);
      final String draft = failure!.details!['draft']! as String;
      expect(failure.message, contains(draft));
      expect(File(draft).readAsStringSync(), 'hours of work');
      expect(target.readAsStringSync(), 'old');
    });
  });

  group('export-transcript', () {
    late File loose;

    Future<Map<Object?, Object?>> run(Map<String, Object?> args) => call(
      AudiobookExportOps.transcript,
      '',
      <String, Object?>{'out': out('t.srt'), ...args},
    );

    setUp(() {
      loose = File(p.join(tmp.path, 'loose.m4a'))..writeAsStringSync('raw');
      final File srt = File(p.join(tmp.path, 'job', 'transcript.srt'))
        ..createSync(recursive: true)
        ..writeAsStringSync('heard');
      transcript = (srtPath: srt.path, language: AsrLanguage.japanese);
      jobs = <AudiobookTranscribeJob>[
        AudiobookTranscribeJob(
          id: 'j1',
          title: 'loose',
          audioPaths: <String>[loose.path],
          createdAt: 1,
          updatedAt: 1,
          status: AudiobookTranscribeJobStatus.failed,
        ),
      ];
    });

    test('按音频文件、按任务都能导；有对齐版就用它', () async {
      final Map<Object?, Object?> r = await run(<String, Object?>{
        'audio': <String>[loose.path],
        'language': 'ja-JP',
      });
      expect((r['language'], r['aligned']), ('ja', false));
      expect(File(out('t.srt')).readAsStringSync(), 'heard');
      expect(transcriptQueries.single.$1, <String>[loose.path]);
      expect(transcriptQueries.single.$2, AsrLanguage.japanese);

      File(
        asrAlignedTranscriptPathFor(transcript!.srtPath),
      ).writeAsStringSync('aligned');
      await run(<String, Object?>{'job': 'j1', 'overwrite': true});
      expect(File(out('t.srt')).readAsStringSync(), 'aligned');
      expect(transcriptQueries.last, (jobs.single.audioPaths, null));
    });

    test('参数：恰给一样、绝对路径、认得的语言', () async {
      for (final Map<String, Object?> bad in <Map<String, Object?>>[
        <String, Object?>{},
        <String, Object?>{
          'job': 'j1',
          'audio': <String>[loose.path],
        },
        <String, Object?>{
          'audio': <String>['loose.m4a'],
        },
        <String, Object?>{'job': 'j1', 'language': 'xx'},
      ]) {
        await expectLater(() => run(bad), _failure(400), reason: '$bad');
      }
      expect(transcriptQueries, isEmpty);
    });

    test('没有任务 / 音频不在 / 没转完 404；不许写到音频与听写稿上', () async {
      await expectLater(
        () => run(<String, Object?>{'job': 'nope'}),
        _failure(404),
      );
      await expectLater(
        () => run(<String, Object?>{
          'audio': <String>[p.join(tmp.path, 'gone.m4a')],
        }),
        _failure(404),
      );
      await expectLater(
        () => run(<String, Object?>{
          'job': 'j1',
          'out': transcript!.srtPath,
          'overwrite': true,
        }),
        _failure(422),
      );
      expect(File(transcript!.srtPath).readAsStringSync(), 'heard');
      transcript = null;
      await expectLater(
        () => run(<String, Object?>{'job': 'j1'}),
        _failure(404),
      );
    });

    test('上锁的书：它的音频、挂到它上面的任务都与「没有」同一句话', () async {
      addTearDown(MediaLockSession.instance.resetForTest);
      Future<String?> message(Map<String, Object?> args) async {
        try {
          await run(args);
        } on CtlFailure catch (e) {
          expect(e.status, 404);
          return e.message;
        }
        fail('$args 应当 404');
      }

      await db.setMediaLocked(TagHostKind.epub, 'b1', true);
      final String own = p.join(tmp.path, 'src0.m4a');
      expect(
        await message(<String, Object?>{
          'audio': <String>[own],
        }),
        await message(<String, Object?>{
          'audio': <String>[p.join(tmp.path, 'gone.m4a')],
        }),
      );
      jobs = <AudiobookTranscribeJob>[
        for (final (String id, String? target, List<String> audio)
            in <(String, String?, List<String>)>[
              ('t', 'b1', <String>[loose.path]),
              ('a', null, <String>[own]),
            ])
          AudiobookTranscribeJob(
            id: id,
            title: id,
            audioPaths: audio,
            targetBookKey: target,
            createdAt: 1,
            updatedAt: 1,
          ),
      ];
      for (final AudiobookTranscribeJob job in jobs) {
        expect(
          await message(<String, Object?>{'job': job.id}),
          '没有这个转录任务：${job.id}',
        );
      }
      expect(transcriptQueries, isEmpty);
      MediaLockSession.instance.unlock();
      expect((await run(<String, Object?>{'job': 't'}))['bytes'], 5);
    });
  });

  test('书架模块关闭时书的导出不可用', () async {
    booksOn = false;
    await expectLater(
      () => call(AudiobookExportOps.cues, 'book:b1'),
      throwsA(isA<CtlFailure>()),
    );
  });
}
