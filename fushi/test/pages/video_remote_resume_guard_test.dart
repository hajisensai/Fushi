// tests-for-changes: fushi/lib/src/pages/implementations/video_fushi/**

import 'package:analyzer/dart/ast/ast.dart';
import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

import '../helpers/dart_decl_ast.dart';

/// TODO-559 守卫：远端（在线）视频断点恢复。
///
/// 回归根因（commit a1b4dc67f 远端功能诞生即如此）：
/// - 恢复侧 `_initRemote` 硬编码 `initialPositionMs: 0`，不读任何存储；
/// - 保存侧 `onPositionWrite = _isRemote ? null : _recordLocalProgress`，远端为 null
///   永不落库。
/// 远端在线视频在 client 本地 DB 没有 VideoBooks 行（书架不收录远端在线视频），
/// 故当时改用 per-book prefs 存远端断点；第 3 批 H1 起断点统一落 `video_progress`
/// （没有视频行也能存），按稳定的 `RemoteVideoInfo.id` 存取。
///
/// 两层守卫：
/// 1. 行为往返：用真 [VideoProgressStore] 验「保存远端位置 → 重开读回到该位置」。
/// 2. 源码守卫：断言 `_loadRemoteStream` 解析按集断点 而非硬编码 0、`onPositionWrite` 远端走
///    `_recordAndReportRemoteProgress` 而非 null。撤任一修复即转红。

FushiDatabase _testDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

