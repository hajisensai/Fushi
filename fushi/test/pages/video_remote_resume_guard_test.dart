import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fushi_core/fushi_core.dart';
import 'package:fushi/src/models/preferences_repository.dart';

/// TODO-559 守卫：远端（在线）视频断点恢复。
///
/// 回归根因（commit a1b4dc67f 远端功能诞生即如此）：
/// - 恢复侧 `_initRemote` 硬编码 `initialPositionMs: 0`，不读任何存储；
/// - 保存侧 `onPositionWrite = _isRemote ? null : _persistPosition`，远端为 null
///   永不落库。
/// 远端在线视频在 client 本地 DB 没有 VideoBooks 行（书架不收录远端在线视频），
/// 故本地的 `VideoBooks.lastPositionMs` 链路对远端不可用。修复改用与 speed/volume
/// 同款 per-book prefs（key `video_remote_position_<bookUid>`，落 Drift preferences
/// 表跨重启保留），按稳定的 `RemoteVideoInfo.id` 存取。
///
/// 两层守卫：
/// 1. 行为往返：用真 [PreferencesRepository] 验「保存远端位置 → 重开读回到该位置」，
///    模拟修复的 [_persistRemotePosition] 写 + [_readPersistedRemotePosition] 读。
/// 2. 源码守卫：断言 `_initRemote` 读 prefs 而非硬编码 0、`onPositionWrite` 远端走
///    `_persistRemotePosition` 而非 null。撤任一修复即转红。

FushiDatabase _testDb() =>
    FushiDatabase.forTesting(DatabaseConnection(NativeDatabase.memory()));

/// 远端位置 prefs key（与 video_fushi_page.dart 的同一公式，单一真相）。
String remotePositionPrefKey(String bookUid) =>
    'video_remote_position_$bookUid';

/// 源码扫描的归一化：压掉全部空白，并把 tall-style 拆行补出来的尾随逗号
/// （`,)`）收回 `)`。钉调用形态本身，不钉它当天被 dart format 排成什么样。
String _flat(String v) =>
    v.replaceAll(RegExp(r'\s+'), '').replaceAll(',)', ')');

