import 'package:fushi_cli/fushi_cli.dart';

import 'package:fushi/src/media/online/host/online_write_gate.dart';
import 'package:fushi/src/ops/ctl_locked_works.dart';
import 'package:fushi/src/ops/op_describe_kit.dart';

/// 播放遥控与顶层导航（`ctl_playback_routes.dart`）的操作描述。
List<OpDescription> describePlaybackOps(OpDescribeKit kit) {
  final _PlaybackUndo u = _PlaybackUndo(kit);
  return <OpDescription>[
    // ── 播放遥控 ──────────────────────────────────────────────────────────
    const OpDescription(
      id: 'playback.status',
      method: 'GET',
      pattern: '/api/admin/playback',
      summary:
          'Current playback state of the video player page or the audiobook '
          '(title, playing, position, duration, speed, current cue).',
      params: <OpParam>[_target],
    ),
    OpDescription(
      id: 'playback.control',
      method: 'POST',
      pattern: '/api/admin/playback/control',
      summary:
          'Pause / resume / toggle playback or jump to the next / previous cue. '
          'Undo restores only the affected position or play state.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.string(
          'action',
          description: 'What to do.',
          required: true,
          enumValues: <String>['pause', 'resume', 'toggle', 'next', 'prev'],
        ),
        _target,
      ],
      undo: u.playbackPositionUndo(control: true),
    ),
    OpDescription(
      id: 'playback.seek',
      method: 'POST',
      pattern: '/api/admin/playback/seek',
      summary:
          'Seek to an absolute position in seconds, or relative (+/-) with '
          'relative=true. Undo returns to the previous position.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.number(
          'seconds',
          description: 'Target position (or offset when relative) in seconds.',
          required: true,
        ),
        OpParam.boolean(
          'relative',
          description: 'Treat seconds as an offset from the current position.',
        ),
        _target,
      ],
      undo: u.playbackPositionUndo(control: false),
    ),
    OpDescription(
      id: 'playback.rate',
      method: 'POST',
      pattern: '/api/admin/playback/rate',
      summary:
          'Set the playback speed (0.25–4; video speed is remembered per video). '
          'Undo restores the previous speed.',
      risk: OpRisk.write,
      params: const <OpParam>[
        OpParam.number(
          'rate',
          description: 'Speed multiplier 0.25–4.',
          required: true,
        ),
        _target,
      ],
      undo: u.playbackRateUndo(),
    ),
    // ── 顶层导航 ──────────────────────────────────────────────────────────
    const OpDescription(
      id: 'nav.list',
      method: 'GET',
      pattern: '/api/admin/navigation',
      summary:
          'List the top-level pages (home, books, manga, video, music, browse, '
          'dictionaries, srs, games, web, settings), which are available and '
          'which is current.',
    ),
    const OpDescription(
      id: 'nav.go',
      method: 'POST',
      pattern: '/api/admin/navigation',
      summary:
          'Switch the app to a top-level page (pop=true first closes the reader / '
          'player on top). Navigation only; changes no data.',
      params: <OpParam>[
        OpParam.string(
          'page',
          description: 'Page name from nav.list.',
          required: true,
        ),
        OpParam.boolean(
          'pop',
          description: 'Close pages stacked on top (reader, player) first.',
        ),
      ],
    ),
  ];
}

const OpParam _target = OpParam.string(
  'target',
  description:
      'Which player: video page or audiobook; default auto (video page if open).',
  enumValues: <String>['auto', 'video', 'audiobook'],
);

Map<String, Object?> _map(Object? raw) =>
    raw is Map ? raw.cast<String, Object?>() : const <String, Object?>{};

OpUndoOutcome _failure(CtlFailure failure) => failure.status == 404
    ? OpUndoOutcome.superseded(failure.message)
    : OpUndoOutcome.failed(failure.message ?? failure.code);

class _PlaybackUndo {
  _PlaybackUndo(this.kit);

  final OpDescribeKit kit;

  ConditionalRestore _guarded(
    Future<OpUndoOutcome> Function(Map<String, Object?>, Set<String>) restore,
  ) => ConditionalRestore(
    (Map<String, Object?> payload, Set<String> fields) => onlineWriteGate
        .runReentrant('playback', () => restore(payload, fields)),
  );

  // ── 播放 ────────────────────────────────────────────────────────────────

  Future<Map<String, Object?>> _playback(Object? target) async => _map(
    await kit.callRoute(
      'GET',
      '/api/admin/playback',
      body: <String, Object?>{if (target != null) 'target': target},
    ),
  );

  static Map<String, Object?> _playbackGuard(
    Map<String, Object?> status,
    String field,
  ) => <String, Object?>{
    'kind': status['kind'],
    'bookUid': status['bookUid'],
    'bookKey': status['bookKey'],
    field: status[field],
  };

