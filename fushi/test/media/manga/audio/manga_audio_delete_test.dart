import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/tts/cast/cast_line_voicing.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/media/audiobook/audiobook_session.dart';
import 'package:fushi/src/media/audiobook/tts/studio/audio_production_host.dart';
import 'package:fushi/src/media/audiobook/tts/studio/tts_series_cast.dart'
    show ttsVoicingStoreFor;
import 'package:fushi/src/media/manga/audio/manga_audio_delete.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_library.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_stores.dart';
import 'package:fushi/src/media/manga/audio/manga_audio_volume_busy.dart';
import 'package:fushi/src/models/audiobook_session_host.dart';

class _Session implements AudiobookSession {
  final List<List<String>> stopped = <List<String>>[];

  @override
  Future<void> stopIfPlayingAny(Iterable<String> bookKeys) async =>
      stopped.add(bookKeys.toList());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _SessionHost extends Fake implements AudiobookSessionHost {
  _SessionHost(this.audiobookSession);

  @override
  final AudiobookSession audiobookSession;
}

class _Host implements AudioProductionHost {
  _Host(this.database, this.databaseDirectory);

  @override
  final FushiDatabase database;

  @override
  final Directory databaseDirectory;

  final _Session session = _Session();

  @override
  late final AudiobookSessionHost audiobookHost = _SessionHost(session);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const String _bookKey = 'vol-1';

MangaVolumeBusy? _idle(String bookKey) => null;

/// 在 [manifestFile] 旁边写两句音频并存清单，返回清单。
Future<MangaRenderManifest> _writeProduct(File manifestFile) async {
  await manifestFile.parent.create(recursive: true);
  final List<MangaRenderedLine> lines = <MangaRenderedLine>[
    for (final String id in <String>['p0b0', 'p1b0'])
      MangaRenderedLine(
        lineId: id,
        page: id == 'p0b0' ? 0 : 1,
        blocks: const <int>[0],
        speaker: 'A',
        kind: CastLineKind.spoken,
        beatMs: 0,
        file: '$id.m4a',
        durationMs: 1000,
        text: 'text $id',
      ),
  ];
  for (final MangaRenderedLine line in lines) {
    await File(
      p.join(manifestFile.parent.path, line.file),
    ).writeAsString('audio');
  }
  final MangaRenderManifest manifest = MangaRenderManifest(
    pageCount: 2,
    lines: lines,
  );
  await manifest.save(manifestFile);
  return manifest;
}

Future<void> _register(
  _Host host,
  File manifestFile,
  MangaRenderManifest manifest,
) => registerMangaAudio(
  host.database,
  bookKey: _bookKey,
  manifestFile: manifestFile,
  manifest: manifest,
);

void main() {
  late Directory tmp;
  late FushiDatabase db;
  late _Host host;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('manga_audio_delete_');
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    host = _Host(db, Directory(p.join(tmp.path, 'db')));
    // 用户的标注工作：演出稿与未配音账本。
    await mangaAudioScriptStoreFor(host).save(
      _bookKey,
      MangaAudioScript(
        lines: <MangaScriptLine>[
          MangaScriptLine(
            page: 0,
            blocks: const <int>[0],
            speaker: 'A',
            kind: CastLineKind.spoken,
          ),
        ],
        annotatedPages: <int>{0},
      ),
    );
    final CastVoicingLedger ledger = CastVoicingLedger()
      ..recordFailure(
        lineId: 'p1b0',
        text: 'text p1b0',
        voice: null,
        code: 'synthesis_failed',
      );
    await ttsVoicingStoreFor(host).save(_bookKey, ledger);
  });

