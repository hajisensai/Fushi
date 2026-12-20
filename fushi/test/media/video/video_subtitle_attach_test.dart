import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_engine/media/video/video_book_repository.dart';
import 'package:fushi/src/media/video/video_subtitle_attach.dart';
import 'package:fushi/src/media/video/video_subtitle_attach_messages.dart';
import 'package:fushi_engine/media/video/video_subtitle_source.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;
import '../../helpers/stored_playlist_fixture.dart';

/// TODO-079: 主页把字幕拖到视频卡 -> 字幕应挂到**那张卡所代表的现有视频**
/// （不新建 `video/<name> (2)` 重复条目）。这一层钉死「附加」核心：解析 cue +
/// 对命中卡 bookUid 原子 saveSubtitleSelection（外挂源指针 + cue），单视频 / 播放列表
/// / 坏字幕 / 不支持格式各走对应分支。
void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('fushi_sub_attach_');
  });
  tearDown(() async {
    if (tmp.existsSync()) await tmp.delete(recursive: true);
  });

  Future<File> writeSrt(String name, String content) async {
    final File f = File(p.join(tmp.path, name));
    await f.writeAsString(content);
    return f;
  }

  test(
    'single video: attaches subtitle to the SAME bookUid (no duplicate row)',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);

      // 现有单视频卡（无字幕）。
      await repo.database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/My Movie'),
          title: Value('My Movie'),
          videoPath: Value(rootRegistry.toStored('/movies/My Movie.mkv')),
        ),
      );
      final VideoBookRow book = (await repo.getByBookUid('video/My Movie'))!;

      final File srt = await writeSrt(
        'My Movie.srt',
        '1\n00:00:00,000 --> 00:00:02,000\nこんにちは\n\n'
            '2\n00:00:02,000 --> 00:00:04,000\nさようなら\n',
      );
      final String destDir = p.join(tmp.path, 'video_subtitles');

      final SubtitleAttachResult result = await attachSubtitleToVideoBook(
        repo: repo,
        book: book,
        subtitlePath: srt.path,
        destDirOverride: destDir,
      );

      expect(result.outcome, SubtitleAttachOutcome.attached);
      expect(result.cueCount, 2);

      // 没有新建任何视频书：仍然只有 1 行，且就是原 bookUid。
      final all = await repo.listAll();
      expect(all, hasLength(1));
      expect(all.single.bookUid, 'video/My Movie');

      // 字幕源指针 + cue 都落到了原视频书上（saveSubtitleSelection 原子写）。
      final updated = (await repo.getByBookUid('video/My Movie'))!;
      final String? published = localSubtitleSourceText(updated.subtitleSource);
      expect(published, isNotNull);
      expect(
        p.isWithin(
          videoSubtitleDirectoryFor(destDir, 'video/My Movie'),
          published!,
        ),
        isTrue,
      );
      expect(p.basename(published), 'My Movie.srt');
      final cues = await repo.loadCues('video/My Movie');
      expect(cues, hasLength(2));
      expect(cues.first.text, 'こんにちは');

      // 字幕文件被拷进持久目录（源被移走也能恢复，BUG-132 同处）。
      expect(File(published).existsSync(), isTrue);
    },
  );

  test('并发附加同名外挂相互隔离，损坏的同名字幕不会覆盖已绑定的文件', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final VideoBookRepository repo = VideoBookRepository(db);
    final String destDir = p.join(tmp.path, 'video_subtitles');
    final Map<String, File> sources = <String, File>{};
    for (final String uid in <String>['A', 'B']) {
      await db.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value(uid),
          title: Value(uid),
          videoPath: Value(rootRegistry.toStored(p.join(tmp.path, '$uid.mp4'))),
        ),
      );
      await Directory(p.join(tmp.path, uid)).create();
      sources[uid] = await writeSrt(
        p.join(uid, '01.srt'),
        '1\n00:00:00,000 --> 00:00:01,000\n$uid\n',
      );
    }
    Future<SubtitleAttachOutcome> attach(String uid) async =>
        (await attachSubtitleToVideoBook(
          repo: repo,
          book: (await repo.getByBookUid(uid))!,
          subtitlePath: sources[uid]!.path,
          destDirOverride: destDir,
        )).outcome;
    expect(
      await Future.wait(sources.keys.map(attach)),
      everyElement(SubtitleAttachOutcome.attached),
    );
    await sources['B']!.writeAsString('broken');
    expect(await attach('B'), SubtitleAttachOutcome.cueLoadFailed);

    final Set<String> paths = <String>{};
    for (final String uid in sources.keys) {
      final VideoBookRow row = (await repo.getByBookUid(uid))!;
      final String path = localSubtitleFileOf(row.subtitleSource)!;
      expect(paths.add(path), isTrue);
      final SubtitleCueLoadResult reloaded =
          await loadExternalSubtitleCueResult(path, uid);
      expect(reloaded.cues.single.text, uid);
      expect((await repo.loadCues(uid)).single.text, uid);
    }
    expect(
      await Directory(
        destDir,
      ).list(recursive: true).where((FileSystemEntity e) => e is File).length,
      2,
    );
  });

  test('BUG-6251：同一视频重复导入相同内容复用同一路径，受管目录不增长', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final VideoBookRepository repo = VideoBookRepository(db);
    const String uid = 'video/same';
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value(uid),
        title: const Value('Same'),
        videoPath: Value(rootRegistry.toStored(p.join(tmp.path, 'same.mkv'))),
      ),
    );
    final String destDir = p.join(tmp.path, 'video_subtitles');
    final File source = await writeSrt('ep.srt', _srtOf('identical'));
    String? firstPath;
    for (int i = 0; i < 3; i++) {
      final SubtitleAttachResult r = await attachSubtitleToVideoBook(
        repo: repo,
        book: (await repo.getByBookUid(uid))!,
        subtitlePath: source.path,
        destDirOverride: destDir,
      );
      expect(r.outcome, SubtitleAttachOutcome.attached);
      final String? current = localSubtitleFileOf(
        (await repo.getByBookUid(uid))!.subtitleSource,
      );
      firstPath ??= current;
      expect(current, firstPath);
    }
    final List<File> files = await Directory(destDir)
        .list(recursive: true)
        .where((FileSystemEntity e) => e is File)
        .cast<File>()
        .toList();
    expect(files, hasLength(1));
    expect(files.single.path, firstPath);
    expect(p.basename(firstPath!), 'ep.srt');
    expect((await repo.loadCues(uid)).single.text, 'identical');
  });

  test('BUG-6251：同一视频导入同名不同内容字幕（如主/副字幕）互不覆盖且保留原文件名', () async {
    const String uid = 'video/remote-ep';
    final String destDir = p.join(tmp.path, 'video_subtitles');
    final Directory jpDir = await Directory(p.join(tmp.path, 'jp')).create();
    final Directory zhDir = await Directory(p.join(tmp.path, 'zh')).create();
    final File jpSrc = File(p.join(jpDir.path, 'ep01.srt'))
      ..writeAsStringSync(_srtOf('日本語の台詞'));
    final File zhSrc = File(p.join(zhDir.path, 'ep01.srt'))
      ..writeAsStringSync(_srtOf('中文字幕'));

    final ImportedVideoSubtitle primary = await importVideoSubtitleCopy(
      jpSrc.path,
      uid,
      destDirOverride: destDir,
    );
    final ImportedVideoSubtitle secondary = await importVideoSubtitleCopy(
      zhSrc.path,
      uid,
      destDirOverride: destDir,
    );

    expect(primary.path, isNotNull);
    expect(secondary.path, isNotNull);
    expect(primary.path, isNot(secondary.path));
    expect(p.basename(primary.path!), 'ep01.srt');
    expect(p.basename(secondary.path!), 'ep01.srt');
    expect(await File(primary.path!).readAsString(), contains('日本語の台詞'));
    expect(await File(secondary.path!).readAsString(), contains('中文字幕'));
  });

  test('BUG-6251：同一远端视频不同集序号（EpisodeProgressKey）落到不同受管子目录', () async {
    const String remoteId = 'video/remote-playlist';
    final String destDir = p.join(tmp.path, 'video_subtitles');
    final File src = await writeSrt('sub.srt', _srtOf('shared text'));

    final String key0 = videoSubtitleStorageKey(remoteId, episodeIndex: 0);
    final String key1 = videoSubtitleStorageKey(remoteId, episodeIndex: 1);
    expect(key0, isNot(key1));
    expect(
      videoSubtitleDirectoryFor(destDir, key0),
      isNot(videoSubtitleDirectoryFor(destDir, key1)),
    );

    final ImportedVideoSubtitle ep0 = await importVideoSubtitleCopy(
      src.path,
      remoteId,
      storageKey: key0,
      destDirOverride: destDir,
    );
    final ImportedVideoSubtitle ep1 = await importVideoSubtitleCopy(
      src.path,
      remoteId,
      storageKey: key1,
      destDirOverride: destDir,
    );
    expect(ep0.path, isNot(ep1.path));
    expect(
      p.isWithin(videoSubtitleDirectoryFor(destDir, key0), ep0.path!),
      isTrue,
    );
    expect(
      p.isWithin(videoSubtitleDirectoryFor(destDir, key1), ep1.path!),
      isTrue,
    );
    expect(p.basename(ep0.path!), 'sub.srt');
    expect(p.basename(ep1.path!), 'sub.srt');
  });

  test('源文件已在受管目录（生成 / 重定时 / OCR 的产物）：只解析绑定，不再发布副本', () async {
    final String destDir = p.join(tmp.path, 'video_subtitles');
    final File generated = File(p.join(destDir, 'ep.ja-1234abcd.srt'));
    await generated.parent.create(recursive: true);
    await generated.writeAsString(_srtOf('generated'));
    String? bound;
    final ImportedVideoSubtitle imported = await importVideoSubtitleCopy(
      generated.path,
      'video/gen',
      destDirOverride: destDir,
      bind: (String path, SubtitleCueLoadResult _) async => bound = path,
    );
    expect(imported.path, generated.path);
    expect(bound, generated.path);
    expect(imported.result.cues.single.text, 'generated');
    expect(
      await Directory(
        destDir,
      ).list(recursive: true).map((FileSystemEntity e) => e.path).toList(),
      <String>[generated.path],
    );
  });

  test('重拉同一轨道落库失败，恢复原档案', () async {
    final File file = await writeSrt('episode.srt', 'original');
    final Directory incoming = await Directory(
      p.join(tmp.path, 'new'),
    ).create();
    final File source = File(p.join(incoming.path, 'episode.srt'));
    await source.writeAsString('1\n00:00:00,000 --> 00:00:01,000\nnew\n');
    await expectLater(
      importVideoSubtitleCopy(
        source.path,
        'episode',
        replaceCurrentPath: file.path,
        destDirOverride: tmp.path,
        bind: (String path, SubtitleCueLoadResult result) async {
          throw StateError('save failed');
        },
      ),
      throwsStateError,
    );
    expect(await file.readAsString(), 'original');
  });

  test(
    'playlist card: does NOT persist, asks to attach per-episode in player',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);

      await repo.database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/playlist/Show'),
          title: Value('Show'),
          videoPath: Value(rootRegistry.toStored('/show/e0.mkv')),
          playlistJson: Value<List<StoredPlaylistEntry>?>(
            storedPlaylist(<({String title, String path})>[
              (title: 'e0', path: '/show/e0.mkv'),
              (title: 'e1', path: '/show/e1.mkv'),
            ]),
          ),
        ),
      );
      final VideoBookRow book = (await repo.getByBookUid(
        'video/playlist/Show',
      ))!;

      final File srt = await writeSrt(
        'sub.srt',
        '1\n00:00:00,000 --> 00:00:01,000\nhi\n',
      );

      final SubtitleAttachResult result = await attachSubtitleToVideoBook(
        repo: repo,
        book: book,
        subtitlePath: srt.path,
        destDirOverride: p.join(tmp.path, 'video_subtitles'),
      );

      expect(result.outcome, SubtitleAttachOutcome.playlistNeedsPlayer);
      // 不落库：源指针仍为 null，cue 仍为空。
      final row = (await repo.getByBookUid('video/playlist/Show'))!;
      expect(localSubtitleSourceText(row.subtitleSource), isNull);
      expect(await repo.loadCues('video/playlist/Show'), isEmpty);
    },
  );

  test('unsupported extension -> cueLoadFailed(unsupportedFormat)', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/x'),
        title: Value('X'),
        videoPath: Value(rootRegistry.toStored('/x.mkv')),
      ),
    );
    final book = (await repo.getByBookUid('video/x'))!;

    final File notSub = await writeSrt('cover.png', 'not a subtitle');
    final result = await attachSubtitleToVideoBook(
      repo: repo,
      book: book,
      subtitlePath: notSub.path,
      destDirOverride: p.join(tmp.path, 'video_subtitles'),
    );

    expect(result.outcome, SubtitleAttachOutcome.cueLoadFailed);
    expect(result.cueFailure, SubtitleCueLoadFailure.unsupportedFormat);
    expect(
      localSubtitleSourceText(
        (await repo.getByBookUid('video/x'))!.subtitleSource,
      ),
      isNull,
    );
  });

  test(
    'empty/garbage subtitle parses 0 cues -> parseFailed, not persisted',
    () async {
      final db = FushiDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = VideoBookRepository(db);
      await repo.database.upsertVideoBook(
        VideoBooksCompanion(
          bookUid: Value('video/e'),
          title: Value('E'),
          videoPath: Value(rootRegistry.toStored('/e.mkv')),
        ),
      );
      final book = (await repo.getByBookUid('video/e'))!;

      // .srt 扩展名但内容无任何有效 cue。
      final File empty = await writeSrt('garbage.srt', 'no timestamps here\n');
      final result = await attachSubtitleToVideoBook(
        repo: repo,
        book: book,
        subtitlePath: empty.path,
        destDirOverride: p.join(tmp.path, 'video_subtitles'),
      );

      expect(result.outcome, SubtitleAttachOutcome.cueLoadFailed);
      expect(result.cueFailure, SubtitleCueLoadFailure.parseFailed);
      // 不覆盖现有（此处本就空）：源指针仍 null、无 cue。
      expect(
        localSubtitleSourceText(
          (await repo.getByBookUid('video/e'))!.subtitleSource,
        ),
        isNull,
      );
      expect(await repo.loadCues('video/e'), isEmpty);
    },
  );

  // ---------------------------------------------------------------------
  // BUG-1504：拖放调用方是 fire-and-forget（同步 drop 回调里发起），异步异常没有
  // 任何调用栈能承接——所以拷盘、读文件、写库等业务失败都进返回值。
  // 原生库加载失败必须原样抛出。
  // ---------------------------------------------------------------------

  test('源文件不存在 -> persistFailed（拷盘先失败），不抛、不落库', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/m'),
        title: Value('M'),
        videoPath: Value(rootRegistry.toStored('/m.mkv')),
      ),
    );
    final book = (await repo.getByBookUid('video/m'))!;

    // 用户拖进来的文件在拷盘后被移走/删除（或干脆是失效的快捷方式）：拷贝这步
    // 会先抛 → persistFailed；这里直接把源路径指向不存在的文件验证同一条边界。
    final SubtitleAttachResult result = await attachSubtitleToVideoBook(
      repo: repo,
      book: book,
      subtitlePath: p.join(tmp.path, 'gone.srt'),
      destDirOverride: p.join(tmp.path, 'video_subtitles'),
    );

    expect(result.outcome, SubtitleAttachOutcome.persistFailed);
    expect(
      localSubtitleSourceText(
        (await repo.getByBookUid('video/m'))!.subtitleSource,
      ),
      isNull,
    );
  });

  test('读文件抛异常 -> cueLoadFailed(fileUnreadable)，不作为异步异常逃逸', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = VideoBookRepository(db);
    await repo.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/r'),
        title: Value('R'),
        videoPath: Value(rootRegistry.toStored('/r.mkv')),
      ),
    );
    final book = (await repo.getByBookUid('video/r'))!;
    final File srt = await writeSrt(
      'ok.srt',
      '1\n00:00:00,000 --> 00:00:01,000\nhi\n',
    );

    // 文件在盘上、扩展名合法，但读取阶段抛（权限 / IO 错误 / 卷掉线）。
    final SubtitleAttachResult result = await attachSubtitleToVideoBook(
      repo: repo,
      book: book,
      subtitlePath: srt.path,
      destDirOverride: p.join(tmp.path, 'video_subtitles'),
      contentReader: (File f) =>
          Future<String>.error(const FileSystemException('read denied')),
    );

    expect(result.outcome, SubtitleAttachOutcome.cueLoadFailed);
    expect(result.cueFailure, SubtitleCueLoadFailure.fileUnreadable);
    expect(
      localSubtitleSourceText(
        (await repo.getByBookUid('video/r'))!.subtitleSource,
      ),
      isNull,
    );
  });

  test('旧编码解码缺库原样抛出，清理临时副本并保留已有字幕', () async {
    final FushiDatabase db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final VideoBookRepository repo = VideoBookRepository(db);
    const String uid = 'video/legacy';
    await db.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: const Value(uid),
        title: const Value('Legacy'),
        videoPath: Value(rootRegistry.toStored(p.join(tmp.path, 'legacy.mkv'))),
      ),
    );
    final File source = await writeSrt(
      'legacy.srt',
      '1\n00:00:00,000 --> 00:00:01,000\noriginal\n',
    );
    final Directory dest = Directory(p.join(tmp.path, 'video_subtitles'));
    final SubtitleAttachResult first = await attachSubtitleToVideoBook(
      repo: repo,
      book: (await repo.getByBookUid(uid))!,
      subtitlePath: source.path,
      destDirOverride: dest.path,
    );
    expect(first.outcome, SubtitleAttachOutcome.attached);
    final VideoBookRow book = (await repo.getByBookUid(uid))!;
    final NativeLibraryUnavailableError missing = NativeLibraryUnavailableError(
      'fushi_compute',
      'missing legacy decoder',
    );
    await expectLater(
      attachSubtitleToVideoBook(
        repo: repo,
        book: book,
        subtitlePath: source.path,
        destDirOverride: dest.path,
        contentReader: (File file) async => throw missing,
      ),
      throwsA(same(missing)),
    );
    expect(
      (await dest
              .list(recursive: true)
              .where((FileSystemEntity e) => e is File)
              .single)
          .path,
      localSubtitleFileOf(book.subtitleSource),
    );
    expect((await repo.loadCues(uid)).single.text, 'original');
  });

  test('落库抛异常 -> persistFailed，不作为异步异常逃逸', () async {
    final db = FushiDatabase.forTesting(NativeDatabase.memory());
    final repo = VideoBookRepository(db);
    await repo.database.upsertVideoBook(
      VideoBooksCompanion(
        bookUid: Value('video/s'),
        title: Value('S'),
        videoPath: Value(rootRegistry.toStored('/s.mkv')),
      ),
    );
    final book = (await repo.getByBookUid('video/s'))!;
    final File srt = await writeSrt(
      'save.srt',
      '1\n00:00:00,000 --> 00:00:01,000\nhi\n',
    );

    // 关掉 DB 制造真实的写入失败（Drift 抛 StateError/CouldNotRollBackException）。
    await db.close();

    final SubtitleAttachResult result = await attachSubtitleToVideoBook(
      repo: repo,
      book: book,
      subtitlePath: srt.path,
      destDirOverride: p.join(tmp.path, 'video_subtitles'),
    );

    expect(result.outcome, SubtitleAttachOutcome.persistFailed);
  });

  test('每种失败都能派生出非空、且互不相同的用户文案', () {
    // 失败分类若新增取值，subtitleAttachMessage 的穷尽 switch 会编译不过；这条
    // 只钉「已有取值都真有话说」——避免某个分支返回空串等于没提示。
    final List<String> messages = <String>[
      subtitleAttachMessage(
        const SubtitleAttachResult(
          outcome: SubtitleAttachOutcome.playlistNeedsPlayer,
          label: 'a.srt',
        ),
        title: 'T',
      ),
      subtitleAttachMessage(
        const SubtitleAttachResult(
          outcome: SubtitleAttachOutcome.persistFailed,
          label: 'a.srt',
        ),
        title: 'T',
      ),
      subtitleAttachMessage(
        const SubtitleAttachResult(
          outcome: SubtitleAttachOutcome.cueLoadFailed,
          cueFailure: SubtitleCueLoadFailure.unsupportedFormat,
          label: 'a.png',
        ),
        title: 'T',
      ),
      subtitleAttachMessage(
        const SubtitleAttachResult(
          outcome: SubtitleAttachOutcome.cueLoadFailed,
          cueFailure: SubtitleCueLoadFailure.fileUnreadable,
          label: 'a.srt',
        ),
        title: 'T',
      ),
    ];
    for (final String m in messages) {
      expect(m.trim(), isNotEmpty);
    }
    expect(
      messages.toSet(),
      hasLength(messages.length),
      reason: '四种失败给同一句话 = 用户分不清该换字幕还是查权限（BUG-1490 教训）',
    );
  });
}

String _srtOf(String text) => '1\n00:00:00,000 --> 00:00:01,000\n$text\n';