  /// 播放器身份：视频看 bookUid，有声书看 bookKey。
  static bool _sameItem(Map<String, Object?> a, Map<String, Object?> b) =>
      a['kind'] == b['kind'] &&
      CtlLockedWorks.sameWork(
        a['bookUid'] ?? a['bookKey'],
        b['bookUid'] ?? b['bookKey'],
      );

  /// 控制 / 跳转的撤销：回到执行前的位置与播放状态。换了视频 / 书 → superseded。
  OpUndo playbackPositionUndo({required bool control}) => OpUndo(
    aroundRun: (Future<Object?> Function() run, Map<String, Object?> before) =>
        onlineWriteGate.runReentrant('playback', run),
    ownedFields: control
        ? const <String>{'positionMs', 'playing'}
        : const <String>{'positionMs'},
    capture: (CtlCall call) async => <String, Object?>{
      'status': await _playback(call.body['target']),
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) {
      final Map<String, Object?> status = _map(before['status']);
      return OpUndoRecord(
        payload: <String, Object?>{
          ...before,
          'field':
              control &&
                  !const <String>{'next', 'prev'}.contains(call.body['action'])
              ? 'playing'
              : 'positionMs',
          'new': <String, Object?>{
            'positionMs': _map(result)['positionMs'],
            'playing': _map(result)['playing'],
          },
        },
        before: '${status['positionMs']} ms',
        after: '${_map(result)['positionMs']} ms',
      );
    },
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      final Map<String, Object?> old = _map(payload['status']);
      if (old['active'] != true || old['positionMs'] is! num) {
        return const OpUndoOutcome.failed('nothing was playing');
      }
      try {
        final String target = '${old['kind']}';
        final Map<String, Object?> now = await _playback(target);
        if (now['active'] != true || !_sameItem(now, old)) {
          return const OpUndoOutcome.superseded('a different item is playing');
        }
        final String field = '${payload['field']}';
        if (!fields.contains(field) ||
            _map(payload['new'])[field] != now[field]) {
          return const OpUndoOutcome.superseded();
        }
        if (now[field] == old[field]) return const OpUndoOutcome.done();
        if (field == 'positionMs') {
          await kit.callRoute(
            'POST',
            '/api/admin/playback/seek',
            body: <String, Object?>{
              'target': target,
              'expected': _playbackGuard(now, field),
              'seconds': (old['positionMs']! as num) / 1000,
            },
          );
        } else {
          await kit.callRoute(
            'POST',
            '/api/admin/playback/control',
            body: <String, Object?>{
              'target': target,
              'expected': _playbackGuard(now, field),
              'action': old['playing'] == true ? 'resume' : 'pause',
            },
          );
        }
        return const OpUndoOutcome.done();
      } on CtlFailure catch (failure) {
        return failure.status == 409
            ? OpUndoOutcome.superseded(failure.message)
            : _failure(failure);
      }
    }),
  );

  OpUndo playbackRateUndo() => OpUndo(
    aroundRun: (Future<Object?> Function() run, Map<String, Object?> before) =>
        onlineWriteGate.runReentrant('playback', run),
    ownedFields: const <String>{'speed'},
    capture: (CtlCall call) async => <String, Object?>{
      'status': await _playback(call.body['target']),
    },
    record: (CtlCall call, Map<String, Object?> before, Object? result) =>
        OpUndoRecord(
          payload: <String, Object?>{...before, 'new': _map(result)['speed']},
          before: '${_map(before['status'])['speed']}x',
          after: '${_map(result)['speed']}x',
        ),
    restore: _guarded((Map<String, Object?> payload, Set<String> fields) async {
      final Map<String, Object?> old = _map(payload['status']);
      if (old['active'] != true || old['speed'] is! num) {
        return const OpUndoOutcome.failed('nothing was playing');
      }
      try {
        final String target = '${old['kind']}';
        final Map<String, Object?> now = await _playback(target);
        if (now['active'] != true ||
            !_sameItem(now, old) ||
            !OpDescribeKit.sameJson(now[fields.single], payload['new'])) {
          return const OpUndoOutcome.superseded();
        }
        await kit.callRoute(
          'POST',
          '/api/admin/playback/rate',
          body: <String, Object?>{
            'target': target,
            'rate': old['speed'],
            'expected': _playbackGuard(now, fields.single),
          },
        );
        return const OpUndoOutcome.done();
      } on CtlFailure catch (failure) {
        return failure.status == 409
            ? OpUndoOutcome.superseded(failure.message)
            : _failure(failure);
      }
    }),
  );
}
