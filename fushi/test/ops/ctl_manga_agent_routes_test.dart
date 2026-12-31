import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_annotate_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/manga/library/online_manga_library_entry.dart';
import 'package:fushi/src/media/manga/manga_ocr_background_job.dart';
import 'package:fushi/src/media/manga/manga_ocr_provider.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_engine.dart';
import 'package:fushi/src/media/manga/ocr/manga_ocr_job_registry.dart';
import 'package:fushi/src/models/app_model.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_manga_annotation_routes.dart';
import 'package:fushi/src/ops/ctl_manga_ocr_text_routes.dart';
import 'package:fushi/src/ops/ctl_tts_support.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/ai/ai_provider_config.dart';
import 'package:fushi_engine/foundation/engine_host_bindings.dart';
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/private_fingerprint.dart';
import 'package:fushi_engine/foundation/storage_area.dart';
import 'package:fushi_engine/foundation/file_set_commit.dart';
import 'package:fushi_engine/media/manga/manga_chapter_storage.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_ledger.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_runner.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_page_update.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_volume_gate.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/render/tts_render_queue.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

import '../helpers/memory_prefs.dart';
import '../helpers/setting_map_leak.dart';
import '../helpers/test_platform_services.dart';

/// 漫画里交给外部 AI 做的两组操作：取材 / 提交标注（`tts.manga.annotation.*`）与逐块读写
/// 识别文字（`library.ocr.blocks.*`）。落盘、签名换算、撤销都走真的。

/// 只覆盖漫画有声路由用到的 AppModel 面：库、数据目录、模块门、只读态。
class _Model extends AppModel {
  _Model(this._db, this._dir) : super(testPlatformServices()) {
    wirePreferencesForTesting(fixedTestPrefs());
  }

  final FushiDatabase _db;
  final Directory _dir;
  final Set<ModuleId> disabled = <ModuleId>{};

  @override
  FushiDatabase get database => _db;

  @override
  Directory get databaseDirectory => _dir;

  @override
  void wirePreferencesForTesting(PreferencesRepository prefsRepo) =>
      super.wirePreferencesForTesting(
        prefsRepo is _ModelPrefs ? prefsRepo : _ModelPrefs(prefsRepo, this),
      );
}

/// [_Model] 覆写的偏好 getter，其余读写落到当下接着的那份偏好上。
class _ModelPrefs extends PreferencesRepository {
  _ModelPrefs(super.base, this._app) : super.sharing();

  final _Model _app;

  @override
  bool moduleEnabled(ModuleId module) => !_app.disabled.contains(module);
}

class _Ref implements WidgetRef {
  _Ref(this.model, this.registry);
  final AppModel model;
  final MangaOcrJobRegistry registry;

  @override
  T read<T>(ProviderListenable<T> provider) {
    if (identical(provider, appProvider)) return model as T;
    if (identical(provider, preferencesRepositoryProvider)) {
      return model.prefsRepo as T;
    }
    if (identical(provider, mangaOcrJobRegistryProvider)) return registry as T;
    throw UnsupportedError('Unexpected provider: $provider');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('测试不该用到 ${invocation.memberName}');
}

class _IdleRunner implements TtsRenderRunner {
  @override
  Future<({bool verified, List<TtsRenderFlag> flags})> run(
    TtsRenderJob job, {
    required TtsRenderProgress onProgress,
    required TtsRenderCancelToken cancel,
  }) => throw UnsupportedError('no render in this test');
}

Map<String, Object?> _block(String text, {int top = 0}) => <String, Object?>{
  'box': <int>[0, top, 40, top + 90],
  'vertical': true,
  'font_size': 12,
  'lines': <String>[text],
  'confidence': 0.5,
};

final AiProviderConfig _provider = AiProviderConfig(
  id: 'p1',
  presetId: 'openai',
  name: 'Test',
  baseUrl: Uri.parse('https://example.invalid'),
);

typedef _Json = Map<String, Object?>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String bookKey = 'vol-1';
  const String wire = 'book:vol-1';

  late FushiDatabase db;
  late Directory tmp;
  late File json;
  late _Model model;
  late MangaOcrJobRegistry registry;
  late MangaAnnotateTasks tasks;
  late Completer<void> annotating;
  late TtsRenderQueue queue;
  late Map<String, FushiOp> ops;

  /// 三页：两块、无字、一块。[engine] 为 null = 像 mokuro 导入那样按内容算签名。
  void writeVolume({String? engine}) {
    json.writeAsStringSync(
      jsonEncode(<String, Object?>{
        if (engine != null)
          'ocr': <String, Object?>{
            'engine': 'test',
            'engine_signature': engine,
            'schema_version': 1,
          },
        'pages': <Object?>[
          <String, Object?>{
            'url': 'images/p0.png',
            'width': 100,
            'height': 200,
            'blocks': <Object?>[_block('おはよラ'), _block('元気？', top: 100)],
          },
          <String, Object?>{
            'url': 'images/p1.png',
            'width': 100,
            'height': 200,
            'blocks': <Object?>[],
          },
          <String, Object?>{
            'url': 'images/p2.png',
            'width': 100,
            'height': 200,
            'blocks': <Object?>[_block('やあ')],
          },
        ],
      }),
    );
  }