void main() {
  group('TODO-559 remote video resume — behavioral round-trip', () {
    late FushiDatabase db;

    setUp(() => db = _testDb());

    tearDown(() => db.close());

    test(
      'saved remote position persists across reopen (was always 0)',
      () async {
        const VideoProgressKey key = VideoProgressKey('video/remote-movie');
        // 远端在线视频从无 VideoBooks 行：未存过时默认 0（从头），与修复前行为一致。
        expect(
          (await VideoProgressStore(db).read(key)).positionMs,
          0,
          reason: 'a never-watched remote video must start at 0',
        );

        // _recordAndReportRemoteProgress：播放到 73210ms 时落库。
        await VideoProgressStore(
          db,
        ).record(key, 73210, source: VideoProgressSource.remotePlayback);

        // 重开：另一个 store 实例从库里读，模拟 app 重启后再次打开。
        expect(
          (await VideoProgressStore(db).read(key)).positionMs,
          73210,
          reason: 'remote resume must read back the persisted position, not 0',
        );
      },
    );

    test(
      'two remote videos keep independent positions (keyed by bookUid)',
      () async {
        final VideoProgressStore store = VideoProgressStore(db);
        await store.putPosition(
          const VideoProgressKey('video/a'),
          positionMs: 1000,
          at: 1,
        );
        await store.putPosition(
          const VideoProgressKey('video/b'),
          positionMs: 2000,
          at: 1,
        );
        final VideoProgressStore reopened = VideoProgressStore(db);
        expect(
          (await reopened.read(const VideoProgressKey('video/a'))).positionMs,
          1000,
        );
        expect(
          (await reopened.read(const VideoProgressKey('video/b'))).positionMs,
          2000,
        );
      },
    );
  });

  group('TODO-559 remote video resume — source guards', () {
    final DartSource page = DartSource.library(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    FunctionBody body(String name) =>
        page.body(name, owner: '_VideoFushiPageState');
    final FunctionBody load = body('_loadRemoteStream');
    final FunctionBody persist = body('_recordAndReportRemoteProgress');
    test('首开只传回看起点，断点由实际载入流程解析', () {
      final FunctionBody init = body('_initRemote');
      final List<Expression> opens = callsNamed(init, '_openRemoteEpisode');
      expect(opens, hasLength(2), reason: '合集和单视频 / 播放列表');
      for (final Expression open in opens) {
        expect(
          namedArgumentNodes(
            open,
            'initialPositionMsOverride',
          ).single.toSource(),
          'widget.sourceReview?.startMs',
        );
      }
      expect(
        namedArgumentNodes(
          callsNamed(body('_openRemoteEpisode'), '_loadRemoteStream').single,
          'initialPositionMsOverride',
        ).single.toSource(),
        'initialPositionMsOverride',
        reason: '起点原样转交，不改写成常量',
      );
      for (final FunctionBody step in [
        init,
        body('_openRemoteEpisode'),
        body('_reloadRemoteEpisode'),
      ]) {
        expect(
          callsNamed(step, '_resolveRemoteInitialPositionMs'),
          isEmpty,
          reason: '首开预先解析会多读一次 host',
        );
      }
      for (final FunctionBody step in [
        init,
        body('_openRemoteEpisode'),
        body('_reloadRemoteEpisode'),
        load,
      ]) {
        expect(
          namedArgumentNodes(
            step,
            'initialPositionMs',
          ).map((e) => e.toSource()),
          isNot(contains('0')),
        );
      }
      expect(
        namedArgumentNodes(
          callsNamed(load, '_applyLoad').single,
          'initialPositionMs',
        ).single.toSource(),
        'initialPositionMs',
      );
    });

    test('BUG-4304：换集与连播解析最新断点，三方判定回退不重复请求 host', () {
      final Expression position = variableInitializerIn(
        load,
        'initialPositionMs',
      );
      expect(
        position.end,
        lessThan(variableInitializerIn(load, 'urls').offset),
      );
      final ConditionalExpression choice = nodesOf<ConditionalExpression>(
        load,
      ).singleWhere((node) => node.condition.toSource() == 'startHost != null');
      final ConditionalExpression outer = position as ConditionalExpression;
      expect(outer.condition.toSource(), '_liveChannel', reason: '只有直播从 0 起播');
      expect(choice, outer.elseExpression);
      expect(
        sameCode(
          choice.elseExpression.toSource(),
          'initialPositionMsOverride ?? await _resolveRemoteInitialPositionMs(client, info, identity)',
        ),
        isTrue,
      );
      final Expression fallback = namedArgumentNodes(
        choice.thenExpression,
        'fallback',
      ).single;
      expect(
        sameCode(
          fallback.toSource(),
          '() async => initialPositionMsOverride ?? await _resolveRemoteInitialPositionMs(client, info, identity, askHost: false)',
        ),
        isTrue,
      );
    });

    test('onPositionWrite 按载入时的身份登记远端进度，本地和网页仍共用本地写入', () {
      final AssignmentExpression write =
          nodesOf<AssignmentExpression>(body('_applyLoad')).singleWhere(
            (a) => a.leftHandSide.toSource() == 'controller.onPositionWrite',
          );
      expect(write.operator.lexeme, '=');
      expect(
        write.rightHandSide.toSource(),
        '_positionWriterFor(session, loadedQuality)',
      );
      // 与「播放器换成这一档」同一刻换：控制器在 load 返回之前就起了位置节拍，等收尾再换，
      // 新流的头几拍会走上一条流的闭包（BUG-6968）。
      final Expression load = callsNamed(body('_applyLoad'), 'load')
          .singleWhere(
            (Expression call) => call.toSource().startsWith('controller.load('),
          );
      expect(write.end, lessThan(load.offset));
      final FunctionBody writer = body('_positionWriterFor');
      final SwitchExpression routes =
          variableInitializerIn(writer, 'recordPosition') as SwitchExpression;
      // 外面只多一层画质档记账（BUG-6968），写入本身原样转给按来源分流的那一支。
      final String writerCode = normalizeCode(writer.toSource());
      expect(
        writerCode,
        contains(
          normalizeCode(
            'if (quality == null || recordPosition == null) return recordPosition;',
          ),
        ),
      );
      expect(
        writerCode,
        contains(
          normalizeCode(
            'return (String uid, int posMs) { quality.notePlaying(posMs); '
            'return recordPosition(uid, posMs); };',
          ),
        ),
      );
      expect(routes.expression.toSource(), '_backend');
      final String code = normalizeCode(routes.toSource());
      expect(
        code,
        contains(
          normalizeCode(
            'final RemoteVideoPlaybackBackend remote => (String _, int posMs) => _remoteTeardown.track( '
            '() => _recordAndReportRemoteProgress(remote, session.identity, posMs), ), '
            'LocalVideoPlaybackBackend() || WebVideoPlaybackBackend() => _recordLocalProgress',
          ),
        ),
      );
      expect(
        code,
        isNot(contains(normalizeCode('RemoteVideoPlaybackBackend() => null'))),
      );
    });

    test('按集断点读写使用同一身份的稳定键', () {
      expect(
        sameCode(
          variableInitializerIn(
            body('_openRemoteEpisode'),
            'identity',
          ).toSource(),
          'remote.episodeIdentity(index, bookUid: _activeBookUid, streamBookEpisodes: _streamBookEpisodes)',
        ),
        isTrue,
      );
      expect(
        sameCode(
          body('_activeBookUid').toSource(),
          '=> _discBookUid ?? _driver.episodeBookUid ?? widget.bookUid;',
        ),
        isTrue,
      );
      final Expression read = callsNamed(
        body('_resolveRemoteInitialPositionMs'),
        'resolveRemoteVideoResumeMs',
      ).single;
      expect(read.parent, isA<ReturnStatement>());
      for (final MapEntry<String, String> arg in const {
        'db': 'appModel.database',
        'client': 'client',
        'uid': 'identity.progressKey.uid',
      }.entries) {
        expect(namedArgumentNodes(read, arg.key).single.toSource(), arg.value);
      }
      expect(
        variableInitializerIn(persist, 'keyUid').toSource(),
        'identity.progressKey.uid',
      );
      expect(
        variableInitializerIn(persist, 'episodeIndex').toSource(),
        'identity.progressKey.episodeIndex',
      );
    });

    test('TODO-653：远端进度按集落库并经回看闸门上报', () {
      final Expression record = callsNamed(persist, '_recordProgress').single;
      expect(
        countExpressions(
          record,
          'VideoProgressKey(keyUid, episodeIndex: episodeIndex)',
        ),
        1,
      );
      expect(
        callsNamed(
          persist,
          'position',
        ).where((e) => e.toSource().startsWith('_remoteReportGate.position(')),
        hasLength(1),
      );
    });

    test('TODO-816：host 本机播放使用同一进度写入口', () {
      final Expression record = callsNamed(
        body('_recordLocalProgress'),
        '_recordProgress',
      ).single;
      expect(
        countExpressions(record, 'VideoProgressKey(episode?.uid ?? uid)'),
        1,
      );
      expect(
        namedArgumentNodes(record, 'source').single.toSource(),
        'VideoProgressSource.localPlayback',
      );
    });
  });
}
