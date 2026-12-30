// `music.lyrics.theme.get` / `music.lyrics.theme.set`：真库 + 临时目录里的主题存储，经操作目录调用。
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_music/fushi_music.dart' show LyricTimeline;
import 'package:path/path.dart' as p;

import 'package:fushi/src/ai/ai_music_visualizer_theme_assistant.dart';
import 'package:fushi/src/media/music/lyrics/music_lyrics_service.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_controller.dart';
import 'package:fushi/src/media/music/lyrics/visualizer/ai_theme/lyric_visualizer_ai_theme_store.dart';
import 'package:fushi/src/media/privacy/music_track_privacy.dart';
import 'package:fushi/src/models/module_id.dart';
import 'package:fushi/src/ops/ctl_music_lyrics_theme_routes.dart';
import 'package:fushi/src/ops/op_gates.dart';

import '../media/music/visualizer/visualizer_test_helpers.dart';

void main() {
  late FushiDatabase db;
  late Directory dir;
  late LyricVisualizerAiThemeStore store;
  late OpCatalog catalog;
  late Future<LyricTimeline?> Function(MusicLyricsTrackRef) lyrics;
  late bool aiOn;
  late bool readonly;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('fushi_lyrics_theme_ops_');
    addTearDown(() => dir.deleteSync(recursive: true));
    db = FushiDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db
        .into(db.musicTracks)
        .insert(
          MusicTracksCompanion.insert(
            trackUid: 't',
            path: rootRegistry.toStored(p.join(dir.path, 'song.flac')),
            title: 'Night',
            addedAt: 1,
            fileMtimeAt: 1,
            fileSize: 1,
          ),
        );
    store = LyricVisualizerAiThemeStore(directory: () async => dir);
    lyrics = (MusicLyricsTrackRef _) async => sampleWordTimeline();
    aiOn = true;
    readonly = false;
    catalog = OpCatalog(
      buildMusicLyricsThemeOpsFor(
        database: () => db,
        lyricsOf: (MusicLyricsTrackRef track) => lyrics(track),
        store: store,
        gates: OpGates.fake(
          moduleOn: (ModuleId m) => m != ModuleId.ai || aiOn,
          readonly: () => readonly,
        ),
      ),
    );
  });

  Map<String, Object?> theme(String background) => <String, Object?>{
    'dark': <String, Object?>{
      'backgroundColor': background,
      'primaryColor': '#f8fafc',
      'accentColor': '#7dd3fc',
      'secondaryColor': '#cbd5e1',
      'name': '夜空',
      'wordColors': <Object?>[
        <String, Object?>{'word': '夜空', 'color': '#ffd700'},
      ],
    },
    'animationIntensity': 'chaotic',
  };

  Future<OpInvocation> run(String id, Map<String, Object?> args) =>
      OpInvoker(catalog).invoke(
        id,
        <String, Object?>{'uid': 't', ...args},
        caller: OpCaller.model,
        captureUndo: true,
      );
  // 不另给就是「刚读完就写」。
  Future<OpInvocation> set(Map<String, Object?> args) async => run(
    'music.lyrics.theme.set',
    <String, Object?>{'revision': (await store.load('t')).revision, ...args},
  );
  Future<Map<String, Object?>> get() async =>
      (await run('music.lyrics.theme.get', const <String, Object?>{})).result!
          as Map<String, Object?>;
  Future<OpUndoOutcome> undo(OpInvocation done) =>
      catalog['music.lyrics.theme.set']!.undo!.revert(
        jsonDecode(jsonEncode(done.undo!.payload)) as Map<String, Object?>,
      );
  Matcher failure(int status) => throwsA(
    isA<CtlFailure>().having((CtlFailure f) => f.status, 'status', status),
  );
  Map<String, Object?> map(Object? v) => v! as Map<String, Object?>;

  test('读：歌词、现有主题与取值；写入后正在显示的那首立即换上，撤销放回', () async {
    final Map<String, Object?> first = await get();
    expect(first['lyrics'], contains('夜空'));
    expect(first['instrumental'], isFalse);
    expect(first['theme'], isNull);

    final LyricVisualizerAiThemeController shown =
        LyricVisualizerAiThemeController(
          resolveProvider: () => null,
          autoGenerate: () => false,
          aiEnabled: () => true,
          privacyOf: (LyricVisualizerAiThemeTrack _) async =>
              MusicTrackPrivacy.ofSource('/m/a.flac', isPluginLocked: null),
          store: store,
        );
    addTearDown(shown.dispose);
    await shown.attach(const LyricVisualizerAiThemeTrack(uid: 't'));
    expect(shown.current, isNull);

    final OpInvocation done = await set(<String, Object?>{
      'theme': theme('#101020'),
    });
    expect(map(done.result)['changed'], isTrue);
    await pumpEventQueue();
    expect(shown.current?.toJson(), map(done.result)['theme']);
    expect((await get())['theme'], map(done.result)['theme']);

    expect((await undo(done)).status, OpUndoStatus.done);
    await pumpEventQueue();
    expect(shown.current, isNull);
    expect((await get())['theme'], isNull);
  });

  test('与 AI 结果同一套校验：不在歌词里的词、非 hex、看不清的颜色逐处报告', () async {
    final Map<String, Object?> result = map(
      (await set(<String, Object?>{
        'theme': <String, Object?>{
          'dark': <String, Object?>{
            'backgroundColor': '#101020',
            'primaryColor': '#111122',
            'accentColor': 'red',
            'wordColors': <Object?>[
              <String, Object?>{'word': '月', 'color': '#ffd700'},
              <String, Object?>{'word': '夜空', 'color': '#ffd700'},
            ],
          },
          'fontStyle': 'comic',
        },
        'dryRun': true,
      })).result,
    );
    expect(
      <String>[
        for (final Object? r in result['rejected']! as List<Object?>)
          '${map(r)['path']}:${map(r)['reason']}',
      ],
      unorderedEquals(<String>[
        'fontStyle:unknown_value',
        'dark.primaryColor:low_contrast',
        'dark.accentColor:unknown_value',
        'dark.wordColors[0].word:not_in_source',
      ]),
    );
    expect((await store.load('t')).isEmpty, isTrue, reason: 'dryRun 不写');
    await expectLater(
      set(<String, Object?>{
        'theme': <String, Object?>{
          'dark': <String, Object?>{'backgroundColor': 'black'},
        },
      }),
      failure(400),
    );
  });

  test('读完之后用户生成 / 改回过 → 409、不动用户的；没带 revision 400', () async {
    final Object? read = (await get())['revision'];
    await store.change(
      't',
      (LyricVisualizerAiThemeRecord r) => r.replacedWith(
        AiMusicVisualizerTheme.fromJson(theme('#202030')),
        nowMs: 9,
      ),
    );
    final Map<String, Object?> mine = (await store.load('t')).toJson();
    for (final Map<String, Object?> args in <Map<String, Object?>>[
      <String, Object?>{'theme': theme('#101020')},
      <String, Object?>{'theme': theme('#101020'), 'dryRun': true},
      <String, Object?>{'clear': true},
    ]) {
      await expectLater(
        set(<String, Object?>{...args, 'revision': read}),
        failure(409),
      );
    }
    expect((await store.load('t')).toJson(), mine);

    // 改过又改回：看着一样，上一版已经不同，照样算变过。
    final Object? shown = (await get())['revision'];
    await store.change(
      't',
      (LyricVisualizerAiThemeRecord r) => r.reverted(nowMs: 10),
    );
    expect((await get())['revision'], isNot(shown));

    await expectLater(
      run('music.lyrics.theme.set', const <String, Object?>{'clear': true}),
      failure(400),
    );
    final OpInvocation done = await set(<String, Object?>{
      'theme': theme('#101020'),
      'revision': (await get())['revision'],
    });
    expect(map(done.result)['revision'], (await get())['revision']);
  });

  test('写后用户又生成 / 改回过 → superseded，不覆盖', () async {
    final OpInvocation done = await set(<String, Object?>{
      'theme': theme('#101020'),
    });
    await store.change(
      't',
      (LyricVisualizerAiThemeRecord r) => r.replacedWith(null, nowMs: 9),
    );
    expect((await undo(done)).status, OpUndoStatus.superseded);
    final LyricVisualizerAiThemeRecord now = await store.load('t');
    expect(now.current, isNull);
    expect(now.previous, isNotNull);
  });

  test('clear 改回封面取色；同样的主题再写不顶掉上一版', () async {
    await set(<String, Object?>{'theme': theme('#101020')});
    await set(<String, Object?>{'theme': theme('#202030')});
    final OpInvocation same = await set(<String, Object?>{
      'theme': theme('#202030'),
    });
    expect(map(same.result)['changed'], isFalse);
    final AiMusicVisualizerTheme previous = (await store.load('t')).previous!;
    expect(
      map(map(previous.toJson())['dark'])['backgroundColor'],
      startsWith('#101020'),
    );
    final OpInvocation cleared = await set(<String, Object?>{'clear': true});
    expect((await store.load('t')).current, isNull);
    expect((await undo(cleared)).status, OpUndoStatus.done);
    expect((await store.load('t')).current, isNotNull);
  });

  test('拒绝：参数不对 400、没有这首 404、歌词没查成 422', () async {
    await expectLater(set(const <String, Object?>{}), failure(400));
    await expectLater(
      set(<String, Object?>{'theme': theme('#101020'), 'clear': true}),
      failure(400),
    );
    await expectLater(
      set(<String, Object?>{'uid': 'nope', 'clear': true}),
      failure(404),
    );
    lyrics = (MusicLyricsTrackRef _) => throw const SocketException('offline');
    await expectLater(
      set(<String, Object?>{'theme': theme('#101020')}),
      failure(422),
    );
  });

  test('AI 模块关着不写（写了也不会显示）；存储只读时不写', () async {
    aiOn = false;
    await expectLater(
      set(<String, Object?>{'theme': theme('#101020')}),
      throwsA(anything),
    );
    aiOn = true;
    readonly = true;
    await expectLater(
      set(<String, Object?>{'theme': theme('#101020')}),
      throwsA(anything),
    );
    expect((await store.load('t')).isEmpty, isTrue);
  });
}