  setUp(() async {
    SettingMap.debugOverride = SettingMap.empty;
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    tmp = await Directory.systemTemp.createTemp('ctl_manga_agent_');
    enginePaths = FixedEnginePaths(documents: tmp, support: tmp, temp: tmp);
    mangaAudioVolumeGate = SoleMangaAudioVolumeGate();
    model = _Model(db, tmp);
    final PreferencesRepository prefs = PreferencesRepository(db);
    await prefs.loadFromDb();
    model.wirePreferencesForTesting(prefs);
    final Directory volume = Directory(p.join(tmp.path, 'vol'))..createSync();
    Directory(p.join(volume.path, 'images')).createSync();
    json = File(p.join(volume.path, 'manga.json'));
    writeVolume(engine: 'sig-1');
    for (int i = 0; i < 3; i++) {
      File(
        p.join(volume.path, 'images', 'p$i.png'),
      ).writeAsBytesSync(img.encodePng(img.Image(width: 100, height: 200)));
    }
    await db.insertEpubBook(
      EpubBooksCompanion.insert(
        bookKey: bookKey,
        title: '第1巻',
        epubPath: 'manga.json',
        extractDir: rootRegistry.toStored(volume.path),
        chapterCount: 3,
        chaptersJson: '[]',
        importedAt: 1000,
        format: const Value<String>('manga'),
      ),
    );
    registry = MangaOcrJobRegistry();
    annotating = Completer<void>();
    tasks = MangaAnnotateTasks(
      runner: (_, _, _) async {
        await annotating.future;
        return const MangaAnnotateRunSummary(
          annotatedPages: <int>[],
          failedPages: <int>[],
          rejectedLines: 0,
          reviewedLines: 0,
        );
      },
    );
    queue = TtsRenderQueue(
      store: File(p.join(tmp.path, 'jobs.json')),
      workRoot: Directory(p.join(tmp.path, 'work')),
      runner: _IdleRunner(),
    );
    final OpContext context = OpContext(ref: _Ref(model, registry));
    debugOverrideTtsCtlDeps(
      context,
      TtsCtlDeps(
        app: () => model,
        annotateTasks: () => tasks,
        renderQueue: () => queue,
        provider: () => null,
        hasUploadConsent: () async => false,
        recordUploadConsent: () async {},
        voices: () => const <TtsVoicePreset>[],
        activeVoice: () => null,
        regenerate: (_, {required lineId, required seed, required voice}) =>
            throw UnsupportedError('no render in this test'),
        stopPlayback: (List<String> keys) async {},
        localAudioBackend: () => throw UnsupportedError('no backend'),
        packageTasks: MangaAudioPackageTasks.new,
        annotationImageCache: () async =>
            Directory(p.join(tmp.path, 'page_cache')),
      ),
    );
    ops = <String, FushiOp>{
      for (final FushiOp op in <FushiOp>[
        ...buildMangaAnnotationOps(context),
        ...buildMangaOcrTextOps(context),
      ])
        op.id: op,
    };
  });

  tearDown(() async {
    if (!annotating.isCompleted) annotating.complete();
    for (final MangaAnnotateTask t in tasks.running) {
      await t.finished;
    }
    await registry.cancelAll();
    await queue.close();
    MangaAudioPageUpdates.debugForgetPending();
    await db.close();
    SettingMap.debugOverride = null;
    PrivateFingerprint.debugForget();
    enginePaths = const UninstalledEnginePaths();
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException {
      // Windows 句柄释放滞后。
    }
  });

  CtlCall callOf(FushiOp op, _Json args) => CtlCall(
    method: op.route.method,
    path: op.route.pattern,
    params: op.route.pattern.contains(':key')
        ? const <String, String>{'key': wire}
        : const <String, String>{},
    query: op.route.method == 'GET'
        ? args.map((String k, Object? v) => MapEntry(k, '$v'))
        : const <String, String>{},
    body: op.route.method == 'GET' ? const <String, Object?>{} : args,
  );

  Future<_Json> read(
    String id, [
    _Json args = const <String, Object?>{},
  ]) async =>
      jsonDecode(
            jsonEncode(await ops[id]!.route.invoke(callOf(ops[id]!, args))),
          )
          as _Json;

