import 'dart:convert';

import 'package:fushi_cli/fushi_cli.dart';
import 'package:fushi/src/lookup/gal_lookup_surface_profile.dart';
import 'package:fushi/src/mining/gal_hook_session_controller.dart';
import 'package:fushi/src/mining/gal_ocr_line_source.dart';
import 'package:fushi/src/mining/galgame_text_process.dart';
import 'package:fushi/src/mining/window_capture_channel.dart';
import 'package:fushi/src/ops/ctl_game_routes.dart';
import 'package:fushi/src/sync/texthooker_service.dart';

/// 每项只拥有对应的会话字段。排除轨按 ptr、台词按 id、处理管线按线程限定身份。
enum GameSessionSetting {
  ocr({'region', 'binarize'}),
  thread({'selectedThreadKey'}),
  window({'boundWindow'}),
  track({'selectedAudioSourcePtr'}),
  exclude({'excludedAudioSourcePtrs'}),
  policy({'audioFallbackPolicy'}),
  lineTrack({'lineVoiceSourcePtr'}),
  favorite({'favorited'}),
  pipeline({'textProcessPipeline'}),
  lookup({'attachedMode'});

  const GameSessionSetting(this.fields);
  final Set<String> fields;

  Map<String, Object?> identity(GameCtlSessionSnapshot snap) =>
      <String, Object?>{
        'startedAt': snap.state.sessionStartedAt?.toIso8601String(),
        if (this == pipeline) 'thread': snap.selectedThreadKey,
        if (this == lookup) 'exe': snap.attachedExecutable,
        if (this == window) 'pid': snap.state.boundWindow?.pid,
      };

  Object? value(
    GameCtlHost host,
    GameCtlSessionSnapshot snap,
    Map key,
    Set<String> keys,
  ) {
    final GalHookSessionState state = snap.state;
    switch (this) {
      case ocr:
        if (!state.isActive || !state.isOcrMode) {
          throw const CtlFailure.notFound('OCR 会话已结束');
        }
        return <String, Object?>{
          if (keys.contains('region')) 'region': state.ocrRegion?.toJson(),
          if (keys.contains('binarize')) 'binarize': state.ocrBinarize,
        };
      case thread:
        return snap.selectedThreadKey;
      case window:
        return state.boundWindow?.hwnd;
      case track:
        return state.selectedAudioSourcePtr;
      case exclude:
        if (!snap.hasEngineSource ||
            !state.audioTracks.any((t) => t.sourcePtr == key['ptr'])) {
          throw const CtlFailure.notFound('音轨已不在会话中');
        }
        return state.excludedAudioSourcePtrs.contains(key['ptr']);
      case policy:
        return state.audioFallbackPolicy.storageKey;
      case lineTrack:
      case favorite:
        for (final TexthookerLineEntry line in snap.sessionLines) {
          if (line.id == key['id']) {
            return this == favorite
                ? line.favorited
                : host.lineVoiceSourcePtr(line.id);
          }
        }
        throw const CtlFailure.notFound('台词已不在会话中');
      case pipeline:
        return snap.textProcessPipeline.toJson();
      case lookup:
        return (snap.attachedMode ?? GalLookupSurfaceMode.auto).wireName;
    }
  }

  Object? resultValue(Map result, Set<String> keys) => switch (this) {
    ocr => <String, Object?>{for (final String k in keys) k: result[k]},
    thread || track => result['selected'],
    window => ((result['session'] as Map)['window'] as Map?)?['hwnd'],
    exclude => result['excluded'],
    policy => result['policy'],
    lineTrack => result['chosen'],
    favorite => result['favorited'],
    pipeline => result['pipeline'],
    lookup => result['mode'],
  };
}

