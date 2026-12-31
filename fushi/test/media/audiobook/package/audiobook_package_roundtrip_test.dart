import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/package/audiobook_package_export.dart';
import 'package:fushi/src/media/audiobook/package/audiobook_package_import.dart';
import 'package:fushi/src/media/audiobook/tts/cast/series_cast_resolver.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_ai_editing.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatars.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_actions.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/package/media_package_io.dart';
import 'package:fushi/src/models/audiobook_session_host.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_package_tasks.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi/src/ops/ctl_audiobook_package_routes.dart';
import 'package:fushi/src/ops/op_context.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/tts/cast/cast_avatar.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/package/audiobook_package.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

class _Session implements AudiobookSession {
  /// 还要失败几次（模拟落库与回滚途中出错）。
  int failures = 0;

  @override
  Future<void> stopIfPlayingAny(Iterable<String> bookKeys) async {
    if (failures > 0) {
      failures--;
      throw StateError('session');
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SessionHost implements AudiobookSessionHost {
  @override
  final _Session audiobookSession = _Session();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 一台设备：自己的库、偏好与各个目录。
class _Device implements AudioProductionHost {
  _Device(this.root);

  final Directory root;

  @override
  late final FushiDatabase database = FushiDatabase.forTesting(
    NativeDatabase.memory(
      setup: (raw) => raw.createFunction(
        functionName: 'on_book_insert',
        directOnly: false,
        function: (_) {
          onBookInsert?.call();
          return null;
        },
      ),
    ),
  );

  /// 插入 epub_books 那一刻同步调（要先挂 [watchBookInserts]）。
  void Function()? onBookInsert;

  Future<void> watchBookInserts() => database.customStatement(
    'CREATE TEMP TRIGGER watch_book_insert AFTER INSERT ON epub_books '
    'BEGIN SELECT on_book_insert(); END',
  );

  @override
  late final PreferencesRepository prefsRepo = PreferencesRepository(database);

  late final TtsTextRulesStore rules = TtsTextRulesStore(prefsRepo);

  @override
  Directory get databaseDirectory => Directory(p.join(root.path, 'db'));

  @override
  final _SessionHost audiobookHost = _SessionHost();

  /// 换到这台设备：书与有声书的落盘位置都跟着换。
  void use() {
    EpubStorage.debugBaseDirectoryOverride = p.join(root.path, 'books');
    final Directory docs = Directory(p.join(root.path, 'docs'))
      ..createSync(recursive: true);
    AudiobookStorage.documentsRootResolver = () async => docs;
  }
}

const String _title = '走れメロス';
const String _seriesName = '太宰治集';

/// 两章的一本最小 EPUB。
File _epub(Directory dir, String title, String text) =>
    File(p.join(dir.path, '$title.epub'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(
        EpubBuilder.assemblePackage(
          EpubPackage(
            identifier: title,
            title: title,
            languageTag: 'ja',
            manifest: <EpubManifestItem>[
              for (int i = 0; i < 2; i++)
                EpubManifestItem.xhtml(
                  id: 'c$i',
                  href: 'c$i.xhtml',
                  xhtml:
                      '<html xmlns="http://www.w3.org/1999/xhtml"><head>'
                      '<title>c$i</title></head><body><p>$text$i。</p></body>'
                      '</html>',
                ),
            ],
            spine: const <String>['c0', 'c1'],
            toc: const <EpubTocEntry>[],
          ),
        ),
      );

Future<String> _importBook(_Device device, String title, String text) =>
    EpubImporter.importFromPath(
      db: device.database,
      filePath: _epub(device.root, title, text).path,
      fileName: '$title.epub',
    );

/// 给 [bookKey] 做好两章有声书；[mark] 区分不同的一版成品。
Future<void> _render(_Device device, String bookKey, int mark) async {
  final Directory work = Directory(p.join(device.root.path, 'work_$mark'))
    ..createSync(recursive: true);
  final List<TtsRenderedChapter> rendered = <TtsRenderedChapter>[];
  for (int s = 0; s < 2; s++) {
    final TtsChapterManifest manifest = TtsChapterManifest(
      section: s,
      keys: <String>['k$mark$s'],
      durationsMs: const <int>[1000],
      pausePreset: TtsPausePreset.standard.name,
      loudnorm: false,
      gapsMs: const <int>[0, 0],
      presetId: 'voice-a',
    );
    final File audio = File(p.join(work.path, '${ttsChapterFileStem(s)}.m4a'))
      ..writeAsBytesSync(<int>[mark, s, 7]);
    rendered.add(
      TtsRenderedChapter(
        section: s,
        audioPath: audio.path,
        manifest: manifest,
        cues: <AudioCue>[
          AudioCue()
            ..bookKey = bookKey
            ..chapterHref = 'c$s.xhtml'
            ..sentenceIndex = s * 10
            ..text = 'メロスは激怒した$s。'
            ..textFragmentId = SubtitleRematchCodec.encodeHit(
              sectionIndex: s,
              normCharStart: 0,
              normCharEnd: 5,
            )
            ..startMs = 0
            ..endMs = 1000
            ..audioFileIndex = s,
        ],
        fileDurationMs: 1000,
      ),
    );
  }
  final TtsExistingAudiobook existing = await readTtsStudioExistingAudiobook(
    device.database,
    bookKey,
  );
  await commitTtsChapterPlan(
    db: device.database,
    bookKey: bookKey,
    title: _title,
    author: null,
    persistDir: await AudiobookStorage.ensurePersistDir(bookKey),
    workDir: work,
    plan: planTtsChapterCommit(
      existing: existing,
      existingCues: existing.isGenerated
          ? await AudiobookRepository(device.database).cuesForBook(bookKey)
          : const <AudioCue>[],
      rendered: rendered,
    ),
  );
}

Future<List<List<int>>> _audioBytes(_Device device, String bookKey) async {
  final Audiobook book = (await AudiobookRepository(
    device.database,
  ).registrationForBook(bookKey))!;
  return <List<int>>[
    for (final String path in book.audioPaths!) File(path).readAsBytesSync(),
  ];
}

Uint8List _png(int side) => img.encodePng(img.Image(width: side, height: side));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late _Device source;
  late _Device target;
  late String sourceBook;
  late MangaAudioPackageTasks tasks;

  setUp(() async {
    tasks = MangaAudioPackageTasks();
    tmp = await Directory.systemTemp.createTemp('audiobook_pkg_');
    source = _Device(Directory(p.join(tmp.path, 'a'))..createSync());
    target = _Device(Directory(p.join(tmp.path, 'b'))..createSync());
    await source.prefsRepo.loadFromDb();
    await target.prefsRepo.loadFromDb();
    source.use();
    sourceBook = await _importBook(source, _title, 'メロスは激怒した');
    await _render(source, sourceBook, 1);

    // 系列里还有一本没一起导出的第一卷，太郎的头像从那一卷起用。
    final String first = await _importBook(source, '第一卷', '一巻目');
    final int collection = await source.database.createMediaCollection(
      _seriesName,
    );
    for (final String key in <String>[first, sourceBook]) {
      await source.database.addToCollection(
        collection,
        MediaKind.epub,
        (await source.database.resolveEpubBookUid(key))!,
      );
    }
    final Directory avatars = ttsCastAvatarDirFor(source)
      ..createSync(recursive: true);
    File(p.join(avatars.path, '1.png')).writeAsBytesSync(_png(8));
    File(p.join(avatars.path, '2.png')).writeAsBytesSync(_png(16));
    File(p.join(avatars.path, '2.png.smile.png')).writeAsBytesSync(_png(12));
    File(p.join(avatars.path, '2.png.sad.png')).writeAsStringSync('坏图');
    await seriesCastStoreFor(source).update(
      '$kSeriesKeyCollectionPrefix$collection',
      (SeriesCastProfile profile) {
        profile.voices.byCharacter['太郎'] = 'voice-taro';
        addCastAvatar(
          profile.voices.avatars,
          '太郎',
          CastAvatar(file: '1.png', book: first, section: 0),
        );
      },
    );
    final TtsCast cast = TtsCast()
      ..voices['メロス'] = 'voice-melos'
      ..roster['メロス'] = const TtsCastCharacter(name: 'メロス', age: '青年');
    addCastAvatar(
      cast.avatars,
      'メロス',
      CastAvatar(file: '2.png', book: sourceBook, section: 1),
    );
    await ttsCastStoreFor(source).save(sourceBook, cast);
    await source.rules
        .save(TtsTextRuleKind.pronunciation, const <TtsPronunciationRule>[
          TtsPronunciationRule(written: '激怒', spoken: 'げきど'),
          TtsPronunciationRule(written: '使わない', spoken: 'つかわない'),
        ]);
  });

  tearDown(() async {
    EpubStorage.debugBaseDirectoryOverride = null;
    AudiobookStorage.documentsRootResolver = null;
    await source.database.close();
    await target.database.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<String> export() async {
    source.use();
    final String out = p.join(tmp.path, 'out$kAudiobookPackageExtension');
    await runAudiobookPackageExport(
      source,
      await planAudiobookPackageExport(
        source,
        sourceBook,
        busy: (String _) => null,
      ),
      rules: source.rules,
      runId: 'x1',
      outputPath: out,
      appLabel: 'test',
      voiceNames: const <String, String>{'voice-a': '声音甲'},
    );
    target.use();
    return out;
  }

  Future<AudiobookPackageImportPlan> planImport(
    String path, {
    bool asNew = false,
  }) => planAudiobookPackageImport(
    target,
    path,
    rules: target.rules,
    asNew: asNew,
    availableVoices: const <String>{'voice-melos'},
    busy: (String _) => null,
  );

  Future<Map<String, Object?>> runImport(
    AudiobookPackageImportPlan plan,
    String runId, {
    bool addRules = false,
  }) => runAudiobookPackageImport(
    target,
    plan,
    rules: target.rules,
    runId: runId,
    addRules: addRules,
    busy: (String _) => null,
  );

  Future<MediaPackageUndoResult> undo(String runId) =>
      revertAudiobookPackageImport(
        target,
        runId,
        rules: target.rules,
        tasks: tasks,
        busy: (String _, {MangaAudioPackageTask? except}) => null,
      );

  List<String> avatarFiles() {
    final Directory dir = ttsCastAvatarDirFor(target);
    return dir.existsSync()
        ? <String>[
            for (final FileSystemEntity e in dir.listSync()) p.basename(e.path),
          ]
        : <String>[];
  }

  test('空库导入：书、逐章成品、选角、头像、系列与用到的规则都在；撤销删干净', () async {
    final String path = await export();
    final AudiobookPackageImportPlan plan = await planImport(path);
    expect(plan.action, AudiobookPackageImportAction.create);
    expect(plan.needsConfirm, isFalse);
    expect(plan.manifest.generated, isTrue);
    expect(plan.manifest.lines, 2);
    expect(plan.manifest.seriesTitle, _seriesName);
    expect(
      plan.missingVoices.map((AudiobookPackageVoice v) => v.name),
      unorderedEquals(<String>['声音甲', 'voice-taro']),
    );
    expect(
      plan.newRules.pronunciation.map((TtsPronunciationRule r) => r.written),
      <String>['激怒'],
      reason: '正文没用到的规则不进包',
    );

    final Map<String, Object?> result = await runImport(
      plan,
      'r1',
      addRules: true,
    );
    final String book = result['bookKey']! as String;
    expect((await target.database.getEpubBook(book))!.title, _title);
    expect(await _audioBytes(target, book), <List<int>>[
      <int>[1, 0, 7],
      <int>[1, 1, 7],
    ]);
    expect(await target.database.getCuesForBook(book), hasLength(2));
    final TtsExistingAudiobook existing = await readTtsStudioExistingAudiobook(
      target.database,
      book,
    );
    expect(existing.isGenerated, isTrue, reason: '换设备后能接着改单句');
    expect(existing.chapters.map((TtsStoredChapter c) => c.manifest.keys), [
      <String>['k10'],
      <String>['k11'],
    ]);
    expect(ttsStudioLastPresetId(null, existing), 'voice-a');

    final TtsCast cast = await ttsCastStoreFor(target).load(book);
    expect(cast.voices['メロス'], 'voice-melos');
    expect(cast.roster['メロス']!.age, '青年');
    final CastAvatar melos = cast.avatars['メロス']!.single;
    expect((melos.book, melos.section), (book, 1));

    final String seriesKey = (await resolveSeriesKey(target, book))!;
    final SeriesCastProfile series = await seriesCastStoreFor(
      target,
    ).load(seriesKey);
    expect(series.voices.byCharacter['太郎'], 'voice-taro');
    expect(series.voices.avatars['太郎']!.single.origin!.title, '第一卷');
    // 表情图跟着头像改名；坏图不进包。
    expect(avatarFiles(), hasLength(3));
    expect(
      File(
        p.join(ttsCastAvatarDirFor(target).path, '${melos.file}.smile.png'),
      ).readAsBytesSync(),
      _png(12),
    );
    expect(
      target.rules
          .load(TtsTextRuleKind.pronunciation)
          .map((TtsPronunciationRule r) => r.written),
      <String>['激怒'],
    );

    // 再打开同一个包：认出是同一本，替换要确认。
    final AudiobookPackageImportPlan again = await planImport(path);
    expect(again.action, AudiobookPackageImportAction.useExisting);
    expect(again.bookKey, book);
    expect(again.needsConfirm, isTrue);
    expect(again.newRuleCount, 0);

    expect((await undo('r1')).status, 'done');
    expect(await target.database.getEpubBook(book), isNull);
    expect(await target.database.getAudiobookByBookKey(book), isNull);
    expect(await ttsCastStoreFor(target).exists(book), isFalse);
    expect(
      await target.database.getMediaCollectionByNaturalKey(
        _seriesName,
        'collection',
      ),
      isNull,
    );
    expect(avatarFiles(), isEmpty);
    expect(target.rules.load(TtsTextRuleKind.pronunciation), isEmpty);
    expect((await undo('r1')).status, 'superseded');
  });

  test('本机同一本已有有声书：换成包里的，撤销放回原来的成品、选角与进度', () async {
    final String path = await export();
    final String book = await _importBook(target, _title, 'メロスは激怒した');
    await _render(target, book, 5);
    await AudiobookRepository(
      target.database,
    ).updatePositionMs(bookKey: book, positionMs: 777);
    await ttsCastStoreFor(target).save(book, TtsCast()..voices['メロス'] = 'mine');

    final AudiobookPackageImportPlan plan = await planImport(path);
    expect(plan.bookKey, book);
    expect((plan.replacesAudio, plan.replacesCast), (true, true));
    await runImport(plan, 'r2');
    expect((await _audioBytes(target, book)).first, <int>[1, 0, 7]);
    expect(
      (await ttsCastStoreFor(target).load(book)).voices['メロス'],
      'voice-melos',
    );
    expect(
      target.rules.load(TtsTextRuleKind.pronunciation),
      isEmpty,
      reason: '没同意就不加规则',
    );

    expect((await undo('r2')).status, 'done');
    expect(await _audioBytes(target, book), <List<int>>[
      <int>[5, 0, 7],
      <int>[5, 1, 7],
    ]);
    expect((await ttsCastStoreFor(target).load(book)).voices['メロス'], 'mine');
    expect(
      await AudiobookRepository(target.database).readPositionMs(book),
      777,
    );
    expect(
      (await readTtsStudioExistingAudiobook(target.database, book)).isGenerated,
      isTrue,
    );
    expect(await target.database.getEpubBook(book), isNotNull);
  });

  test('导入之后又改过选角：撤销不覆盖', () async {
    final String book =
        (await runImport(await planImport(await export()), 'r3'))['bookKey']!
            as String;
    await ttsCastStoreFor(target).update(book, (TtsCast cast) {
      cast.voices['メロス'] = 'edited';
    });
    expect((await undo('r3')).status, 'superseded');
    expect((await ttsCastStoreFor(target).load(book)).voices['メロス'], 'edited');
  });

  test('同名但正文不同：先报冲突，同意后作为新书导入', () async {
    final String path = await export();
    final String other = await _importBook(target, _title, '別の本文');
    final AudiobookPackageImportPlan plan = await planImport(path);
    expect(plan.action, AudiobookPackageImportAction.conflict);
    await expectLater(
      runImport(plan, 'r4'),
      throwsA(
        isA<MediaPackageException>().having(
          (MediaPackageException e) => e.code,
          'code',
          'conflict',
        ),
      ),
    );
    final Map<String, Object?> result = await runImport(
      await planImport(path, asNew: true),
      'r5',
    );
    expect(result['created'], isTrue);
    expect(result['bookKey'], isNot(other));
    expect(await target.database.getAudiobookByBookKey(other), isNull);
  });

  test('内容被改过的包：核对不过，不落库也不留暂存', () async {
    final String path = await export();
    final Archive zip = ZipDecoder().decodeBytes(File(path).readAsBytesSync());
    final Archive bad = Archive();
    for (final ArchiveFile f in zip.files) {
      final List<int> bytes = f.name == AudiobookPackagePaths.audio
          ? <int>[1, 2, 3]
          : f.content as List<int>;
      bad.addFile(ArchiveFile(f.name, bytes.length, bytes));
    }
    File(path).writeAsBytesSync(ZipEncoder().encode(bad)!);
    await expectLater(
      runImport(await planImport(path), 'r6'),
      throwsA(
        isA<MediaPackageException>().having(
          (MediaPackageException e) => e.code,
          'code',
          'package_corrupt',
        ),
      ),
    );
    expect(await target.database.getAllEpubBooks(), isEmpty);
    expect(
      audiobookPackageRoot(target).listSync(recursive: true).whereType<File>(),
      isEmpty,
    );
  });

  test('没有有声书的书不能导出', () async {
    source.use();
    final String plain = await _importBook(source, '別の本', '本文');
    await expectLater(
      planAudiobookPackageExport(source, plain, busy: (String _) => null),
      throwsA(
        isA<MediaPackageException>().having(
          (MediaPackageException e) => e.code,
          'code',
          'no_audio',
        ),
      ),
    );
  });

  File journalOf(String runId) => File(
    p.join(audiobookPackageRoot(target).path, '_undo', runId, 'journal.json'),
  );

  /// 把日志改成「做到 [phase] 时进程被杀」。
  void killedAt(String runId, String phase) {
    final File file = journalOf(runId);
    file.writeAsStringSync(
      jsonEncode(
        (jsonDecode(file.readAsStringSync()) as Map<String, Object?>)
          ..['phase'] = phase,
      ),
    );
  }

  Future<int> recover() =>
      recoverAudiobookPackageImports(target, rules: target.rules, tasks: tasks);

  /// 本机已有同一本书和自己的一版有声书。
  Future<String> localBook() async {
    final String book = await _importBook(target, _title, 'メロスは激怒した');
    await _render(target, book, 5);
    return book;
  }

  const List<List<int>> mine = <List<int>>[
    <int>[5, 0, 7],
    <int>[5, 1, 7],
  ];

  test('同名原书的正文丢了：另建一本，撤销不删原书', () async {
    final String path = await export();
    final String old = await _importBook(target, _title, 'メロスは激怒した');
    final EpubBookRow row = (await target.database.getEpubBook(old))!;
    await Directory(
      rootRegistry.localPathOrEmpty(row.extractDir),
    ).delete(recursive: true);

    final Map<String, Object?> result = await runImport(
      await planImport(path, asNew: true),
      'n1',
    );
    expect(result['bookKey'], isNot(old));
    expect((await undo('n1')).status, 'done');
    expect((await target.database.getEpubBook(old))!.uid, row.uid);
    expect(
      await target.database.getEpubBook(result['bookKey']! as String),
      isNull,
    );
  });

  test('新建的书已经读过：撤销不连书一起删', () async {
    final String book =
        (await runImport(await planImport(await export()), 'n2'))['bookKey']!
            as String;
    final EpubBookRow row = (await target.database.getEpubBook(book))!;
    await target.database
        .into(target.database.readerPositions)
        .insert(
          ReaderPositionsCompanion.insert(
            bookUid: row.uid,
            sectionIndex: 1,
            normCharOffset: 3,
            updatedAt: 1,
          ),
        );
    expect((await undo('n2')).status, 'superseded');
    expect(await target.database.getEpubBook(book), isNotNull);
    expect(await target.database.getAudiobookByBookKey(book), isNotNull);
  });

  test('导入做到一半被杀：启动时放回原样，恢复到一半再被杀也能重来', () async {
    final String path = await export();
    final String book = await localBook();
    await runImport(await planImport(path), 'k1');
    killedAt('k1', 'importing');
    final Directory saved = Directory(p.join(tmp.path, 'saved'))..createSync();
    for (final FileSystemEntity e in journalOf('k1').parent.listSync()) {
      (e as File).copySync(p.join(saved.path, p.basename(e.path)));
    }
    final Directory staging = Directory(
      p.join(audiobookPackageRoot(target).path, '.import-k1'),
    )..createSync();

    for (int round = 0; round < 2; round++) {
      expect(await recover(), 1);
      expect(await _audioBytes(target, book), mine);
      expect(await ttsCastStoreFor(target).exists(book), isFalse);
      expect(avatarFiles(), isEmpty);
      expect(journalOf('k1').parent.existsSync(), isFalse);
      expect(staging.existsSync(), isFalse);
      // 库已经放回、撤销目录还没删时被杀。
      journalOf('k1').parent.createSync(recursive: true);
      for (final FileSystemEntity e in saved.listSync()) {
        (e as File).copySync(
          p.join(journalOf('k1').parent.path, p.basename(e.path)),
        );
      }
    }
    killedAt('k1', 'reverted');
    expect(await recover(), 0);
    expect(journalOf('k1').parent.existsSync(), isFalse);
    expect(await _audioBytes(target, book), mine);
  });

  test('新书刚建好就被杀：日志已经在盘上，启动时删掉这本没有音频的书', () async {
    final String path = await export();
    await target.watchBookInserts();
    String? atInsert;
    target.onBookInsert = () => atInsert = journalOf('k3').readAsStringSync();
    final String book =
        (await runImport(await planImport(path), 'k3'))['bookKey']! as String;
    target.onBookInsert = null;

    // 键相同、但不是这次建的那一本：不删。
    final Map<String, Object?> other =
        jsonDecode(atInsert!) as Map<String, Object?>;
    expect(other['bookKey'], book);
    other['importedAt'] = (other['importedAt']! as int) - 1;
    journalOf('k3').writeAsStringSync(jsonEncode(other));
    await recover();
    expect(await target.database.getEpubBook(book), isNotNull);

    journalOf('k3').writeAsStringSync(atInsert!);
    expect(await recover(), 1);
    expect(await target.database.getEpubBook(book), isNull);
    expect(journalOf('k3').parent.existsSync(), isFalse);
  });

  test('做完的导入启动时不动', () async {
    final String book =
        (await runImport(await planImport(await export()), 'k2'))['bookKey']!
            as String;
    expect(await recover(), 0);
    expect(await target.database.getEpubBook(book), isNotNull);
    expect((await undo('k2')).status, 'done');
  });

  test('原来的有声书缺一个文件：撤销放回其余的，缺的照旧是缺', () async {
    final String path = await export();
    final String book = await localBook();
    final Audiobook before = (await AudiobookRepository(
      target.database,
    ).registrationForBook(book))!;
    File(before.audioPaths![1]).deleteSync();

    await runImport(await planImport(path), 'm1');
    expect((await undo('m1')).status, 'done');
    final Audiobook after = (await AudiobookRepository(
      target.database,
    ).registrationForBook(book))!;
    expect(after.audioPaths, hasLength(2));
    expect(File(after.audioPaths!.first).readAsBytesSync(), mine.first);
    expect(File(after.audioPaths![1]).existsSync(), isFalse);
    expect(await target.database.getCuesForBook(book), hasLength(2));
  });

  test('导入失败又放不回去：报 rollback_failed，之后还能重试放回', () async {
    final String path = await export();
    final String book = await localBook();
    target.audiobookHost.audiobookSession.failures = 2;
    await expectLater(
      runImport(await planImport(path), 'f1'),
      throwsA(
        isA<MediaPackageException>().having(
          (MediaPackageException e) => e.code,
          'code',
          'rollback_failed',
        ),
      ),
    );
    expect((await undo('f1')).status, 'done');
    expect(await _audioBytes(target, book), mine);
    expect(journalOf('f1').parent.existsSync(), isFalse);
  });

  test('书被别的任务占着：不撤销', () async {
    final String book =
        (await runImport(await planImport(await export()), 'o1'))['bookKey']!
            as String;
    final Completer<Map<String, Object?>> gate =
        Completer<Map<String, Object?>>();
    final MangaAudioPackageTask other = tasks.start(
      kind: MangaAudioPackageTaskKind.export,
      path: 'elsewhere',
      claims: <String>{mangaPackageBookClaim(book)},
      run: (MangaAudioPackageTask _) => gate.future,
    );
    expect((await undo('o1')).status, 'failed');
    await expectLater(
      runTtsCastAiEdit(book, () async {}, packages: tasks),
      throwsA(
        isA<TtsCastEditBlocked>().having(
          (TtsCastEditBlocked e) => e.code,
          'code',
          kTtsCastPackageBusyCode,
        ),
      ),
    );
    gate.complete(const <String, Object?>{});
    await other.whenDone;
    await runTtsCastAiEdit(book, () async {
      expect(ttsCastAiEditing(book), isTrue);
    }, packages: tasks);
    expect(ttsCastAiEditing(book), isFalse);
    expect((await undo('o1')).status, 'done');
  });

  test('系列在导入之后又改过：系列留着，报 partial', () async {
    final String book =
        (await runImport(await planImport(await export()), 's1'))['bookKey']!
            as String;
    final String seriesKey = (await resolveSeriesKey(target, book))!;
    await seriesCastStoreFor(target).update(seriesKey, (
      SeriesCastProfile profile,
    ) {
      profile.voices.byCharacter['太郎'] = 'mine';
    });
    expect((await undo('s1')).status, 'partial');
    expect(await target.database.getEpubBook(book), isNull);
    expect(
      (await seriesCastStoreFor(
        target,
      ).load(seriesKey)).voices.byCharacter['太郎'],
      'mine',
    );
  });

  test('导出端书名带后缀：再次导入认得出是同一本', () async {
    source.use();
    sourceBook = await _importBook(source, _title, 'セリヌンティウス');
    await _render(source, sourceBook, 2);
    expect(
      (await source.database.getEpubBook(sourceBook))!.title,
      isNot(_title),
    );
    final String path = await export();
    final String book =
        (await runImport(await planImport(path), 'd1'))['bookKey']! as String;
    final AudiobookPackageImportPlan again = await planImport(path);
    expect(again.action, AudiobookPackageImportAction.useExisting);
    expect(again.bookKey, book);
  });

  test('包里不带导出设备的路径；过大的清单不读', () async {
    final String path = await export();
    final Archive outer = ZipDecoder().decodeBytes(
      File(path).readAsBytesSync(),
    );
    final Archive inner = ZipDecoder().decodeBytes(
      outer.findFile(AudiobookPackagePaths.audio)!.content as List<int>,
    );
    for (final ArchiveFile f in <ArchiveFile>[...outer.files, ...inner.files]) {
      if (!f.name.endsWith('.json')) continue;
      expect(
        utf8.decode(f.content as List<int>),
        isNot(contains(p.basename(tmp.path))),
        reason: f.name,
      );
    }
    expect(
      await readMediaPackageText(
        path,
        AudiobookPackagePaths.manifest,
        maxBytes: 16,
      ),
      isNull,
    );
  });

  group('操作 audiobook.package.*', () {
    final MangaAudioPackageTasks tasks = MangaAudioPackageTasks.instance;
    late _Device device;
    bool booksOn = true;
    String? busyCode;

    setUp(() {
      device = target;
      booksOn = true;
      busyCode = null;
    });

    FushiOp op(OpSpec spec) => buildAudiobookPackageOpsFor(
      AudiobookPackageOpsDeps(
        gates: OpGates.fake(
          moduleOn: (ModuleId m) => m != ModuleId.books || booksOn,
        ),
        host: () => device,
        rules: () => device.rules,
        voices: () => const <TtsVoicePreset>[],
        busy: (String _, {MangaAudioPackageTask? except}) => busyCode,
        tasks: () => tasks,
        appLabel: () => 'test',
      ),
    ).singleWhere((FushiOp o) => o.id == spec.id);

    /// 按操作目录那样执行：返回结果与撤销（没有撤销的操作为 null）。
    Future<(Map<String, Object?>, Future<OpUndoOutcome> Function()?)> run(
      OpSpec spec,
      Map<String, Object?> args, {
      Map<String, String> params = const <String, String>{},
    }) async {
      final FushiOp o = op(spec);
      final bool get = spec.method == 'GET';
      final OpArgs call = o.parse(
        CtlCall(
          method: spec.method,
          path: o.route.pattern,
          params: params,
          query: get
              ? args.map(
                  (String k, Object? v) => MapEntry<String, String>(k, '$v'),
                )
              : const <String, String>{},
          body: get ? const <String, Object?>{} : args,
        ),
      );
      final OpUndo? undo = o.undo;
      final Map<String, Object?> before =
          await undo?.capture?.call(call) ?? const <String, Object?>{};
      final Map<String, Object?> result =
          jsonDecode(jsonEncode(await o.route.invoke(call)))
              as Map<String, Object?>;
      if (undo == null) return (result, null);
      final Map<String, Object?> payload =
          jsonDecode(jsonEncode(undo.record(call, before, result).payload))
              as Map<String, Object?>;
      return (result, () => undo.revert(payload));
    }

    Matcher failure(int status, [String? code]) => throwsA(
      isA<CtlFailure>()
          .having((CtlFailure f) => f.status, 'status', status)
          .having(
            (CtlFailure f) => f.code,
            'code',
            code == null ? anything : equals(code),
          ),
    );

    test('导出 → 看包 → 导入 → 撤销；替换要明说', () async {
      source.use();
      device = source;
      final String out = p.join(tmp.path, 'op');
      final (Map<String, Object?> exported, _) = await run(
        AudiobookPackageOps.export,
        <String, Object?>{'key': 'book:$sourceBook', 'out': out, 'wait': true},
      );
      expect(exported['status'], 'done', reason: '$exported');
      final String file = '$out$kAudiobookPackageExtension';
      expect(File(file).existsSync(), isTrue);

      target.use();
      device = target;
      final (Map<String, Object?> plan, _) = await run(
        AudiobookPackageOps.plan,
        <String, Object?>{'file': file},
      );
      expect(plan['action'], 'create');
      expect(plan['needsConfirm'], isFalse);

      final (
        Map<String, Object?> first,
        Future<OpUndoOutcome> Function()? undo,
      ) = await run(AudiobookPackageOps.importPackage, <String, Object?>{
        'file': file,
        'wait': true,
      });
      expect(first['status'], 'done', reason: '$first');
      final String key =
          (first['result']! as Map<String, Object?>)['key']! as String;
      final String book = key.substring('book:'.length);
      expect(await target.database.getEpubBook(book), isNotNull);

      // 已经有有声书了：不带 replace 不动，带了才换。
      await expectLater(
        run(AudiobookPackageOps.importPackage, <String, Object?>{
          'file': file,
          'wait': true,
        }),
        failure(409, 'audiobook_package_replaces'),
      );
      final (
        Map<String, Object?> second,
        Future<OpUndoOutcome> Function()? undoSecond,
      ) = await run(AudiobookPackageOps.importPackage, <String, Object?>{
        'file': file,
        'replace': true,
        'wait': true,
      });
      expect(second['status'], 'done', reason: '$second');
      expect((await undoSecond!()).status, OpUndoStatus.done);
      expect(await target.database.getEpubBook(book), isNotNull);

      expect((await undo!()).status, OpUndoStatus.done);
      expect(await target.database.getEpubBook(book), isNull);
    });

    test('audiobook.package.import：导入后又改过选角，撤销判 superseded 不覆盖', () async {
      final (
        Map<String, Object?> done,
        Future<OpUndoOutcome> Function()? undo,
      ) = await run(AudiobookPackageOps.importPackage, <String, Object?>{
        'file': await export(),
        'wait': true,
      });
      final String book =
          ((done['result']! as Map<String, Object?>)['key']! as String)
              .substring('book:'.length);
      await ttsCastStoreFor(target).update(book, (TtsCast cast) {
        cast.voices['メロス'] = 'edited';
      });
      expect(
        op(AudiobookPackageOps.importPackage).id,
        'audiobook.package.import',
      );
      expect((await undo!()).status, OpUndoStatus.superseded);
      expect(
        (await ttsCastStoreFor(target).load(book)).voices['メロス'],
        'edited',
      );
    });

    test('参数与错误：键不对、相对路径、坏包、被占用、没有的任务、模块关', () async {
      final String file = await export();
      await expectLater(
        run(AudiobookPackageOps.export, <String, Object?>{
          'key': 'video:1',
          'out': p.join(tmp.path, 'x'),
        }),
        failure(400),
      );
      await expectLater(
        run(AudiobookPackageOps.plan, <String, Object?>{'file': 'x.zip'}),
        failure(400),
      );
      final File junk = File(p.join(tmp.path, 'junk.zip'))
        ..writeAsStringSync('nope');
      await expectLater(
        run(AudiobookPackageOps.plan, <String, Object?>{'file': junk.path}),
        failure(422, 'audiobook_package_package_invalid'),
      );
      await expectLater(
        run(
          AudiobookPackageOps.task,
          const <String, Object?>{},
          params: const <String, String>{'id': 'none'},
        ),
        failure(404),
      );
      await _importBook(target, _title, 'メロスは激怒した');
      busyCode = 'busy';
      await expectLater(
        run(AudiobookPackageOps.importPackage, <String, Object?>{
          'file': file,
          'replace': true,
        }),
        failure(409, 'audiobook_package_busy'),
      );
      booksOn = false;
      await expectLater(
        run(AudiobookPackageOps.plan, <String, Object?>{'file': file}),
        failure(422),
      );
    });
  });
}