  /// 执行一次写操作，撤销载荷经 JSON 往返（同操作记录表）。
  Future<(_Json, Future<OpUndoOutcome> Function())> write(
    String id,
    _Json args,
  ) async {
    final FushiOp op = ops[id]!;
    final OpArgs call = op.parse(callOf(op, args));
    final Object? result = await op.route.invoke(call);
    final OpUndoRecord record = op.undo!.record(
      call,
      const <String, Object?>{},
      result,
    );
    final _Json payload = jsonDecode(jsonEncode(record.payload)) as _Json;
    return (
      jsonDecode(jsonEncode(result)) as _Json,
      () => op.undo!.revert(payload),
    );
  }

  Matcher failure(int status) => throwsA(
    isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', status),
  );
  List<_Json> pagesOf(_Json r) => (r['pages']! as List<Object?>).cast<_Json>();
  Future<MangaAudioScript> script() =>
      mangaAudioScriptStoreFor(model).load(bookKey);
  MokuroPayload payload() => parseMangaJson(json.readAsStringSync());
  String textAt(int page, int block) =>
      payload().images[page].blocks[block].lines.join();

  const String input = 'tts.manga.annotation.input';
  const String submit = 'tts.manga.annotation.submit';
  const String get = 'library.ocr.blocks.get';
  const String set = 'library.ocr.blocks.set';

  Future<Map<int, String>> revisions() async => <int, String>{
    for (final _Json page in pagesOf(
      await read(get, <String, Object?>{'key': wire}),
    ))
      page['page']! as int: page['revision']! as String,
  };

