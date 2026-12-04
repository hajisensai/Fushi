import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi/src/media/audiobook/audiobook_session_launcher.dart';
import 'package:fushi/src/media/audiobook/srt_book_missing_audio.dart';
import 'package:fushi/src/media/sources/reader_fushi_source.dart'
    show srtBookMissingAudioUidsProvider, srtBooksProvider;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

/// 反馈 IHgBrvHizT：断链书卡的「不再提示」与「转成纯字幕书」都可撤销、都保留原路径。
/// v183（I1）起两样状态都是 `srt_books` 行上的列，不再走偏好表。
void main() {
  late FushiDatabase db;
  late SrtBookRepository repo;
  late Set<String> existing;
  late SrtBookMissingAudio missing;

  const List<String> brokenPaths = <String>['/gone/a.mp3', '/gone/b.mp3'];
  // 库内形态与仓库写入同一个换算（写入边界）。
  List<StoredPath> storedBroken() => rootRegistry.toStoredAll(brokenPaths);

  SrtBook book({required String uid, String bookKey = 'BK'}) => SrtBook()
    ..uid = uid
    ..title = 'T'
    ..srtPath = '/x/t.srt'
    ..importedAt = 1
    ..bookKey = bookKey
    ..audioPaths = List<String>.of(brokenPaths);

  Future<SrtBook> reload(String uid) async =>
      (await repo.listAll()).singleWhere((SrtBook b) => b.uid == uid);

  setUp(() {
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    repo = SrtBookRepository(db);
    existing = <String>{};
    missing = SrtBookMissingAudio(repository: repo, exists: existing.contains);
  });

  tearDown(() async {
    await db.close();
  });

  test('dismiss hides the warning but keeps the audio paths; undismiss '
      'brings it back', () async {
    final SrtBook b = book(uid: 'srtbook_1');
    await repo.save(b);
    expect(missing.showsWarning(b), isTrue);

    await missing.dismiss(b);
    final SrtBook stored = await reload('srtbook_1');
    expect(stored.audioPaths, brokenPaths, reason: '不再提示不得动音频路径');
    expect(missing.hasMissingAudio(stored), isTrue);
    expect(missing.isDismissed(stored), isTrue);
    expect(missing.showsWarning(stored), isFalse);

    await missing.undismiss(stored);
    expect(missing.showsWarning(stored), isTrue);
    expect(missing.showsWarning(await reload('srtbook_1')), isTrue);
  });

  test('a dismissal is bound to the exact path list: relocating to other '
      'paths that are also missing warns again', () async {
    final SrtBook b = book(uid: 'srtbook_2');
    await repo.save(b);
    await missing.dismiss(b);
    expect(missing.showsWarning(b), isFalse);
    b
      ..audioPaths = <String>['/elsewhere/c.mp3']
      ..storedAudioPaths = rootRegistry.toStoredAll(<String>[
        '/elsewhere/c.mp3',
      ]);
    expect(missing.showsWarning(b), isTrue);
  });

  test(
    'convert clears the row audio, stashes the paths, and the book no '
    'longer resolves an audiobook session; restore writes them back',
    () async {
      final SrtBook b = book(uid: 'srtbook_3', bookKey: 'K3');
      await repo.save(b);
      expect(missing.canConvertToSubtitleOnly(b), isTrue);

      expect(await missing.convertToSubtitleOnly(b), isTrue);
      final SrtBook converted = await reload('srtbook_3');
      expect(converted.audioPaths, isNull);
      expect(missing.hasMissingAudio(converted), isFalse);
      expect(missing.showsWarning(converted), isFalse);
      expect(missing.detachedAudioPaths(converted), storedBroken());
      expect(
        await AudiobookSessionLauncher(db).resolve('K3'),
        isNull,
        reason: '转成纯字幕书后打开不应再起有声书会话',
      );

      expect(await missing.restoreAudio(converted), isTrue);
      final SrtBook restored = await reload('srtbook_3');
      expect(restored.audioPaths, brokenPaths);
      expect(missing.detachedAudioPaths(restored), isNull);
      expect(missing.showsWarning(restored), isTrue);
    },
  );

  test('restore is not offered once the row has audio again', () async {
    final SrtBook b = book(uid: 'srtbook_4');
    await repo.save(b);
    await missing.convertToSubtitleOnly(b);
    final SrtBook converted = await reload('srtbook_4');
    converted
      ..audioPaths = <String>['/new/a.mp3']
      ..storedAudioPaths = rootRegistry.toStoredAll(<String>['/new/a.mp3']);
    expect(missing.detachedAudioPaths(converted), isNull);
  });

  test('EPUB audiobook pairing rows can only be dismissed, not converted', () {
    final SrtBook paired = book(uid: 'srtbook_epub_BK');
    expect(missing.hasMissingAudio(paired), isTrue);
    expect(missing.canConvertToSubtitleOnly(paired), isFalse);
  });

  test('healthy audio offers nothing', () async {
    existing.addAll(brokenPaths);
    final SrtBook b = book(uid: 'srtbook_5');
    expect(missing.showsWarning(b), isFalse);
    expect(missing.canConvertToSubtitleOnly(b), isFalse);
    expect(await missing.convertToSubtitleOnly(b), isFalse);
  });

  test('both states live on the srt_books row (survive a reload), not in '
      'preferences', () async {
    final SrtBook b = book(uid: 'srtbook_6', bookKey: 'K6');
    await repo.save(b);
    await missing.dismiss(b);
    SrtBook stored = await reload('srtbook_6');
    expect(stored.audioMissingDismissedPaths, storedBroken());
    await missing.convertToSubtitleOnly(stored);
    stored = await reload('srtbook_6');
    expect(stored.detachedAudioPaths, storedBroken());
    expect(
      await db
          .customSelect(
            "SELECT 1 FROM preferences WHERE substr(key, 1, 9) = 'srt_book_'",
          )
          .get(),
      isEmpty,
    );
  });

  group('gap-novelmisc-2：书架断链结论异步算一次、按 uid 缓存', () {
    test('probeMissingUids 只收断链的书，每本遇到第一个断链就停', () async {
      final List<String> probed = <String>[];
      final Set<String> present = <String>{'/ok/a.mp3', '/ok/b.mp3'};
      final Set<String> uids = await SrtBookMissingAudio.probeMissingUids(
        <SrtBook>[
          book(uid: 'broken')
            ..audioPaths = <String>['/gone/a.mp3', '/ok/a.mp3'],
          book(uid: 'fine')..audioPaths = <String>['/ok/a.mp3', '/ok/b.mp3'],
          book(uid: 'subtitle_only')..audioPaths = null,
        ],
        exists: (String path) async {
          probed.add(path);
          return present.contains(path);
        },
      );
      expect(uids, <String>{'broken'});
      expect(probed.where((String p) => p == '/ok/a.mp3').length, 1);
      expect(probed, isNot(contains('/gone/b.mp3')));
    });

    test('showsWarning 用调用方给的结论，不现场探盘', () {
      final SrtBookMissingAudio noProbe = SrtBookMissingAudio(
        repository: repo,
        exists: (String path) => fail('build 路径不该同步探盘：$path'),
      );
      final SrtBook b = book(uid: 'srtbook_x');
      expect(noProbe.showsWarning(b, hasMissing: true), isTrue);
      expect(noProbe.showsWarning(b, hasMissing: false), isFalse);
    });

    test('provider 随书单重算：书单变了断链集合跟着变', () async {
      final Directory dir = await Directory.systemTemp.createTemp('srt_miss_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final File real = File('${dir.path}/a.mp3')..writeAsStringSync('A');
      List<SrtBook> shelf = <SrtBook>[
        book(uid: 'u1')..audioPaths = <String>['${dir.path}/gone.mp3'],
      ];
      final ProviderContainer container = ProviderContainer(
        overrides: <Override>[
          srtBooksProvider.overrideWith((ref) async => shelf),
        ],
      );
      addTearDown(container.dispose);
      expect(
        await container.read(srtBookMissingAudioUidsProvider.future),
        <String>{'u1'},
      );
      shelf = <SrtBook>[
        book(uid: 'u1')..audioPaths = <String>[real.path],
      ];
      container.invalidate(srtBooksProvider);
      expect(
        await container.read(srtBookMissingAudioUidsProvider.future),
        isEmpty,
      );
    });
  });
}
