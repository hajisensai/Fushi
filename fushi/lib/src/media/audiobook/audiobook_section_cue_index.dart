import 'package:fushi_audio/fushi_audio.dart';
import 'package:fushi_compute/fushi_compute.dart' show StudyOffset;

/// 目录项在正文里的位置：章（EPUB section 下标）+ 章内学习单位偏移（≤ 0 = 章首）。
typedef SectionCueAnchor = ({int section, StudyOffset from});

/// 全书 cue 按章分好的预解码索引：同一份 cue 列表只解码一遍，按章查询只看本章的 cue。
///
/// 只收 `fushi-cue://` 片段（[SubtitleRematchCodec]），保持原列表顺序。时间不进索引
/// ——TTS 朗读会就地改 cue 的时长，全书起点由调用方按当前时间轴给（`globalMsOf`）。
///
/// 失效按 [source] 列表**身份**判定，理由同 `AudioCueOffsetIndex`：播放器手里的 cue
/// 列表只整表替换，片段不在表里原地改写。
class AudiobookSectionCueIndex {
  AudiobookSectionCueIndex._(this.source, this._bySection);

  factory AudiobookSectionCueIndex.build(List<AudioCue> source) {
    final Map<int, List<_SectionCue>> bySection = <int, List<_SectionCue>>{};
    for (final AudioCue cue in source) {
      final SubtitleRematchFragment? fragment = SubtitleRematchCodec.tryDecode(
        cue.textFragmentId,
      );
      if (fragment == null) continue;
      (bySection[fragment.sectionIndex] ??= <_SectionCue>[]).add((
        cue: cue,
        fragment: fragment,
      ));
    }
    return AudiobookSectionCueIndex._(source, bySection);
  }

  /// 建索引时的 cue 列表（按身份比较）。
  final List<AudioCue> source;
  final Map<int, List<_SectionCue>> _bySection;

  /// 某章按全书时间最早的一句（同时刻取列表靠前的）；该章没有 cue → null。
  AudioCue? firstCue(int section, int Function(AudioCue cue) globalMsOf) {
    AudioCue? best;
    int bestMs = 0;
    for (final _SectionCue entry in _bySection[section] ?? const []) {
      final int ms = globalMsOf(entry.cue);
      if (best == null || ms < bestMs) {
        best = entry.cue;
        bestMs = ms;
      }
    }
    return best;
  }

  /// [anchors] 各自的起点 cue（与 [anchors] 等长同序）：该章里章内偏移 ≥ 锚点的 cue 中
  /// 按全书时间最早的一句；锚在章首就是 [firstCue]。
  ///
  /// cue 片段是可匹配坐标，经 [studyOffsetOf] 换成学习单位再与锚点比；换算不出的 cue
  /// 不参与比较（拿可匹配坐标顶替是跨口径比较，BUG-2333 那一类）。一章的 cue 只换算
  /// 一遍，由这章的全部锚点共用。
  List<AudioCue?> startCues(
    List<SectionCueAnchor> anchors, {
    required StudyOffset? Function(SubtitleRematchFragment fragment)
    studyOffsetOf,
    required int Function(AudioCue cue) globalMsOf,
  }) {
    final Map<int, AudioCue?> firsts = <int, AudioCue?>{};
    final Map<int, _SectionStarts> starts = <int, _SectionStarts>{};
    return <AudioCue?>[
      for (final SectionCueAnchor anchor in anchors)
        anchor.from.value <= 0
            ? firsts.putIfAbsent(
                anchor.section,
                () => firstCue(anchor.section, globalMsOf),
              )
            : starts
                  .putIfAbsent(
                    anchor.section,
                    () => _SectionStarts.build(
                      _bySection[anchor.section] ?? const <_SectionCue>[],
                      studyOffsetOf,
                      globalMsOf,
                    ),
                  )
                  .earliestFrom(anchor.from),
    ];
  }
}

typedef _SectionCue = ({AudioCue cue, SubtitleRematchFragment fragment});
typedef _PlacedCue = ({AudioCue cue, StudyOffset offset, int ms, int order});

/// 一章里「偏移 ≥ x 的 cue 中最早的一句」：按偏移排序后的后缀最小值，查询二分。
class _SectionStarts {
  _SectionStarts._(this._offsets, this._earliest);

  factory _SectionStarts.build(
    List<_SectionCue> cues,
    StudyOffset? Function(SubtitleRematchFragment fragment) studyOffsetOf,
    int Function(AudioCue cue) globalMsOf,
  ) {
    final List<_PlacedCue> placed = <_PlacedCue>[];
    for (final _SectionCue entry in cues) {
      final StudyOffset? offset = studyOffsetOf(entry.fragment);
      if (offset == null) continue;
      placed.add((
        cue: entry.cue,
        offset: offset,
        ms: globalMsOf(entry.cue),
        order: placed.length,
      ));
    }
    placed.sort(
      (_PlacedCue a, _PlacedCue b) => a.offset.value.compareTo(b.offset.value),
    );
    final List<StudyOffset> offsets = <StudyOffset>[
      for (final _PlacedCue cue in placed) cue.offset,
    ];
    // 就地改成后缀最早：placed[i] = 偏移 ≥ offsets[i] 的 cue 里最早的一句（同时刻取
    // 列表靠前的）。
    for (int i = placed.length - 2; i >= 0; i--) {
      final _PlacedCue later = placed[i + 1];
      final _PlacedCue here = placed[i];
      if (later.ms < here.ms ||
          (later.ms == here.ms && later.order < here.order)) {
        placed[i] = later;
      }
    }
    return _SectionStarts._(offsets, <AudioCue>[
      for (final _PlacedCue cue in placed) cue.cue,
    ]);
  }

  final List<StudyOffset> _offsets;
  final List<AudioCue> _earliest;

  AudioCue? earliestFrom(StudyOffset from) {
    int low = 0;
    int high = _offsets.length;
    while (low < high) {
      final int mid = (low + high) >> 1;
      if (_offsets[mid] < from) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low < _earliest.length ? _earliest[low] : null;
  }
}