  group('外部 AI 标注', () {
    test('取材：与发给服务商的同一份提示词，默认给还没标的有字页，页图是本机文件', () async {
      final _Json r = await read(input);
      expect(r['stale'], isFalse);
      expect(r['pageCount'], 3);
      expect(pagesOf(r).map((_Json e) => e['page']), <int>[1, 3]);
      final _Json first = pagesOf(r).first;
      expect(
        p.equals(
          first['image']! as String,
          p.join(tmp.path, 'vol', 'images', 'p0.png'),
        ),
        isTrue,
      );
      expect(first['prompt'], contains('[page 1 of 3'));
      expect(first['prompt'], contains('おはよラ'));
      expect((first['blocks']! as List<Object?>).last, <String, Object?>{
        'index': 1,
        'box': <int>[0, 100, 40, 190],
        'vertical': true,
        'text': '元気？',
      });
      expect((r['instructions']! as _Json)['page'], kMangaPageSystemPrompt);
      expect((r['instructions']! as _Json)['roster'], kMangaRosterSystemPrompt);
      expect((r['roster']! as _Json)['images'], isNotEmpty);

      final _Json one = await read(input, <String, Object?>{
        'pages': '1-3',
        'limit': 1,
        'roster': 'false',
      });
      expect(pagesOf(one), hasLength(1));
      expect(one['remaining'], <int>[2, 3]);
      expect(one.containsKey('roster'), isFalse);
      await expectLater(
        read(input, <String, Object?>{'limit': 51}),
        failure(400),
      );
    });

    test('要遮盖的词：文字给占位符，页图重绘后放进缓存目录', () async {
      SettingMap.debugOverride = SettingMap.parse(
        'id\tsource\treplacement\nWORD\tやあ\t表示',
      );
      final _Json page = pagesOf(await read(input)).last;
      expect(page['prompt'], contains('[[SETTING_WORD]]'));
      expect(page['prompt'], isNot(contains('やあ')));
      expect(
        ((page['blocks']! as List<Object?>).single! as _Json)['text'],
        '[[SETTING_WORD]]',
      );
      final String? image = page['image'] as String?;
      if (image != null) {
        expect(p.isWithin(p.join(tmp.path, 'page_cache'), image), isTrue);
      }
      // 指纹认的是原文，光有原文算不出来：重启后不变，换了本机密钥就变。
      Future<Object?> revision() async =>
          pagesOf(await read(input)).last['revision'];
      PrivateFingerprint.debugForget();
      expect(await revision(), page['revision']);
      File(
        EngineStorageArea.privateFingerprintKey.pathUnder(tmp.path),
      ).deleteSync();
      PrivateFingerprint.debugForget();
      expect(await revision(), isNot(page['revision']));
    });

    test('提交：同一套校验，丢弃的行带原因；撤销整份还原', () async {
      final _Json material = await read(input);
      final _Json args = <String, Object?>{
        'roster': <String, Object?>{
          'characters': <Object?>[
            <String, Object?>{'name': '太郎', 'gender': 'male'},
          ],
        },
        'pages': <Object?>[
          <String, Object?>{
            'page': 1,
            'revision': pagesOf(material)[0]['revision'],
            'lines': <Object?>[
              <String, Object?>{
                'b': <int>[0],
                's': '太郎',
                'k': 'spoken',
              },
              <String, Object?>{
                'b': <int>[7],
                's': '太郎',
                'k': 'spoken',
              },
            ],
          },
          <String, Object?>{
            'page': 3,
            'revision': pagesOf(material)[1]['revision'],
            'lines': 'nope',
          },
        ],
      };
      final (_Json dry, _) = await write(submit, <String, Object?>{
        ...args,
        'dryRun': true,
      });
      expect(dry['saved'], isFalse);
      expect((await script()).lines, isEmpty);

      final (_Json r, Future<OpUndoOutcome> Function() undo) = await write(
        submit,
        args,
      );
      expect(r['saved'], isTrue);
      expect((r['roster']! as _Json)['characters'], 1);
      expect(pagesOf(r)[0]['lines'], 1);
      final _Json dropped =
          (pagesOf(r)[0]['dropped']! as List<Object?>).single! as _Json;
      expect(dropped['index'], 1);
      expect(dropped['reason'], isNotEmpty);
      expect(pagesOf(r)[1]['landed'], isFalse);
      expect((await script()).lines.single.speaker, '太郎');
      expect((await script()).annotatedPages, <int>{0, 1});
      // 标过的不再默认给出，已有标注随页一起给。
      expect(pagesOf(await read(input)).map((_Json e) => e['page']), <int>[3]);
      expect(
        pagesOf(
          await read(input, <String, Object?>{'pages': '1'}),
        ).single['lines'],
        <Object?>[
          <String, Object?>{
            'b': <int>[0],
            's': '太郎',
            'k': 'spoken',
            'text': 'おはよラ',
          },
        ],
      );

      expect((await undo()).status, OpUndoStatus.done);
      expect((await script()).lines, isEmpty);
    });

    test('提交之后演出稿又改过：撤销不覆盖', () async {
      final String revision =
          pagesOf(await read(input)).last['revision']! as String;
      final (_, Future<OpUndoOutcome> Function() undo) = await write(
        submit,
        <String, Object?>{
          'pages': <Object?>[
            <String, Object?>{
              'page': 3,
              'revision': revision,
              'lines': <Object?>[
                <String, Object?>{
                  'b': <int>[0],
                  's': 'NARRATOR',
                  'k': 'narration',
                },
              ],
            },
          ],
        },
      );
      final MangaAudioScript edited = await script();
      edited.lines.clear();
      await mangaAudioScriptStoreFor(model).save(bookKey, edited);
      expect((await undo()).status, OpUndoStatus.superseded);
    });

    _Json narration(Object? revision, {int page = 1, int block = 0}) =>
        <String, Object?>{
          'page': page,
          'revision': revision,
          'lines': <Object?>[
            <String, Object?>{
              'b': <int>[block],
              's': 'NARRATOR',
              'k': 'narration',
            },
          ],
        };
    Future<Object?> revisionOf(int page) async => pagesOf(
      await read(input, <String, Object?>{'pages': '$page'}),
    ).single['revision'];

    test('取材之后用户删掉 / 改过那一页的标注：旧提交 409，删掉的行不会回来；别的页照收', () async {
      await write(submit, <String, Object?>{
        'pages': <Object?>[narration(await revisionOf(1))],
      });
      final Object? first = await revisionOf(1);
      final Object? third = await revisionOf(3);
      final MangaAudioScript edited = await script();
      edited.lines.clear();
      await mangaAudioScriptStoreFor(model).save(bookKey, edited);
      for (final bool dryRun in <bool>[true, false]) {
        await expectLater(
          write(submit, <String, Object?>{
            'pages': <Object?>[narration(third, page: 3), narration(first)],
            'dryRun': dryRun,
          }),
          failure(409),
        );
      }
      expect((await script()).lines, isEmpty, reason: '同批的别页也没写');
      await write(submit, <String, Object?>{
        'pages': <Object?>[narration(third, page: 3)],
      });
      expect((await script()).lines.single.page, 2);
    });

    test('OCR 变过、旧标注已过期：照取材时给的修订号能交，不因清掉旧标注而对不上', () async {
      await write(submit, <String, Object?>{
        'pages': <Object?>[narration(await revisionOf(1))],
      });
      writeVolume(engine: 'sig-2');
      final (_Json r, _) = await write(submit, <String, Object?>{
        'pages': <Object?>[narration(await revisionOf(1), block: 1)],
      });
      expect(r['reset'], isTrue);
      expect((await script()).lines.single.blocks, <int>[1]);
    });

    /// 第 1 页记过一次标注失败，再由外部 AI 标好：撤销要同时放回演出稿与账本。
    Future<Future<OpUndoOutcome> Function()> annotatedAfterFailure() async {
      final MangaAnnotationLedger ledger = MangaAnnotationLedger()
        ..recordFailure(
          stage: MangaAnnotateStage.page,
          page: 0,
          providerId: 'p',
          model: 'm',
          code: 'network',
        );
      await mangaAnnotationLedgerStoreFor(model).save(bookKey, ledger);
      final (_, Future<OpUndoOutcome> Function() undo) = await write(
        submit,
        <String, Object?>{
          'pages': <Object?>[narration(await revisionOf(1))],
        },
      );
      expect(
        (await mangaAnnotationLedgerStoreFor(model).load(bookKey)).isEmpty,
        isTrue,
      );
      return undo;
    }

    Future<void> expectRestored() async {
      expect((await script()).lines, isEmpty);
      expect(
        (await mangaAnnotationLedgerStoreFor(model).load(bookKey)).isEmpty,
        isFalse,
      );
    }

    test('撤销写到一半失败：再撤一次仍能全部放回', () async {
      final Future<OpUndoOutcome> Function() undo =
          await annotatedAfterFailure();
      // 账本的临时文件名被一个目录占着：演出稿写完之后才失败。
      final Directory blocked = Directory(
        '${mangaAnnotationLedgerStoreFor(model).fileFor(bookKey).path}.tmp',
      )..createSync();
      final OpUndoOutcome first = await undo();
      blocked.deleteSync();
      if (first.status != OpUndoStatus.done) {
        expect((await undo()).status, OpUndoStatus.done);
      }
      await expectRestored();
    });

    /// [run] 换到第 [step] 份文件之前断电。
    Future<void> cutPower(int step, Future<Object?> Function() run) async {
      int seen = 0;
      FileSetCommit.debugBeforeReplace = (String _) {
        if (seen++ == step) throw StateError('power cut');
      };
      addTearDown(() => FileSetCommit.debugBeforeReplace = null);
      await expectLater(run(), throwsStateError);
      expect(seen, step + 1);
      FileSetCommit.debugBeforeReplace = null;
    }

    for (int step = 0; step < 2; step++) {
      test('撤销写到第 $step 份文件时断电：再读时两份都放回了，再撤一次报已完成', () async {
        final Future<OpUndoOutcome> Function() undo =
            await annotatedAfterFailure();
        await cutPower(step, undo);
        await expectRestored();
        expect((await undo()).status, OpUndoStatus.done);
        await expectRestored();
      });

      test('标注落地写到第 $step 份文件时断电：再读时演出稿与账本一起落地', () async {
        final Future<OpUndoOutcome> Function() undo =
            await annotatedAfterFailure();
        expect((await undo()).status, OpUndoStatus.done);
        await expectRestored();
        final Object? revision = await revisionOf(1);
        await cutPower(
          step,
          () => write(submit, <String, Object?>{
            'pages': <Object?>[narration(revision)],
          }),
        );
        expect((await script()).annotatedPages, <int>{0, 1});
        expect(
          (await mangaAnnotationLedgerStoreFor(model).load(bookKey)).isEmpty,
          isTrue,
        );
      });
    }

    test('缺 revision 400、对不上 409、什么都没交 400、正在标注 409', () async {
      _Json pages(Object? revision) => <String, Object?>{
        'pages': <Object?>[
          <String, Object?>{
            'page': 1,
            'revision': ?revision,
            'lines': <Object?>[],
          },
        ],
      };
      await expectLater(write(submit, pages(null)), failure(400));
      await expectLater(write(submit, pages('old')), failure(409));
      await expectLater(write(submit, const <String, Object?>{}), failure(400));
      tasks.start(
        MangaAnnotateRequest.annotate(bookKey: bookKey, provider: _provider),
      );
      await expectLater(
        write(submit, pages(pagesOf(await read(input)).first['revision'])),
        failure(409),
      );
      model.disabled.add(ModuleId.manga);
      await expectLater(read(input), failure(422));
    });
  });

