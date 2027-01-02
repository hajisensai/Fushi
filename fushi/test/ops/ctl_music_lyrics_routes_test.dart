// 音乐歌词在线搜索 + 选用的操作（BUG-5123 第三批）：真库 + 真解析（Rust），LRCLIB 与歌词插件给假的。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show DatabaseConnection, Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/music/lyrics/music_lyrics_sources.dart';
import 'package:fushi_engine/media/music/music_plugin_identity.dart';
import 'package:fushi_music/fushi_music.dart';

import 'package:fushi/src/media/music/lyrics/lrclib_client.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi/src/media/music/music_output_backend.dart'
    show MusicPlayItem;
import 'package:fushi/src/media/privacy/media_visibility.dart';
import 'package:fushi/src/ops/ctl_music_lyrics_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';

import '../helpers/music_ctl_fakes.dart';

const String _search = 'music.lyrics.search';
const String _apply = 'music.lyrics.apply';

final class _LockablePluginDb extends FushiDatabase {
  _LockablePluginDb()
    : super.forTesting(DatabaseConnection(NativeDatabase.memory()));

  final Set<String> lockedPlugins = <String>{};

  @override
  Set<String> lockedMusicPluginIds() => Set<String>.unmodifiable(lockedPlugins);
}

void main() {
  late _LockablePluginDb db;
  late MusicLyricsService service;
  late List<FushiOp> ops;
  late List<MusicPlayItem> playing;

  /// 插件这一刻给的歌词正文（null = 插件报错）。
  late String? pluginText;
  late List<String> keywords;
  late List<String> changed;

  setUp(() async {
    db = _LockablePluginDb();
    addTearDown(MediaLockSession.instance.resetForTest);
    await seedMusicLibrary(db);
    playing = <MusicPlayItem>[];
    pluginText = '[00:01.00]沈むように\n[00:03.00]溶けてゆくように';
    keywords = <String>[];
    changed = <String>[];
    service = MusicLyricsService(
      database: () => db,
      lrclib: LrclibClient(
        transport: (Uri _) async => (status: 200, body: '[]'),
      ),
      onlineEnabled: () => true,
      readEmbedded: (String _, int? _) async => <EmbeddedLyrics>[],
      parse: (Uint8List b, String hint, int? d) async =>
          FushiLyrics.parse(b, hint: hint, durationMs: d),
      pluginSearch:
          (
            String id,
            String title, {
            String? artist,
            String? album,
            int? durationMs,
            String? query,
          }) async {
            keywords.add('$title|$artist');
            if (pluginText == null) throw const SocketException('boom');
            return <MusicPluginLyricsCandidate>[
              MusicPluginLyricsCandidate(
                title: title,
                artist: artist ?? '',
                ref: const <String, Object?>{'id': 1},
              ),
            ];
          },
      pluginFetch: (String id, Object ref) async => MusicPluginLyrics(
        original: MusicPluginLyricText(format: 'lrc', text: pluginText!),
      ),
      providers: () async => <String>['demo'],
    );
    service.generatedUpdates.listen(changed.add);
    ops = buildMusicLyricsOpsFor(
      database: () => db,
      service: () => service,
      gates: OpGates.fake(moduleOn: (_) => true, readonly: () => false),
      playingTracks: () => playing,
      remoteAvailable: true,
    );
  });
  tearDown(() => db.close());

  FushiOp opOf(String id) => ops.singleWhere((FushiOp o) => o.id == id);

  Future<({Map<Object?, Object?> value, OpUndoRecord? undo})> run(
    String id,
    Map<String, Object?> args,
  ) async {
    final OpInvocation r = await OpInvoker(
      OpCatalog(ops),
    ).invoke(id, args, captureUndo: opOf(id).undo != null);
    return (value: r.result! as Map<Object?, Object?>, undo: r.undo);
  }

  Future<OpUndoStatus> revert(OpUndoRecord record) async =>
      (await opOf(_apply).undo!.revert(record.storagePayload)).status;

  Future<Map<Object?, Object?>> firstCandidate([
    Map<String, Object?> extra = const <String, Object?>{},
  ]) async {
    final Map<Object?, Object?> value = (await run(_search, <String, Object?>{
      'uid': 't-1',
      ...extra,
    })).value;
    return (value['candidates']! as List<Object?>).first!
        as Map<Object?, Object?>;
  }

  Future<OpUndoRecord> applyFirst() async =>
      (await run(_apply, <String, Object?>{
        'uid': 't-1',
        'candidate': (await firstCandidate())['id'],
      })).undo!;

  Matcher fails(int status, [String? code]) => throwsA(
    isA<CtlFailure>()
        .having((CtlFailure f) => f.status, 'status', status)
        .having((CtlFailure f) => f.code, 'code', code ?? anything),
  );

  test('搜索：列候选与预览，不落库；关键词可换，空艺人 = 不限', () async {
    final Map<Object?, Object?> c = await firstCandidate();
    expect(c['source'], MusicLyricsSource.lyricsPlugin('demo'));
    expect(c['lines'], 2);
    expect(c['preview'], <String>['沈むように', '溶けてゆくように']);
    expect(c['id'], startsWith('${c['source']}#'));
    expect((await firstCandidate())['id'], c['id'], reason: '同一份内容标识不变');
    expect(await db.select(db.musicLyrics).get(), isEmpty);
    expect(keywords.first, '夜に駆ける|YOASOBI');

    keywords.clear();
    await firstCandidate(<String, Object?>{'title': 'Racing', 'artist': 'X'});
    expect(keywords.first, 'Racing|X');
    keywords.clear();
    await firstCandidate(<String, Object?>{'title': 'Racing', 'artist': ''});
    expect(keywords.first, isNot(contains('YOASOBI')));
  });

  test('选用写成手动指定并通知界面；原先没有手动指定时撤销就删掉', () async {
    final OpUndoRecord undo = await applyFirst();
    final MusicLyricRow row = (await service.userChoice('t-1'))!;
    expect(utf8.decode(row.raw), contains('溶けてゆくように'));
    await pumpEventQueue();
    expect(changed, <String>['t-1']);
    expect(await revert(undo), OpUndoStatus.done);
    expect(await service.userChoice('t-1'), isNull);
    await pumpEventQueue();
    expect(changed, <String>['t-1', 't-1']);
  });

  test('原先有手动指定：撤销放回那份（内容与偏移），修改时刻只往前走', () async {
    await applyFirst();
    await (db.update(
      db.musicLyrics,
    )).write(const MusicLyricsCompanion(offsetMs: Value<int>(250)));
    final MusicLyricRow before = (await service.userChoice('t-1'))!;
    pluginText = '[00:01.00]別の歌詞';
    final OpUndoRecord undo = await applyFirst();
    final MusicLyricRow applied = (await service.userChoice('t-1'))!;
    expect(utf8.decode(applied.raw), contains('別の歌詞'));
    expect(await revert(undo), OpUndoStatus.done);
    final MusicLyricRow back = (await service.userChoice('t-1'))!;
    expect(back.raw, before.raw);
    expect(back.format, before.format);
    expect(back.offsetMs, 250);
    expect(back.updatedAt, greaterThan(applied.updatedAt));
  });

  test('之后换过来源 / 调过偏移 / 已重置：superseded，不动现在的', () async {
    final OpUndoRecord first = await applyFirst();
    pluginText = '[00:01.00]別の歌詞';
    final OpUndoRecord second = await applyFirst();
    expect(await revert(first), OpUndoStatus.superseded);
    expect(
      utf8.decode((await service.userChoice('t-1'))!.raw),
      contains('別の歌詞'),
    );
    await (db.update(
      db.musicLyrics,
    )).write(const MusicLyricsCompanion(offsetMs: Value<int>(500)));
    expect(await revert(second), OpUndoStatus.superseded);
    await service.clearUserEdit('t-1');
    expect(await revert(second), OpUndoStatus.superseded);
    expect(await service.userChoice('t-1'), isNull);
  });

  test('失败码：没有的 / 上锁的曲目、对不上的候选 404，来源全失败 502', () async {
    final Object? id = (await firstCandidate())['id'];
    await expectLater(
      run(_search, <String, Object?>{'uid': 'nope'}),
      fails(404),
    );
    await expectLater(run(_apply, <String, Object?>{'uid': 't-1'}), fails(400));
    // 来源的内容变了：旧标识认不出，不悄悄换成别的。
    pluginText = '[00:01.00]別の歌詞';
    await expectLater(
      run(_apply, <String, Object?>{'uid': 't-1', 'candidate': id}),
      fails(404),
    );
    expect(await service.userChoice('t-1'), isNull);
    pluginText = null;
    await expectLater(
      run(_search, <String, Object?>{'uid': 't-1'}),
      fails(502, 'upstream_failed'),
    );
    await db.setMediaLocked(TagHostKind.musicAlbum, 'al-1', true);
    await expectLater(
      run(_search, <String, Object?>{'uid': 't-1'}),
      fails(404),
    );
  });

  test('BUG-7099 播放队列与远程入库插件曲目支持在线搜词 / 选用 / 撤销，上锁插件仍 404', () async {
    final String uid = musicPluginTrackUid('moe.fushi.netease', 'song-9');
    playing = <MusicPlayItem>[
      MusicPlayItem(
        trackUid: uid,
        path: musicPluginTrackPath('moe.fushi.netease', 'song-9'),
        title: '脳裏上のクラッカー',
        artist: 'ずっと真夜中でいいのに。',
      ),
    ];
    final Map<Object?, Object?> searchRes = (await run(
      _search,
      <String, Object?>{'uid': uid},
    )).value;
    final Map<Object?, Object?> first =
        (searchRes['candidates']! as List<Object?>).first!
            as Map<Object?, Object?>;
    expect(keywords.last, '脳裏上のクラッカー|ずっと真夜中でいいのに。');

    final OpUndoRecord undo = (await run(_apply, <String, Object?>{
      'uid': uid,
      'candidate': first['id'],
    })).undo!;
    expect(await service.userChoice(uid), isNotNull);
    expect(await revert(undo), OpUndoStatus.done);
    expect(await service.userChoice(uid), isNull);

    // 上锁插件曲目 404。
    db.lockedPlugins.add('moe.fushi.netease');
    await expectLater(run(_search, <String, Object?>{'uid': uid}), fails(404));
    MediaLockSession.instance.unlock();
    expect(
      (await run(_search, <String, Object?>{'uid': uid})).value['uid'],
      uid,
    );
  });
}
