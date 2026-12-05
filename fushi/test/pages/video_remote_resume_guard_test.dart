import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi_engine/media/video/progress/video_progress_store.dart';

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
/// 2. 源码守卫：断言 `_initRemote` 读 prefs 而非硬编码 0、`onPositionWrite` 远端走
///    `_recordAndReportRemoteProgress` 而非 null。撤任一修复即转红。

FushiDatabase _testDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

/// 源码扫描的归一化：压掉全部空白，并把 tall-style 拆行补出来的尾随逗号
/// （`,)`）收回 `)`。钉调用形态本身，不钉它当天被 dart format 排成什么样。
String _flat(String v) =>
    v.replaceAll(RegExp(r'\s+'), '').replaceAll(',)', ')');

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
    final File page = File(
      'lib/src/pages/implementations/video_fushi_page.dart',
    );
    late String src;

    setUpAll(() {
      expect(page.existsSync(), isTrue);
      src = page.readAsStringSync();
    });

    String region(String startSig, String endSig) {
      final int start = src.indexOf(startSig);
      expect(start, isNonNegative, reason: 'missing region start: $startSig');
      final int end = src.indexOf(endSig, start);
      expect(end, isNonNegative, reason: 'missing region end: $endSig');
      return src.substring(start, end);
    }

    test(
      '_initRemote restores from persisted/synced position, not hardcoded 0',
      () {
        final String initRemote = region(
          'Future<void> _initRemote(RemoteVideoPlaybackBackend remote) async {',
          // 终点钉代码（倍速读取方法）而不是它上面的注释：BUG-5030 把注释改成
          // 「写入 key」后，钉注释的锚点就失配了。
          'Future<double> _readPersistedSpeed() async',
        );
        // TODO-653/885：恢复由 _loadRemoteEpisode 定（互联走三方判定 BUG-4436，其余
        // 走 _resolveRemoteInitialPositionMs 的 LWW，见下一条守卫）；首开只带卡片回看的
        // 显式起点，不预先算一份——预先算会在三方判定之外多读一次 host（评审 perf-1）。
        // 仍绝不硬编码 0（TODO-559 回归守卫保留）。
        final String initRemoteBody = region(
          'Future<void> _initRemote(RemoteVideoPlaybackBackend remote) async {',
          'Future<void> _loadRemoteStream(',
        );
        expect(
          _flat(initRemoteBody)
              .split(
                _flat(
                  'initialPositionMsOverride: widget.sourceReview?.startMs, )',
                ),
              )
              .length,
          3,
          reason:
              'initial open must leave resume resolution to _loadRemoteEpisode '
              '(collection + single/playlist call sites)',
        );
        expect(
          initRemoteBody.contains('_resolveRemoteInitialPositionMs('),
          isFalse,
          reason: 'precomputing the LWW resume reads the host a second time',
        );
        expect(
          initRemote.contains('initialPositionMs: 0'),
          isFalse,
          reason: 'remote restore must NOT hardcode 0 (the regression)',
        );
      },
    );

    test(
      'BUG-4304: episode switch / auto-advance resolves against the live host',
      () {
        // 换集 / 连播走 _loadRemoteEpisode 不带 override：必须与首开同一条判定
        // （本机库断点 vs 清单 vs 互联 host 此刻断点），不能只读本机断点——否则合集
        // 下一成员 / 播放列表下一集从本机旧断点起播，实时上报再把旧位置写回 host。
        final String loadEpisode = region(
          'Future<void> _loadRemoteStream(',
          'final RemoteVideoStreamUrls urls =',
        );
        expect(
          _flat(loadEpisode),
          contains(
            _flat(
              ': initialPositionMsOverride ?? await _resolveRemoteInitialPositionMs(client, info, identity);',
            ),
          ),
          reason: 'episode switch must resolve via the shared resume helper',
        );
        // 互联三方判定的回退值惰性求值且不再问 host（评审 perf-1）。
        expect(
          _flat(loadEpisode),
          contains(
            _flat(
              'fallback: () async => initialPositionMsOverride ?? await _resolveRemoteInitialPositionMs( client, info, identity, askHost: false, ), )',
            ),
          ),
          reason: 'three-way start must not read the host again for fallback',
        );
      },
    );

    test('onPositionWrite is wired for remote (not null)', () {
      final String region2 = region(
        'controller.setSecondaryDelayMs(',
        'if (!mounted)',
      );
      expect(
        _flat(region2).contains(
          // BUG-5012：远端写入经 _remoteTeardown 登记（客户端等它用完再关）。
          _flat(
            // 写进 controller 装载时那一程的身份（[loadSeq]），不读 await 后的当前一程。
            'final RemoteVideoPlaybackBackend remote => (String _, int posMs) => _remoteTeardown.track( '
            '() => _recordAndReportRemoteProgress(remote, loadSeq.identity, posMs), ), '
            'LocalVideoPlaybackBackend() || WebVideoPlaybackBackend() => _recordLocalProgress,',
          ),
        ),
        isTrue,
        reason: 'remote save must go through _recordAndReportRemoteProgress',
      );
      expect(
        _flat(region2).contains(_flat('RemoteVideoPlaybackBackend() => null')),
        isFalse,
        reason: 'remote save must NOT be disabled (the regression)',
      );
    });

    test('remote position helpers use the stable bookUid + episode key', () {
      // TODO-885 / BUG-1011：键经单一真相源 RemoteVideoPlaybackBackend.episodeIdentity
      // 派生（一程的身份）——单视频 / host-playlist 是 (_activeBookUid, index)，合集连播是
      // (成员 id, 0)；三种模式的行为测试见 video_playback_backend_test.dart。页面按稳定的
      // _activeBookUid 调它，绝不硬编码 / 随机。
      expect(
        _flat(src),
        contains(
          _flat(
            'remote.episodeIdentity( index, bookUid: _activeBookUid, '
            'streamBookEpisodes: _streamBookEpisodes, );',
          ),
        ),
        reason:
            'key must derive via the backend single-truth helper, off the stable bookUid',
      );
      expect(
        _flat(src),
        contains(
          _flat(
            'String get _activeBookUid =>'
            ' _discBookUid ?? _driver.episodeBookUid ?? widget.bookUid;',
          ),
        ),
        reason: '非原盘会话必须仍回落 widget.bookUid，不能改变远端断点身份',
      );
      // 读侧用这一程身份里的键读按集断点（BUG-4304：经 resolveRemoteVideoResumeMs 直接
      // 读进度表 `video_progress (uid, 集号)`）。
      expect(
        _flat(src),
        contains(
          _flat(
            'return resolveRemoteVideoResumeMs( db: appModel.database, client: client, uid: identity.progressKey.uid,',
          ),
        ),
        reason: 'read-side key must derive from the episode identity',
      );
      // 写侧（_recordAndReportRemoteProgress）用 helper 结果构造同一按集 key。
      expect(
        src.contains('VideoProgressKey(keyUid, episodeIndex: episodeIndex)'),
        isTrue,
        reason:
            'write-side key must use the same helper-derived bookUid + episode',
      );
    });

    test(
      'TODO-653: remote position is uploaded to host for cross-device sync',
      () {
        final String persist = region(
          'Future<void> _recordAndReportRemoteProgress(',
          'Future<void> _recordLocalProgress',
        );
        // 写侧仍落本机按集进度（离线可用，TODO-885 / BUG-1011：键是这一程的身份
        // [_remoteEpisodeIdentity]，合集连播按成员 id 隔离）。
        expect(
          persist.contains(
            'VideoProgressKey(keyUid, episodeIndex: episodeIndex)',
          ),
          isTrue,
          reason:
              'must still persist locally (per-episode) for offline restore',
        );
        // 且 best-effort 上报到 host（跨设备真相源），失败不抛。
        expect(
          // BUG-3490：上报经回看闸门（回看中不发），不再直调 client。
          persist.contains('_remoteReportGate.position('),
          isTrue,
          reason: 'remote position must be uploaded to host (TODO-653)',
        );
      },
    );

    test('TODO-816 / H1: host self-play writes the same progress table as the '
        'remote path (single store)', () {
      // 断点②：host 本机播放此前只写行上的 lastPositionMs、对端经 host 端点读的是另一套
      // 偏好键，client 拿不到 host 本机进度。第 3 批 H1 起本机与远端写同一张
      // `video_progress`（同一个写入口 _recordProgress），不再有两套键。
      final String persist = region(
        'Future<void> _recordLocalProgress(String uid, int posMs) async {',
        'void _prewarmNextEpisodeSubtitleCache()',
      );
      expect(
        persist.contains('_recordProgress('),
        isTrue,
        reason: 'local playback must go through the single progress writer',
      );
      expect(
        persist.contains('VideoProgressKey(episode?.uid ?? uid)'),
        isTrue,
        reason: 'single video / episode rows are keyed (uid, 0)',
      );
      expect(
        persist.contains('VideoProgressSource.localPlayback'),
        isTrue,
        reason: 'local playback records every tick (no remote threshold)',
      );
    });
  });
}