void main() {
  group('TODO-559 remote video resume — behavioral round-trip', () {
    late FushiDatabase db;
    late PreferencesRepository repo;

    setUp(() async {
      db = _testDb();
      repo = PreferencesRepository(db);
      await repo.loadFromDb();
    });

    tearDown(() async {
      repo.dispose();
      await db.close();
    });

    test(
      'saved remote position persists across reopen (was always 0)',
      () async {
        const String bookUid = 'video/remote-movie';
        // 远端在线视频从无 VideoBooks 行：未存过时默认 0（从头），与修复前行为一致。
        expect(
          repo.getPref(remotePositionPrefKey(bookUid), defaultValue: 0),
          0,
          reason: 'a never-watched remote video must start at 0',
        );

        // _persistRemotePosition：播放到 73210ms 时落库。
        await repo.setPref(remotePositionPrefKey(bookUid), 73210);

        // 重开：跨 PreferencesRepository 实例 reload，模拟 app 重启后再次打开。
        final PreferencesRepository repo2 = PreferencesRepository(db);
        await repo2.loadFromDb();
        addTearDown(repo2.dispose);

        // _readPersistedRemotePosition：恢复到上次位置，而不是 0。
        final int restored =
            repo2.getPref(remotePositionPrefKey(bookUid), defaultValue: 0)
                as int;
        expect(
          restored,
          73210,
          reason: 'remote resume must read back the persisted position, not 0',
        );
      },
    );

    test(
      'two remote videos keep independent positions (keyed by bookUid)',
      () async {
        await repo.setPref(remotePositionPrefKey('video/a'), 1000);
        await repo.setPref(remotePositionPrefKey('video/b'), 2000);

        final PreferencesRepository repo2 = PreferencesRepository(db);
        await repo2.loadFromDb();
        addTearDown(repo2.dispose);

        expect(
          repo2.getPref(remotePositionPrefKey('video/a'), defaultValue: 0),
          1000,
        );
        expect(
          repo2.getPref(remotePositionPrefKey('video/b'), defaultValue: 0),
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
          'Future<void> _initRemote() async {',
          // 终点钉代码（倍速写入 key getter）而不是它上面的注释：BUG-5030 把注释改成
          // 「写入 key」后，钉注释的锚点就失配了。
          'String get _speedPrefKey',
        );
        // TODO-653/885：恢复由 _loadRemoteEpisode 定（互联走三方判定 BUG-4436，其余
        // 走 _resolveRemoteInitialPositionMs 的 LWW，见下一条守卫）；首开只带卡片回看的
        // 显式起点，不预先算一份——预先算会在三方判定之外多读一次 host（评审 perf-1）。
        // 仍绝不硬编码 0（TODO-559 回归守卫保留）。
        final String initRemoteBody = region(
          'Future<void> _initRemote() async {',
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
              ': initialPositionMsOverride ?? await _resolveRemoteInitialPositionMs(info, identity);',
            ),
          ),
          reason: 'episode switch must resolve via the shared resume helper',
        );
        // 互联三方判定的回退值惰性求值且不再问 host（评审 perf-1）。
        expect(
          _flat(loadEpisode),
          contains(
            _flat(
              'fallback: () async => initialPositionMsOverride ?? await _resolveRemoteInitialPositionMs( info, identity, askHost: false, ), )',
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
            '_isRemote ? (String _, int posMs) => _remoteTeardown.track( '
            '() => _persistRemotePosition(loadSeq.identity, posMs), ) '
            ': _persistPosition',
          ),
        ),
        isTrue,
        reason: 'remote save must go through _persistRemotePosition',
      );
      expect(
        region2.contains('_isRemote ? null'),
        isFalse,
        reason: 'remote save must NOT be disabled (the regression)',
      );
    });

    test('remote position helpers use the stable bookUid + episode key', () {
      // TODO-885 / BUG-1011：键经单一真相源 _remoteEpisodeIdentity 派生（一程的身份）——
      // 单视频 / host-playlist 是 (_activeBookUid, index)，合集连播是 (成员 id, 0)。
      // 仍从稳定 id 派生、绝不硬编码/随机，与 host service / 测试共用同一按集 key 公式。
      expect(
        src.contains('EpisodeIdentity _remoteEpisodeIdentity(int index)'),
        isTrue,
        reason:
            'key must derive via single-truth helper _remoteEpisodeIdentity',
      );
      // 非合集分支回落稳定 bookUid + 传入集下标（单视频/host-playlist 零行为变化）。
      expect(
        _flat(src),
        contains(
          _flat('progressKey: EpisodeProgressKey(_activeBookUid, index),'),
        ),
        reason:
            'non-collection branch must key off the stable bookUid + episode',
      );
      expect(
        _flat(src),
        contains(
          _flat(
            'String get _activeBookUid => _discBookUid ?? _webEpisodeBookUid ?? widget.bookUid;',
          ),
        ),
        reason: '非原盘会话必须仍回落 widget.bookUid，不能改变远端断点身份',
      );
      // 读侧用这一程身份里的键读按集断点（BUG-4304：经 resolveRemoteVideoResumeMs →
      // readLocalRemoteVideoPosition 直接读库，键由它按 videoRemotePositionEpisodePrefKey
      // 构造）。
      expect(
        _flat(src),
        contains(
          _flat(
            'return resolveRemoteVideoResumeMs( db: appModel.database, client: _effectiveRemoteClient!, uid: identity.progressKey.uid,',
          ),
        ),
        reason: 'read-side key must derive from the episode identity',
      );
      // 写侧（_persistRemotePosition）用 helper 结果构造同一按集 key。
      expect(
        src.contains('videoRemotePositionEpisodePrefKey(keyUid, episodeIndex)'),
        isTrue,
        reason:
            'write-side key must use the same helper-derived bookUid + episode',
      );
    });

    test(
      'TODO-653: remote position is uploaded to host for cross-device sync',
      () {
        final String persist = region(
          'Future<void> _persistRemotePosition(',
          'Future<void> _persistPosition',
        );
        // 写侧仍落本地按集 prefs（离线可用，TODO-885 / BUG-1011：键是这一程的身份
        // [_remoteEpisodeIdentity]，合集连播按成员 id 隔离）。
        expect(
          persist.contains(
            'videoRemotePositionEpisodePrefKey(keyUid, episodeIndex)',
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

    test('TODO-816: host self-play also writes video_remote_position prefs '
        '(unified key space)', () {
      // 断点②：host 本机播放（_persistPosition 单视频路径）此前只写
      // VideoBooks.lastPositionMs，不写 video_remote_position_<uid> prefs；而
      // getVideoPosition 读 prefs → client 拉清单拿不到 host 本机进度。修复让本机
      // 单视频播放也落同一键空间（带时间戳），消除「两套键」特殊情况。
      final String persist = region(
        'Future<void> _persistPosition(String uid, int posMs) async {',
        'void _prewarmNextEpisodeSubtitleCache()',
      );
      expect(
        persist.contains('updatePosition(uid, posMs)'),
        isTrue,
        reason:
            'single video must still write lastPositionMs (backward compat)',
      );
      // TODO-885 / 统一合集 Phase 3：镜像用按集 key 函数（episodeIndex 0 等价整书 key）。
      // 拆集后每集是独立 VideoBooks 行 → 恒按集 0 镜像（不再按 _currentEpisode 分集）。
      expect(
        persist.contains('videoRemotePositionEpisodePrefKey(uid, 0)'),
        isTrue,
        reason: 'host self-play must mirror into the remote-position key space',
      );
      expect(
        persist.contains('videoRemotePositionEpisodeAtPrefKey(uid, 0)'),
        isTrue,
        reason:
            'host self-play must stamp an updatedAt for conflict resolution',
      );
    });
  });
}