  group('换词表遮住的词', () {
    /// 第 1 页第一块写着原词。
    void writeSecret(List<String> lines) {
      final Map<String, Object?> doc =
          jsonDecode(json.readAsStringSync()) as Map<String, Object?>;
      final Map<String, Object?> page =
          (doc['pages']! as List<Object?>).first! as Map<String, Object?>;
      ((page['blocks']! as List<Object?>).first!
              as Map<String, Object?>)['lines'] =
          lines;
      json.writeAsStringSync(jsonEncode(doc));
    }

    test('提交标注：占位标记放进每个字段（含超长、连字），响应与随后读取都不露原词', () async {
      SettingMap.debugOverride = leakSettingMap();
      writeSecret(<String>[kLeakSecret]);
      final List<String> leaks = <String>[];
      Future<void> check(String where, _Json args) async {
        for (final bool dryRun in <bool>[true, false]) {
          final String shown = await visibleOf(() async {
            final Object? revision = pagesOf(
              await read(input, <String, Object?>{'pages': '1'}),
            ).single['revision'];
            return (await write(
              submit,
              <String, Object?>{
                ...args,
                if (args['page'] case final _Json page)
                  'pages': <Object?>[
                    <String, Object?>{'page': 1, 'revision': revision, ...page},
                  ],
                'dryRun': dryRun,
              }..remove('page'),
            )).$1;
          }, jsonEncode);
          final String after = jsonEncode(
            await read(input, <String, Object?>{
              'pages': '1,3',
              'roster': 'true',
            }),
          );
          for (final (String side, String text) in <(String, String)>[
            ('响应', shown),
            ('读取', after),
          ]) {
            if (leakedIn(text).isNotEmpty) {
              leaks.add('$where dryRun=$dryRun $side：${leakedIn(text)}');
            }
          }
        }
      }

      for (final (int i, String text) in kLeakTexts.indexed) {
        for (final String field in <String>[
          'b',
          's',
          'k',
          'p',
          'beat',
          'e',
          'ei',
          'tone',
          'say',
          'fix',
          'c',
          text,
        ]) {
          await check('lines.$field#$i', <String, Object?>{
            'page': <String, Object?>{
              'lines': <Object?>[
                <String, Object?>{
                  'b': <int>[0],
                  's': 'NARRATOR',
                  'k': 'narration',
                  field: switch (field) {
                    'b' => <Object?>[text],
                    'fix' => <String, Object?>{'0': text},
                    _ => text,
                  },
                },
              ],
            },
          });
        }
        for (final String field in <String>[
          'name',
          'aliases',
          'gender',
          'age',
          'desc',
        ]) {
          final Map<String, Object?> character = <String, Object?>{
            'name': '太郎',
            field: field == 'aliases' ? <String>[text] : text,
          };
          await check('roster.$field#$i', <String, Object?>{
            'roster': <String, Object?>{
              'characters': <Object?>[character],
            },
          });
          await check('new.$field#$i', <String, Object?>{
            'page': <String, Object?>{
              'lines': <Object?>[],
              'new': <Object?>[character],
            },
          });
        }
      }
      expect(leaks, isEmpty, reason: leaks.join('\n'));
      // 上面不是空跑：语气真的写进去；超长的截在原词之前，不留半个词。
      for (final (String tone, String kept) in <(String, String)>[
        (kLeakTexts[3], kLeakTexts[3].replaceAll(kLeakMarker, kLeakSecret)),
        (kLeakTexts[4], kLeakTexts[4].replaceAll(kLeakMarker, '')),
      ]) {
        await check('tone', <String, Object?>{
          'page': <String, Object?>{
            'lines': <Object?>[
              <String, Object?>{
                'b': <int>[0],
                's': 'NARRATOR',
                'k': 'narration',
                'tone': tone,
              },
              <String, Object?>{
                'b': <int>[1],
                's': 'NARRATOR',
                'k': 'narration',
              },
            ],
          },
        });
        expect(
          (await script()).lines.map((MangaScriptLine l) => l.tone),
          contains(kept),
        );
      }
    });

    test('识别文字：读到占位标记、不给页图；写回守恒并落原词，响应不露原词', () async {
      SettingMap.debugOverride = leakSettingMap();
      // 词跨行印着也要认得出。
      writeSecret(<String>[
        'あ${kLeakSecret.substring(0, 2)}',
        '${kLeakSecret.substring(2)}ラ',
      ]);
      await (db.update(
        db.epubBooks,
      )..where(($EpubBooksTable t) => t.bookKey.equals(bookKey))).write(
        const EpubBooksCompanion(title: Value<String>('あ$kLeakSecret 第1巻')),
      );
      final _Json whole = await read(get, <String, Object?>{'key': wire});
      expect(whole['title'], 'あ$kLeakMarker 第1巻');
      expect(leakedIn(jsonEncode(whole)), isEmpty);
      final _Json first = pagesOf(whole).first;
      expect(leakedIn(jsonEncode(first)), isEmpty);
      expect(first['textOnly'], isTrue);
      expect(first.containsKey('image'), isFalse);
      expect(
        ((first['blocks']! as List<Object?>).first! as _Json)['text'],
        'あ$kLeakMarkerラ',
      );
      Future<_Json> set0(String text, {bool dryRun = false}) async {
        final (_Json r, _) = await write(set, <String, Object?>{
          'key': wire,
          'dryRun': dryRun,
          'pages': <Object?>[
            <String, Object?>{
              'page': 1,
              'revision': (await revisions())[1],
              'blocks': <Object?>[
                <String, Object?>{'index': 0, 'text': text},
              ],
            },
          ],
        });
        return r;
      }

      String? reason(_Json r) =>
          ((pagesOf(r).single['rejected']! as List<Object?>).firstOrNull
                  as _Json?)?['reason']
              as String?;
      for (final String text in <String>[
        'あ',
        '$kLeakMarker$kLeakMarker',
        'ん$kLeakMarker',
        '[[SETTING_NOPE]]',
        ...kLeakTexts,
      ]) {
        final _Json r = await set0(text, dryRun: true);
        expect(leakedIn(jsonEncode(r)), isEmpty, reason: text);
      }
      expect(reason(await set0('あ', dryRun: true)), 'markerMismatch');
      expect(reason(await set0('ん$kLeakMarker')), 'markerMismatch');
      final _Json r = await set0('あ$kLeakMarkerう');
      expect(r['changed'], 1);
      expect(leakedIn(jsonEncode(r)), isEmpty);
      expect(textAt(0, 0), 'あ$kLeakSecretう');
      expect(
        leakedIn(jsonEncode(await read(get, <String, Object?>{'key': wire}))),
        isEmpty,
      );
    });
  });