OpUndo gameSessionUndo(GameCtlHost host, GameSessionSetting setting) => OpUndo(
  ownedFields: setting.fields,
  capture: (CtlCall call) async {
    final GameCtlSessionSnapshot snap = host.snapshot();
    final key = <String, Object?>{
      ...call.params,
      if (setting == GameSessionSetting.exclude) 'ptr': call.optInt('ptr'),
    };
    final Set<String> keys = setting == GameSessionSetting.ocr
        ? <String>{
            if (call.body['left'] != null) 'region',
            if (call.body['binarize'] != null) 'binarize',
          }
        : setting.fields;
    return <String, Object?>{
      'key': key,
      'fields': keys.toList(),
      'identity': setting.identity(snap),
      'old': setting.value(host, snap, key, keys),
    };
  },
  record: (CtlCall call, Map<String, Object?> before, Object? result) {
    final Map response = result! as Map;
    final Object? after = setting.resultValue(
      response,
      opUndoStrings(before['fields']).toSet(),
    );
    return OpUndoRecord(
      payload: <String, Object?>{
        ...before,
        'new': after,
        // 外部模式下重绑会重启会话，归属以命令返回的那一局为准。
        if (setting == GameSessionSetting.window)
          'identity': <String, Object?>{
            'startedAt': (response['session'] as Map)['startedAt'],
            'pid': ((response['session'] as Map)['window'] as Map?)?['pid'],
          },
      },
      before: _display(before['old']),
      after: _display(after),
    );
  },
  restore: ConditionalRestore((
    Map<String, Object?> payload,
    Set<String> ownedFields,
  ) async {
    final Object? rawKey = payload['key'] ?? payload['params'];
    final Map key = rawKey is Map ? rawKey : const {};
    final Set<String> fields = opUndoStrings(payload['fields']).toSet();
    // 老账本缺会话身份；仅凭相同轨号、线程名等不能证明还是原来的一局。
    if (payload['identity'] is! Map ||
        fields.isEmpty ||
        !ownedFields.containsAll(fields) ||
        (setting != GameSessionSetting.ocr &&
            !fields.containsAll(setting.fields))) {
      return const OpUndoOutcome.superseded('原会话或操作字段无法确认');
    }
    final Object? old = payload['old'];
    bool current() {
      final snap = host.snapshot();
      return jsonEncode(setting.identity(snap)) ==
              jsonEncode(payload['identity']) &&
          jsonEncode(setting.value(host, snap, key, fields)) ==
              jsonEncode(payload['new']);
    }

    // 所有异步准备都在最终比较之前；异步提交的宿主在实际落状态时再次执行 current。
    ExternalWindowInfo? window;
    if (setting == GameSessionSetting.window && old != null) {
      for (final ExternalWindowInfo w in await host.listWindows()) {
        if (w.hwnd == old) {
          window = w;
          break;
        }
      }
      if (window == null) return const OpUndoOutcome.superseded('原窗口已关闭');
    }
    if (!current()) return const OpUndoOutcome.superseded();
    final snap = host.snapshot();
    switch (setting) {
      case GameSessionSetting.ocr:
        if (fields.contains('region')) {
          final region = GalOcrRegion.fromJson((old as Map)['region']);
          if (region == null) return const OpUndoOutcome.failed('缺少原识别区域');
          host.setOcrRegion(region);
        }
        if (fields.contains('binarize')) {
          host.setOcrBinarize((old as Map)['binarize'] as bool);
        }
      case GameSessionSetting.thread:
        if (!snap.state.isActive) return const OpUndoOutcome.superseded();
        TexthookerTextThread? thread;
        if (old != null) {
          for (final TexthookerTextThread t in snap.textThreads) {
            if (t.key == old) {
              thread = t;
              break;
            }
          }
          if (thread == null) return const OpUndoOutcome.superseded('原线程已不存在');
        }
        if (!await host.selectThread(thread, ifCurrent: current)) {
          return current()
              ? const OpUndoOutcome.failed('捕获组件拒绝切换线程')
              : const OpUndoOutcome.superseded();
        }
      case GameSessionSetting.window:
        await host.bindWindow(window);
      case GameSessionSetting.track:
        if (old is! int) return const OpUndoOutcome.failed('执行前没有选中的音轨');
        if (!snap.hasEngineSource ||
            !snap.state.audioTracks.any((t) => t.sourcePtr == old)) {
          return const OpUndoOutcome.superseded('原音轨已不存在');
        }
        host.selectVoiceTrack(old);
      case GameSessionSetting.exclude:
        host.setTrackExcluded(key['ptr'] as int, old as bool);
      case GameSessionSetting.policy:
        host.setAudioFallbackPolicy(
          GalAudioFallbackPolicy.values.byName(old as String),
        );
      case GameSessionSetting.lineTrack:
        if (old is! int) return const OpUndoOutcome.failed('执行前这句没有指定音轨');
        if (!snap.hasEngineSource) return const OpUndoOutcome.superseded();
        if (!await host.setLineVoiceTrack(
          key['id'] as String,
          old,
          ifCurrent: current,
        )) {
          return current()
              ? const OpUndoOutcome.failed('原音轨已不可用')
              : const OpUndoOutcome.superseded();
        }
      case GameSessionSetting.favorite:
        if (old != payload['new'] &&
            host.toggleLineFavorite(key['id'] as String) != old) {
          return const OpUndoOutcome.superseded();
        }
      case GameSessionSetting.pipeline:
        if (!snap.state.isActive || snap.selectedThreadKey == null) {
          return const OpUndoOutcome.superseded();
        }
        await host.setTextProcessPipeline(
          GalTextProcessPipeline.fromJson(old as List),
        );
      case GameSessionSetting.lookup:
        final GalLookupSurfaceMode? mode = GalLookupSurfaceMode.fromWireName(
          old as String,
        );
        if (mode == null || snap.attachedExecutable == null) {
          return const OpUndoOutcome.superseded();
        }
        await host.setLookupMode(mode, ifCurrent: current);
        if (host.snapshot().attachedMode != mode) {
          return const OpUndoOutcome.superseded();
        }
    }
    return const OpUndoOutcome.done();
  }),
);

String? _display(Object? value) {
  if (value == null) return null;
  final String text = value is String ? value : jsonEncode(value);
  return text.length > 200 ? '${text.substring(0, 200)}…' : text;
}
