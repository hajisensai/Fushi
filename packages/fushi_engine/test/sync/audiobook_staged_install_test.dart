import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/sync/audiobook_content_revision.dart'
    show audiobookContentState;
import 'package:fushi_engine/sync/sync_asset_package_service.dart';
import 'package:fushi_engine/sync/sync_audiobook_playback.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// 有声书包的安装是一次整套切换（BUG-6282，拍板 pr5408）：
///
/// - 新的一套没有全部就绪之前，本机那一套（行、cue、每个文件的字节）原样不动——同名
///   文件也不例外；任何一步失败都不会留下新旧混用的书。
/// - 播放器装着这本书时不切换；解包期间才开始播的也不切换。用户自己点的更新在新文件
///   就绪之后才停播。
/// - 判定之后本机又改过的书不被覆盖。
const String _book = 'StagedBook';
const String _uid = 'srtbook_epub_StagedBook';

class _Playback implements SyncAudiobookPlayback {
  bool playing = false;

  /// 问到第几次起算「正在播」：模拟解包期间用户点了播放。
  int? startsAtAsk;
  int asks = 0;
  void Function()? onRelease;
  int releases = 0;

  @override
  bool holdsAudiobook(String sessionBookKey) {
    expect(sessionBookKey, _book);
    asks++;
    final int? at = startsAtAsk;
    return playing || (at != null && asks >= at);
  }

  @override
  Future<void> releaseAudiobook(String sessionBookKey) async {
    releases++;
    onRelease?.call();
    playing = false;
  }
}