  tearDown(() async {
    await db.close();
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  Future<void> expectScriptKept() async {
    expect(
      await mangaAudioScriptStoreFor(host).fileFor(_bookKey).exists(),
      isTrue,
      reason: '演出稿是用户的标注工作，删除有声版本不碰它',
    );
  }

  test('本机生成的成品：登记与 cue 删掉、两份 app 成品目录与未配音账本删掉、演出稿保留、先停播放', () async {
    final File rendered = mangaRenderManifestFile(host, _bookKey);
    await _register(host, rendered, await _writeProduct(rendered));
    // 以前做过的广播剧成品也是这一卷的有声版本。
    await _writeProduct(mangaDramaManifestFile(host, _bookKey));
    expect(await mangaHasAudioVersion(host, _bookKey), isTrue);

    final MangaAudioDeletion result = await deleteMangaAudioVersion(
      host,
      _bookKey,
      busy: _idle,
      stopPlayback: host.session.stopIfPlayingAny,
    );

    expect(result.changed, isTrue);
    expect(result.registered, MangaAudioProductKind.rendered);
    expect(result.externalManifest, isNull);
    expect(result.deletedDirs, hasLength(2));
    expect(result.failedDirs, isEmpty);
    expect(await db.getAudiobookByBookKey(_bookKey), isNull);
    expect(await db.getCuesForBook(_bookKey), isEmpty);
    expect(await rendered.parent.exists(), isFalse);
    expect(
      await mangaDramaManifestFile(host, _bookKey).parent.exists(),
      isFalse,
    );
    expect(await ttsVoicingStoreFor(host).fileFor(_bookKey).exists(), isFalse);
    expect(host.session.stopped, <List<String>>[
      <String>[_bookKey],
    ]);
    await expectScriptKept();
    expect(await mangaHasAudioVersion(host, _bookKey), isFalse);
  });

  test('登记的是广播剧成品：同样删登记与两份目录', () async {
    final File drama = mangaDramaManifestFile(host, _bookKey);
    await _register(host, drama, await _writeProduct(drama));
    await _writeProduct(mangaRenderManifestFile(host, _bookKey));

    final MangaAudioDeletion result = await deleteMangaAudioVersion(
      host,
      _bookKey,
      busy: _idle,
      stopPlayback: host.session.stopIfPlayingAny,
    );

    expect(result.registered, MangaAudioProductKind.drama);
    expect(result.deletedDirs, hasLength(2));
    expect(await db.getAudiobookByBookKey(_bookKey), isNull);
    expect(await drama.parent.exists(), isFalse);
    expect(
      await mangaRenderManifestFile(host, _bookKey).parent.exists(),
      isFalse,
    );
    await expectScriptKept();
  });

  test('外部导入的清单：只取消登记，用户目录里的清单与音频一个不动', () async {
    final File external = File(
      p.join(tmp.path, 'user', 'mine', 'manifest.json'),
    );
    await _register(host, external, await _writeProduct(external));

    final MangaAudioDeletion result = await deleteMangaAudioVersion(
      host,
      _bookKey,
      busy: _idle,
      stopPlayback: host.session.stopIfPlayingAny,
    );

    expect(result.registered, MangaAudioProductKind.external);
    expect(p.equals(result.externalManifest!, external.path), isTrue);
    expect(result.deletedDirs, isEmpty);
    expect(await db.getAudiobookByBookKey(_bookKey), isNull);
    expect(await db.getCuesForBook(_bookKey), isEmpty);
    expect(await external.exists(), isTrue);
    expect(
      await File(p.join(external.parent.path, 'p0b0.m4a')).exists(),
      isTrue,
    );
    await expectScriptKept();
    expect(await mangaHasAudioVersion(host, _bookKey), isFalse);
  });

  test('这一卷忙（生成 / 标注 / 导入 / 广播剧）：抛 MangaVolumeBusyException，什么都不删', () async {
    final File rendered = mangaRenderManifestFile(host, _bookKey);
    await _register(host, rendered, await _writeProduct(rendered));

    for (final MangaVolumeBusy busy in MangaVolumeBusy.values) {
      await expectLater(
        deleteMangaAudioVersion(
          host,
          _bookKey,
          busy: (String _) => busy,
          stopPlayback: host.session.stopIfPlayingAny,
        ),
        throwsA(
          isA<MangaVolumeBusyException>().having(
            (MangaVolumeBusyException e) => e.busy,
            'busy',
            busy,
          ),
        ),
      );
    }

    expect(await db.getAudiobookByBookKey(_bookKey), isNotNull);
    expect(await rendered.exists(), isTrue);
    expect(await ttsVoicingStoreFor(host).fileFor(_bookKey).exists(), isTrue);
    expect(host.session.stopped, isEmpty);
  });

  test('没有有声版本：什么都不删，结果 changed = false（幂等）', () async {
    final MangaAudioDeletion result = await deleteMangaAudioVersion(
      host,
      _bookKey,
      busy: _idle,
      stopPlayback: host.session.stopIfPlayingAny,
    );
    expect(result.changed, isFalse);
    expect(result.registered, isNull);
    await expectScriptKept();
  });
}
