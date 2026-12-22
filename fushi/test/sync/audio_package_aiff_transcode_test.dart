import 'dart:io';

import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:test/test.dart';
import 'package:fushi_audio/fushi_audio.dart' show AudiobookStorage;
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/audiobook_content_fingerprint.dart';
import 'package:fushi_engine/sync/audiobook_content_revision.dart';
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:path/path.dart' as p;

import '../helpers/engine_storage_sandbox.dart';

/// BUG-3312 延伸：桌面「引用原文件」导入的 AIFF 有声书，经同步包 / 互联下载到
/// 另一端时，AIFF 原样进包。Android 的有声书播放器（ExoPlayer）不认 AIFF，所以
/// 接收端 [SyncAssetPackageService.importAudioDatabasePackage] 在落库前把 AIFF 转成
/// FLAC——所有跨设备路径都汇到这一个函数。
FushiDatabase _testDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

void main() {
  useEngineStorageSandbox();

  late Directory temp;
  late FushiDatabase sourceDb;
  late FushiDatabase targetDb;
  late List<String> transcoded;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('fushi-aiff-package-');
    sourceDb = _testDb();
    targetDb = _testDb();
    transcoded = <String>[];
    AudiobookStorage.flacTranscoder = (String source, String flacPath) async {
      transcoded.add(p.basename(source));
      File(
        flacPath,
      ).writeAsStringSync('fLaC<${File(source).readAsStringSync()}>');
    };
  });

  tearDown(() async {
    AudiobookStorage.flacTranscoder = null;
    await sourceDb.close();
    await targetDb.close();
    await temp.delete(recursive: true);
  });

  /// 发送端：一本「引用原文件」的书，音频路径直接指向源目录里的 [names]。
  Future<File> exportReferenceBook(List<String> names) async {
    final Directory src = Directory(p.join(temp.path, 'library'))
      ..createSync(recursive: true);
    final List<String> tracks = <String>[
      for (final String name in names)
        (File(p.join(src.path, name))..writeAsStringSync('pcm:$name')).path,
    ];
    final File srt = File(p.join(src.path, 'book.srt'))
      ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhello\n');
    await sourceDb.upsertAudiobook(
      AudiobooksCompanion.insert(
        bookKey: 'aiff-book',
        audioRoot: Value(rootRegistry.toStored(src.path)),
        audioPathsJson: Value<List<StoredPath>?>(
          rootRegistry.toStoredAll(tracks),
        ),
        alignmentFormat: 'srt',
        alignmentPath: rootRegistry.toStored(srt.path),
      ),
    );
    await sourceDb.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: 'srtbook_epub_aiff-book',
        title: 'AIFF Book',
        audioRoot: Value(rootRegistry.toStored(src.path)),
        audioPathsJson: Value<List<StoredPath>?>(
          rootRegistry.toStoredAll(tracks),
        ),
        srtPath: rootRegistry.toStored(srt.path),
        importedAt: 1,
        bookKey: const Value('aiff-book'),
      ),
    );
    return SyncAssetPackageService(db: sourceDb).exportAudioDatabasePackage(
      bookKey: 'aiff-book',
      srtBookUid: 'srtbook_epub_aiff-book',
      outputFile: File(p.join(temp.path, 'book.fushiaudio')),
    );
  }

  Directory targetRoot() => Directory(p.join(temp.path, 'target'));

  test(
    'received AIFF tracks land as FLAC, in order, without clobbering',
    () async {
      final File package = await exportReferenceBook(<String>[
        'a.aiff',
        'b.mp3',
        'a.flac',
        'c.AIF',
      ]);

      await SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
        packageFile: package,
        audioDatabaseRoot: targetRoot(),
      );

      final String dir = p.join(targetRoot().path, 'aiff-book');
      final List<String> expected = <String>[
        p.join(dir, 'a _1.flac'), // a.flac 是另一轨：不能被 a.aiff 的产物覆盖
        p.join(dir, 'b.mp3'),
        p.join(dir, 'a.flac'),
        p.join(dir, 'c.flac'),
      ];
      final AudiobookRow book = (await targetDb.getAudiobookByBookKey(
        'aiff-book',
      ))!;
      expect(rootRegistry.localPathsOrEmpty(book.audioPathsJson!), expected);
      final SrtBookRow srt = (await targetDb.getSrtBookByUid(
        'srtbook_epub_aiff-book',
      ))!;
      expect(rootRegistry.localPathsOrEmpty(srt.audioPathsJson!), expected);

      expect(transcoded, <String>['a.aiff', 'c.AIF']);
      expect(File(expected[0]).readAsStringSync(), 'fLaC<pcm:a.aiff>');
      expect(File(expected[2]).readAsStringSync(), 'pcm:a.flac');
      expect(File(expected[3]).readAsStringSync(), 'fLaC<pcm:c.AIF>');
      expect(
        Directory(
          dir,
        ).listSync().map((FileSystemEntity e) => p.basename(e.path)),
        isNot(anyOf(contains('a.aiff'), contains('c.AIF'))),
        reason: '解出来的 AIFF 转完即删',
      );
    },
  );

  test(
    'BUG-6282: content fingerprint survives the AIFF → FLAC conversion',
    () async {
      // 发送端：两轨（一条 AIFF），每轨一句 cue。
      final File package = await () async {
        await exportReferenceBook(<String>['a.aiff', 'b.mp3']);
        await sourceDb.replaceCuesForBook('aiff-book', <AudioCuesCompanion>[
          for (int i = 0; i < 2; i++)
            AudioCuesCompanion.insert(
              bookKey: 'aiff-book',
              chapterHref: 'ch$i.xhtml',
              sentenceIndex: 0,
              textFragmentId: 'f$i',
              cueText: 'line $i',
              startMs: 0,
              endMs: 1000 + i,
              audioFileIndex: i,
            ),
        ]);
        return SyncAssetPackageService(db: sourceDb).exportAudioDatabasePackage(
          bookKey: 'aiff-book',
          srtBookUid: 'srtbook_epub_aiff-book',
          outputFile: File(p.join(temp.path, 'book2.fushiaudio')),
        );
      }();
      await SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
        packageFile: package,
        audioDatabaseRoot: targetRoot(),
      );

      Future<AudiobookContentFingerprint> printOf(FushiDatabase db) async {
        final AudiobookRow book = (await db.getAudiobookByBookKey(
          'aiff-book',
        ))!;
        final SrtBookRow srt = (await db.getSrtBookByUid(
          'srtbook_epub_aiff-book',
        ))!;
        return audiobookContentFingerprint(
          db,
          audiobook: book,
          srtBook: srt,
          revision: (await audiobookContentState(
            audiobook: book,
            srtBook: srt,
          )).revision,
        );
      }

      final AudiobookContentFingerprint sent = await printOf(sourceDb);
      final AudiobookContentFingerprint received = await printOf(targetDb);
      expect(transcoded, <String>['a.aiff'], reason: '收端确实换了容器、文件大小不同');
      expect(received.fingerprint, sent.fingerprint);
      expect(received.audioSignatures, sent.audioSignatures);
      expect(sent.audioSignatures, hasLength(2));
      expect(
        sent.audioSignatures.toSet(),
        hasLength(2),
        reason: '不同的 cue → 不同的逐文件签名',
      );
    },
  );

  test('standalone (pure SRT) packages are normalised the same way', () async {
    final Directory src = Directory(p.join(temp.path, 'library'))
      ..createSync(recursive: true);
    final File track = File(p.join(src.path, 'voice.aiff'))
      ..writeAsStringSync('pcm');
    final File srt = File(p.join(src.path, 'voice.srt'))
      ..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nhi\n');
    await sourceDb.upsertSrtBook(
      SrtBooksCompanion.insert(
        uid: 'srt-solo',
        title: 'Solo',
        audioRoot: Value(rootRegistry.toStored(src.path)),
        audioPathsJson: Value<List<StoredPath>?>(
          rootRegistry.toStoredAll(<String>[track.path]),
        ),
        srtPath: rootRegistry.toStored(srt.path),
        importedAt: 1,
        bookKey: const Value(''),
      ),
    );
    final File package = await SyncAssetPackageService(db: sourceDb)
        .exportAudioDatabasePackage(
          srtBookUid: 'srt-solo',
          outputFile: File(p.join(temp.path, 'solo.fushiaudio')),
        );

    await SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
      packageFile: package,
      audioDatabaseRoot: targetRoot(),
    );

    final SrtBookRow row = (await targetDb.getSrtBookByUid('srt-solo'))!;
    expect(rootRegistry.localPathsOrEmpty(row.audioPathsJson!), <String>[
      p.join(targetRoot().path, 'srt-solo', 'voice.flac'),
    ]);
    expect(
      File(p.join(targetRoot().path, 'srt-solo', 'voice.aiff')).existsSync(),
      isFalse,
    );
  });

  test(
    'a failed transcode writes no rows, so the book can be fetched again',
    () async {
      final File package = await exportReferenceBook(<String>['a.aiff']);
      AudiobookStorage.flacTranscoder = null;

      await expectLater(
        SyncAssetPackageService(db: targetDb).importAudioDatabasePackage(
          packageFile: package,
          audioDatabaseRoot: targetRoot(),
        ),
        throwsA(isA<StateError>()),
      );
      expect(await targetDb.getAudiobookByBookKey('aiff-book'), isNull);
      expect(await targetDb.getSrtBookByUid('srtbook_epub_aiff-book'), isNull);
    },
  );

  test(
    're-downloading the same book replaces the earlier FLAC in place',
    () async {
      final File package = await exportReferenceBook(<String>['a.aiff']);
      final SyncAssetPackageService target = SyncAssetPackageService(
        db: targetDb,
      );
      await target.importAudioDatabasePackage(
        packageFile: package,
        audioDatabaseRoot: targetRoot(),
      );
      await target.importAudioDatabasePackage(
        packageFile: package,
        audioDatabaseRoot: targetRoot(),
      );

      final String dir = p.join(targetRoot().path, 'aiff-book');
      final AudiobookRow book = (await targetDb.getAudiobookByBookKey(
        'aiff-book',
      ))!;
      expect(rootRegistry.localPathsOrEmpty(book.audioPathsJson!), <String>[
        p.join(dir, 'a.flac'),
      ]);
      expect(
        Directory(
          dir,
        ).listSync().map((FileSystemEntity e) => p.basename(e.path)),
        unorderedEquals(<String>['a.flac', 'book.srt']),
      );
    },
  );
}