  group('逐块读写识别文字', () {
    _Json edit(Map<int, String> revisions, Map<int, String> texts) =>
        <String, Object?>{
          'key': wire,
          'pages': <Object?>[
            <String, Object?>{
              'page': 1,
              'revision': revisions[1],
              'blocks': <Object?>[
                for (final MapEntry<int, String> e in texts.entries)
                  <String, Object?>{'index': e.key, 'text': e.value},
              ],
            },
          ],
        };

    test('读：块、置信度、页图、修订号，可按页取', () async {
      final _Json r = await read(get, <String, Object?>{
        'key': wire,
        'pages': '1,3',
        'limit': 1,
      });
      expect(r['remaining'], <int>[3]);
      expect(r['recognizing'], isFalse);
      final _Json page = pagesOf(r).single;
      expect(File(page['image']! as String).existsSync(), isTrue);
      expect(
        (page['blocks']! as List<Object?>).first,
        allOf(
          containsPair('text', 'おはよラ'),
          containsPair('confidence', 0.5),
          containsPair('index', 0),
        ),
      );
      await expectLater(
        read(get, <String, Object?>{'key': 'book:nope'}),
        failure(404),
      );
    });

    test('写：过校验的落盘并通知阅读器，试运行不落；撤销还原', () async {
      final List<String> notified = <String>[];
      final StreamSubscription<String> sub = registry.textEdits.listen(
        notified.add,
      );
      addTearDown(sub.cancel);
      final _Json args = edit(await revisions(), <int, String>{
        0: 'おはよう',
        1: ' ',
      });
      final (_Json dry, _) = await write(set, <String, Object?>{
        ...args,
        'dryRun': true,
      });
      expect(dry['changed'], 1);
      expect(textAt(0, 0), 'おはよラ');

      final (_Json r, Future<OpUndoOutcome> Function() undo) = await write(
        set,
        args,
      );
      expect(textAt(0, 0), 'おはよう');
      expect(payload().images[0].blocks[0].aiRecognized, isTrue);
      final _Json page = pagesOf(r).single;
      expect(
        ((page['rejected']! as List<Object?>).single! as _Json)['reason'],
        'empty',
      );
      expect(page['revision'], (await revisions())[1]);
      await pumpEventQueue();
      expect(notified, hasLength(1));

      expect((await undo()).status, OpUndoStatus.done);
      expect(textAt(0, 0), 'おはよラ');
      expect(payload().images[0].blocks[0].aiRecognized, isFalse);
    });

    test('之后那一页又变过：撤销不覆盖；旧修订号提交 409', () async {
      final Map<int, String> old = await revisions();
      final (_, Future<OpUndoOutcome> Function() undo) = await write(
        set,
        edit(old, <int, String>{0: 'おはよう'}),
      );
      await expectLater(
        write(set, edit(old, <int, String>{0: 'おはよお'})),
        failure(409),
      );
      await write(set, edit(await revisions(), <int, String>{1: '元気!'}));
      expect((await undo()).status, OpUndoStatus.superseded);
      expect(textAt(0, 0), 'おはよう');
      expect(textAt(0, 1), '元気!');
    });

    test('正在识别 409，试运行也一样；撤销报失败', () async {
      final _Json args = edit(await revisions(), <int, String>{0: 'おはよう'});
      final (_, Future<OpUndoOutcome> Function() undo) = await write(set, args);
      final StreamController<MangaOcrBackgroundEvent> events =
          StreamController<MangaOcrBackgroundEvent>();
      registry.start(
        job: MangaOcrBackgroundJob(
          bookKey: bookKey,
          managedDirectory: json.parent.path,
          engine: MangaOcrEngineId.localOnnx,
          events: events.stream,
        ),
        mangaJsonPath: json.path,
      );
      final _Json next = edit(await revisions(), <int, String>{1: '元気!'});
      await expectLater(write(set, next), failure(409));
      expect((await undo()).status, OpUndoStatus.failed);
      expect(textAt(0, 0), 'おはよう');
    });

    test('按内容算签名的卷：演出稿不因改字过期，列出音频还是旧字的句子；撤销后同样有效', () async {
      writeVolume();
      final String old = mangaPayloadOcrSignature(payload());
      await mangaAudioScriptStoreFor(model).save(
        bookKey,
        MangaAudioScript(
          engineSignature: old,
          lines: <MangaScriptLine>[
            MangaScriptLine(
              page: 0,
              blocks: const <int>[0],
              speaker: kTtsNarrator,
              kind: CastLineKind.narration,
            ),
            MangaScriptLine(
              page: 0,
              blocks: const <int>[1],
              speaker: kTtsNarrator,
              kind: CastLineKind.narration,
              textFixes: const <int, String>{1: '元気か'},
            ),
          ],
          annotatedPages: <int>{0},
        ),
      );
      final File manifest = mangaRenderManifestFile(model, bookKey);
      await manifest.parent.create(recursive: true);
      await MangaRenderManifest(
        pageCount: 3,
        engineSignature: old,
        lines: const <MangaRenderedLine>[
          MangaRenderedLine(
            lineId: 'p0b0',
            page: 0,
            blocks: <int>[0],
            speaker: kTtsNarrator,
            kind: CastLineKind.narration,
            beatMs: 0,
            file: 'p0b0.m4a',
            durationMs: 1000,
            text: 'おはよラ',
          ),
        ],
      ).save(manifest);

      final (_Json r, Future<OpUndoOutcome> Function() undo) = await write(
        set,
        edit(await revisions(), <int, String>{0: 'おはよう', 1: '元気!'}),
      );
      expect(
        (r['outdatedAudio']! as List<Object?>).single,
        allOf(containsPair('line', 'p0b0'), containsPair('text', 'おはよう')),
      );
      expect(r['overriddenInScript'], hasLength(1));
      final String now = mangaPayloadOcrSignature(payload());
      expect(now, isNot(old));
      expect((await script()).freshness(now), MangaScriptFreshness.upToDate);
      expect((await script()).lines, hasLength(2));
      expect((await MangaRenderManifest.load(manifest))!.engineSignature, now);

      expect((await undo()).status, OpUndoStatus.done);
      expect(mangaPayloadOcrSignature(payload()), old);
      expect((await script()).freshness(old), MangaScriptFreshness.upToDate);
    });

    test('在线作品：要给第几章（旧到新数），没下载的 404；下载好的照样读写撤销', () async {
      final Directory book = Directory(p.join(tmp.path, 'online'))
        ..createSync();
      OnlineMangaChapter chapter(String key) => OnlineMangaChapter(
        key: key,
        name: key,
        raw: const <String, Object?>{},
      );
      final OnlineMangaLibraryEntry entry = OnlineMangaLibraryEntry(
        runtime: OnlineMangaRuntimeKind.mihon,
        extensionPackage: 'pkg',
        sourceId: 's',
        series: const OnlineMangaSeries(
          key: 'x',
          title: 'Series',
          raw: <String, Object?>{},
        ),
        // 源给的是新到旧。
        chapters: <OnlineMangaChapter>[chapter('c2'), chapter('c1')],
      );
      await db.insertEpubBook(
        EpubBooksCompanion.insert(
          bookKey: 'online',
          title: 'Series',
          epubPath: 'manga.json',
          extractDir: rootRegistry.toStored(book.path),
          chapterCount: 2,
          chaptersJson: '[]',
          importedAt: 1000,
          format: const Value<String>('manga'),
          sourceMetadata: Value<String?>(entry.encode()),
        ),
      );
      final Directory first = mangaChapterDirectory(book.path, 'c1')
        ..createSync(recursive: true);
      final File chapterJson = json.copySync(p.join(first.path, 'manga.json'));
      const _Json key = <String, Object?>{'key': 'book:online'};
      await expectLater(read(get, key), failure(400));
      await expectLater(
        read(get, <String, Object?>{...key, 'chapter': 3}),
        failure(400),
      );
      await expectLater(
        read(get, <String, Object?>{...key, 'chapter': 2}),
        failure(404),
      );
      final _Json r = await read(get, <String, Object?>{...key, 'chapter': 1});
      expect(r['chapter'], 1);
      final (_, Future<OpUndoOutcome> Function() undo) = await write(
        set,
        <String, Object?>{
          ...key,
          'chapter': 1,
          'pages': <Object?>[
            <String, Object?>{
              'page': 1,
              'revision': pagesOf(r).first['revision'],
              'blocks': <Object?>[
                <String, Object?>{'index': 0, 'text': 'おはよう'},
              ],
            },
          ],
        },
      );
      String text() => parseMangaJson(
        chapterJson.readAsStringSync(),
      ).images[0].blocks[0].lines.single;
      expect(text(), 'おはよう');
      expect((await undo()).status, OpUndoStatus.done);
      expect(text(), 'おはよラ');
    });
  });
}