void main() {
  late Directory tmp;
  late Directory root;
  late FushiDatabase db;
  late _Playback playback;
  late SyncAssetPackageService service;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_staged_');
    root = Directory(p.join(tmp.path, 'audiobooks'));
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    playback = _Playback();
    service = SyncAssetPackageService(db: db, playback: playback);
  });

  tearDown(() async {
    await db.close();
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  /// 发送端的一版：两版的文件名完全相同，只有内容不同——最容易混在一起的情形。
  Future<File> package(String version) async {
    final FushiDatabase source = FushiDatabase.forTesting(
      NativeDatabase.memory(),
    );
    try {
      final Directory src = Directory(p.join(tmp.path, 'src-$version'))
        ..createSync(recursive: true);
      final List<String> tracks = <String>[
        for (final String name in <String>['ch01.mp3', 'ch02.mp3'])
          (File(
            p.join(src.path, name),
          )..writeAsStringSync('$version:$name')).path,
      ];
      final File srt = File(
        p.join(src.path, 'book.srt'),
      )..writeAsStringSync('1\n00:00:00,000 --> 00:00:01,000\nline $version\n');
      await source.upsertAudiobook(
        AudiobooksCompanion.insert(
          bookKey: _book,
          audioRoot: Value(rootRegistry.toStored(src.path)),
          audioPathsJson: Value<List<StoredPathElement>?>(
            rootRegistry.toStoredAll(tracks),
          ),
          alignmentFormat: 'srt',
          alignmentPath: rootRegistry.toStored(srt.path),
        ),
      );
      await source.upsertSrtBook(
        SrtBooksCompanion.insert(
          uid: _uid,
          title: 'Book $version',
          audioRoot: Value(rootRegistry.toStored(src.path)),
          audioPathsJson: Value<List<StoredPathElement>?>(
            rootRegistry.toStoredAll(tracks),
          ),
          srtPath: rootRegistry.toStored(srt.path),
          importedAt: 1,
          bookKey: const Value(_book),
        ),
      );
      await source.replaceCuesForBook(_book, <AudioCuesCompanion>[
        AudioCuesCompanion.insert(
          bookKey: _book,
          chapterHref: 'ch1.xhtml',
          sentenceIndex: 0,
          textFragmentId: 'f0',
          cueText: 'line $version',
          startMs: 0,
          endMs: 1000,
          audioFileIndex: 0,
        ),
      ]);
      return await SyncAssetPackageService(
        db: source,
      ).exportAudioDatabasePackage(
        bookKey: _book,
        srtBookUid: _uid,
        outputFile: File(p.join(tmp.path, '$version.fushiaudio')),
      );
    } finally {
      await source.close();
    }
  }

  Future<void> install(
    File file, {
    AudiobookExpectedContent? expected,
    bool stopPlayback = false,
  }) => service.importAudioDatabasePackage(
    packageFile: file,
    audioDatabaseRoot: root,
    expected: expected,
    stopPlayback: stopPlayback,
  );

  /// 本机此刻这本书的全部内容：标题、cue、每个登记文件的字节。
  Future<List<String>> installed() async {
    final AudiobookRow book = (await db.getAudiobookByBookKey(_book))!;
    final SrtBookRow srt = (await db.getSrtBookByUid(_uid))!;
    return <String>[
      srt.title,
      for (final AudioCueRow c in await db.getCuesForBook(_book)) c.cueText,
      for (final String path in rootRegistry.localPathsOrEmpty(
        book.audioPathsJson!,
      ))
        File(path).readAsStringSync(),
      File(
        rootRegistry.localPathOrEmpty(srt.srtPath),
      ).readAsStringSync().trim().split('\n').last,
    ];
  }

  List<String> contentOf(String v) => <String>[
    'Book $v',
    'line $v',
    '$v:ch01.mp3',
    '$v:ch02.mp3',
    'line $v',
  ];

  /// 盘上一共几份音频文件（没提交的一版不能留下残件）。
  int audioFiles() => root
      .listSync(recursive: true)
      .where((FileSystemEntity e) => e is File && e.path.endsWith('.mp3'))
      .length;

  Future<String> revision() async => (await audiobookContentState(
    audiobook: await db.getAudiobookByBookKey(_book),
    srtBook: (await db.getSrtBookByUid(_uid))!,
  )).revision;

  test('更新成功：整套换成新的一版，旧的一套回收', () async {
    await install(await package('v1'));
    expect(await installed(), contentOf('v1'));
    await install(await package('v2'));
    expect(await installed(), contentOf('v2'));
    expect(audioFiles(), 2);
  });

  test('写库半途失败：行、cue、文件都还是旧的一套，不混', () async {
    await install(await package('v1'));
    final File v2 = await package('v2');
    await db.customStatement(
      'CREATE TRIGGER fail_cues BEFORE INSERT ON audio_cues '
      "BEGIN SELECT RAISE(ABORT, 'disk full'); END",
    );
    await expectLater(install(v2), throwsA(anything));
    expect(await installed(), contentOf('v1'));
    expect(audioFiles(), 2, reason: '没装成的一版不留下残件');

    await db.customStatement('DROP TRIGGER fail_cues');
    await install(v2);
    expect(await installed(), contentOf('v2'), reason: '重试照样装得上');
  });

  test('包里登记了却没有带的音频：写库之前就拒绝，旧的一套原样', () async {
    await install(await package('v1'));
    final File v2 = await package('v2');
    final Archive whole = ZipDecoder().decodeBytes(v2.readAsBytesSync());
    final Archive broken = Archive();
    for (final ArchiveFile f in whole) {
      if (!f.name.endsWith('ch02.mp3')) broken.addFile(f);
    }
    expect(broken.length, whole.length - 1);
    v2.writeAsBytesSync(ZipEncoder().encode(broken)!);

    await expectLater(
      install(v2),
      throwsA(isA<SyncAssetPackageIncompleteException>()),
    );
    expect(await installed(), contentOf('v1'));
    expect(audioFiles(), 2);
  });

  test('正在播：拒绝，一个字节都不动；解包期间才开始播的同样拒绝', () async {
    await install(await package('v1'));
    final File v2 = await package('v2');

    playback.playing = true;
    await expectLater(install(v2), throwsA(isA<AudiobookInUseException>()));
    expect(await installed(), contentOf('v1'));

    playback
      ..playing = false
      ..asks = 0
      ..startsAtAsk = 2;
    await expectLater(install(v2), throwsA(isA<AudiobookInUseException>()));
    expect(await installed(), contentOf('v1'));
    expect(audioFiles(), 2);

    playback.startsAtAsk = null;
    await install(v2);
    expect(await installed(), contentOf('v2'));
    expect(playback.releases, 0, reason: '后台来的安装从不替用户停播');
  });

  test('用户自己点的更新：新文件就绪之后才停播，包坏了就不停', () async {
    await install(await package('v1'));
    playback.playing = true;
    final File bad = File(p.join(tmp.path, 'bad.fushiaudio'))
      ..writeAsStringSync('not a zip');
    await expectLater(install(bad, stopPlayback: true), throwsA(anything));
    expect(playback.releases, 0);

    int filesAtRelease = 0;
    playback.onRelease = () => filesAtRelease = audioFiles();
    await install(await package('v2'), stopPlayback: true);
    expect(playback.releases, 1);
    expect(filesAtRelease, 4, reason: '停播那一刻新旧两套都在盘上');
    expect(await installed(), contentOf('v2'));
  });

  test('判定之后本机又改过：拒绝覆盖；还是那一版才装', () async {
    await install(
      await package('v1'),
      expected: const AudiobookExpectedContent(null),
    );
    final String before = await revision();
    final SrtBookRow srt = (await db.getSrtBookByUid(_uid))!;
    File(
      rootRegistry.localPathOrEmpty(srt.srtPath),
    ).writeAsStringSync('\nmy edit\n', mode: FileMode.append);
    final List<String> edited = await installed();
    final File v2 = await package('v2');

    for (final String? stale in <String?>[before, null]) {
      await expectLater(
        install(v2, expected: AudiobookExpectedContent(stale)),
        throwsA(isA<AudiobookChangedException>()),
      );
      expect(await installed(), edited);
    }
    await install(v2, expected: AudiobookExpectedContent(await revision()));
    expect(await installed(), contentOf('v2'));
  });

  test('上次安装中途被杀留下的半份目录，下次安装成功后收掉', () async {
    await install(await package('v1'));
    final Directory leftover = Directory(p.join(root.path, _book, 'rev-dead-0'))
      ..createSync(recursive: true);
    File(p.join(leftover.path, 'ch01.mp3')).writeAsStringSync('half');
    await install(await package('v2'));
    expect(leftover.existsSync(), isFalse);
    expect(await installed(), contentOf('v2'));
  });

  test('覆盖前提的线上写法往返；空值 = 不设前提', () {
    expect(AudiobookExpectedContent.fromWire(null), isNull);
    expect(AudiobookExpectedContent.fromWire(' '), isNull);
    expect(AudiobookExpectedContent.fromWire('r1-a')!.revision, 'r1-a');
    expect(
      AudiobookExpectedContent.fromWire(
        const AudiobookExpectedContent(null).toWire(),
      )!.revision,
      isNull,
    );
  });
}
