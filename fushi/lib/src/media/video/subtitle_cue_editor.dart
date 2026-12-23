/// 手改单条字幕的写入口：一句话改了哪几样 → 覆盖层表 `video_subtitle_text_overrides`。
///
/// 字幕列表行菜单与字幕工作台的每一种改动（改文字、改起止、还原）都走
/// [SubtitleCueEditor] 的同一条队列，两条约束只在这里写一次：
/// - **写到这一句自己的字幕源名下**：键跟着句子走（[SubtitleCueLayer]），不是写库那一刻
///   播放器正用着的源。打字、排队期间字幕可能被换掉（生成完成自动换源、换集）；
/// - **只动给出的那几样**：一行同时装着文本、起点、终点，每次整行写。轮到时从库里读这一
///   行的现值再合并，后一次不会用旧值盖掉前一次，还原也不会被排在它前面的改动写回来。
library;

import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_core/fushi_core.dart';

import 'package:fushi/src/media/video/subtitle_text_override.dart';

/// 一句字幕能手改的三样。
enum SubtitleCueField { text, start, end }

class SubtitleCueEditor {
  SubtitleCueEditor({
    required FushiDatabase database,
    required SubtitleOverrideKeys Function() currentKeys,
    required Future<void> Function(SubtitleOverrideKeys keys) onWritten,
    required void Function(Object error, StackTrace stack) onFailed,
    int Function()? nowMs,
  }) : _database = database,
       _currentKeys = currentKeys,
       _onWritten = onWritten,
       _onFailed = onFailed,
       _nowMs = nowMs ?? _wallClockMs;

  static int _wallClockMs() => DateTime.now().millisecondsSinceEpoch;

  final FushiDatabase _database;

  /// 播放器此刻用着的那一层；只给没有登记过归属的句子兜底。
  final SubtitleOverrideKeys Function() _currentKeys;

  /// [keys] 那一层写完了：播放器用的还是它就重读一遍。
  final Future<void> Function(SubtitleOverrideKeys keys) _onWritten;
  final void Function(Object error, StackTrace stack) _onFailed;
  final int Function() _nowMs;

  Future<void> _queue = Future<void>.value();

  /// 改 [cue] 的文本 / 起点 / 终点（字幕时间轴毫秒），没给的保持库里现在的值。写成了返回
  /// true。
  Future<bool> edit(AudioCue cue, {String? text, int? startMs, int? endMs}) =>
      _enqueue(
        cue,
        (AudioCue source, SubtitleCueOverride? now) =>
            SubtitleCueOverride.resolved(
              source: source,
              text: text ?? now?.text ?? source.text,
              startMs: startMs ?? now?.startMs ?? source.startMs,
              endMs: endMs ?? now?.endMs ?? source.endMs,
            ),
      );

  /// 把 [cue] 的 [fields] 换回字幕源里的（默认全部）。写成了返回 true。
  Future<bool> restore(
    AudioCue cue, {
    Set<SubtitleCueField> fields = const <SubtitleCueField>{
      SubtitleCueField.text,
      SubtitleCueField.start,
      SubtitleCueField.end,
    },
  }) => _enqueue(cue, (AudioCue source, SubtitleCueOverride? now) {
    T keep<T>(SubtitleCueField field, T? edited, T original) =>
        fields.contains(field) ? original : edited ?? original;
    return SubtitleCueOverride.resolved(
      source: source,
      text: keep(SubtitleCueField.text, now?.text, source.text),
      startMs: keep(SubtitleCueField.start, now?.startMs, source.startMs),
      endMs: keep(SubtitleCueField.end, now?.endMs, source.endMs),
    );
  });

  Future<bool> _enqueue(
    AudioCue cue,
    SubtitleCueOverride? Function(AudioCue source, SubtitleCueOverride? now)
    next,
  ) {
    final AudioCue source = cue.uneditedCue ?? cue;
    final SubtitleCueLayer? layer = SubtitleCueLayer.of(source);
    final SubtitleOverrideKeys? unbound = layer?.keys == null
        ? _currentKeys()
        : null;
    final Future<bool> done = _queue.then((_) async {
      final SubtitleOverrideKeys keys = layer?.keys ?? unbound!;
      try {
        await _write(keys, source, next);
      } catch (error, stack) {
        // 一次写失败不能把后面排着的一起带走。
        _onFailed(error, stack);
        return false;
      }
      await _onWritten(keys);
      return true;
    });
    _queue = done;
    return done;
  }

  Future<void> _write(
    SubtitleOverrideKeys keys,
    AudioCue source,
    SubtitleCueOverride? Function(AudioCue source, SubtitleCueOverride? now)
    next,
  ) async {
    final SubtitleCueOverride? now = SubtitleCueOverrides.fromRows(
      await _database.getVideoSubtitleTextOverrides(
        videoKey: keys.videoKey,
        sourceKey: keys.sourceKey,
      ),
    ).overrideFor(source.startMs, source.text);
    final SubtitleCueOverride? edit = next(source, now);
    if (edit == null) {
      await _database.deleteVideoSubtitleTextOverride(
        videoKey: keys.videoKey,
        sourceKey: keys.sourceKey,
        startMs: source.startMs,
        originalText: source.text,
      );
      return;
    }
    await _database.upsertVideoSubtitleTextOverride(
      VideoSubtitleTextOverridesCompanion.insert(
        videoKey: keys.videoKey,
        sourceKey: keys.sourceKey,
        startMs: source.startMs,
        originalText: source.text,
        editedText: edit.text ?? source.text,
        editedEndMs: Value<int?>(edit.endMs),
        editedStartMs: Value<int?>(edit.startMs),
        updatedAt: _nowMs(),
      ),
    );
  }
}
