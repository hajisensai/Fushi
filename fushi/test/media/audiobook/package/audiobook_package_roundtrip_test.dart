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
import 'package:fushi/src/media/audiobook/tts/studio/tts_cast_avatars.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_chapter_set.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_render_encode.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_actions.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_studio_service.dart';
import 'package:fushi/src/media/package/media_package_io.dart';
import 'package:fushi/src/models/audiobook_session_host.dart';
import 'package:fushi/src/models/preferences_repository.dart';
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/epub/epub_importer.dart';
import 'package:fushi_engine/epub/epub_storage.dart';
import 'package:fushi_engine/tts/cast/cast_avatar.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/package/audiobook_package.dart';
import 'package:fushi_engine/tts/render/tts_pause.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';
import 'package:fushi_engine/tts/tts_pronunciation.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

class _Session implements AudiobookSession {
  @override
  Future<void> stopIfPlayingAny(Iterable<String> bookKeys) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SessionHost implements AudiobookSessionHost {
  @override
  final AudiobookSession audiobookSession = _Session();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 一台设备：自己的库、偏好与各个目录。
class _Device implements AudioProductionHost {
  _Device(this.root);

  final Directory root;

  @override
  final FushiDatabase database = FushiDatabase.forTesting(
    NativeDatabase.memory(),
  );

  @override
  late final PreferencesRepository prefsRepo = PreferencesRepository(database);

  late final TtsTextRulesStore rules = TtsTextRulesStore(prefsRepo);

  @override
  Directory get databaseDirectory => Directory(p.join(root.path, 'db'));

  @override
  final AudiobookSessionHost audiobookHost = _SessionHost();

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
File _epub(Directory dir, String title, String text) {
  final Archive zip = Archive();
  void add(String name, String content) {
    final List<int> bytes = utf8.encode(content);
    zip.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('mimetype', 'application/epub+zip');
  add(
    'META-INF/container.xml',
    '<?xml version="1.0"?><container version="1.0" '
        'xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>'
        '<rootfile full-path="book.opf" '
        'media-type="application/oebps-package+xml"/></rootfiles></container>',
  );
  add(
    'book.opf',
    '<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" '
        'version="3.0" unique-identifier="id"><metadata '
        'xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">'
        '$title</dc:identifier><dc:title>$title</dc:title>'
        '<dc:language>ja</dc:language></metadata><manifest>'
        '<item id="c0" href="c0.xhtml" media-type="application/xhtml+xml"/>'
        '<item id="c1" href="c1.xhtml" media-type="application/xhtml+xml"/>'
        '</manifest><spine><itemref idref="c0"/><itemref idref="c1"/></spine>'
        '</package>',
  );
  for (int i = 0; i < 2; i++) {
    add(
      'c$i.xhtml',
      '<html xmlns="http://www.w3.org/1999/xhtml"><head><title>c$i</title>'
          '</head><body><p>$text$i。</p></body></html>',
    );
  }
  return File(p.join(dir.path, '$title.epub'))
    ..createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(zip)!);
}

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

  setUp(() async {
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
        busy: (String _) => null,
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
    expect(avatarFiles(), hasLength(2));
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
}
