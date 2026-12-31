import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/foundation/engine_log.dart';

/// 一张沉浸卡不必产出的媒体：用户明确不要的，加上**卡片没有字段要**的。
///
/// 抽取要重编码，是制卡慢的大头，没有字段引用的图片 / 句子音频抽出来也只是白丢（反馈
/// fvCxyVxE9l 对句子音频立的规矩，图片同理：LzfL3Q7xk1）。经沉浸制卡引擎的来源（本机
/// 视频、浏览器扩展、网页视频、galgame）都从 [resolveOmittedMiningMedia] 取。
class OmittedMiningMedia {
  const OmittedMiningMedia({
    required this.cover,
    required bool audioDeclined,
    required bool audioUnmapped,
  }) : _audioDeclined = audioDeclined,
       _audioUnmapped = audioUnmapped;

  /// 不要图片（动图 / 截图 / 片段画面）。
  final bool cover;

  final bool _audioDeclined;
  final bool _audioUnmapped;

  /// 不要句子音频。[inClip] = 这张卡出音画同步片段：声音就在图片字段的片段里，没有
  /// 字段引用 `{sentence-audio}` 也照样听得到，只有用户明确不要时才省。
  bool audio({required bool inClip}) =>
      _audioDeclined || (_audioUnmapped && !inClip);
}

/// 判定 [OmittedMiningMedia]。[omitCover] / [omitAudio] 是用户的明确选择；[fields] 是制卡
/// 字段（带本次覆盖项）；[updateNote] 是被覆写的笔记，null = 新建。
///
/// 映射读不到（卡在别的设备上建、设置读取失败）或一项都没配时当作要：空映射是「还没
/// 配置」，不是「两样都不要」。
Future<OmittedMiningMedia> resolveOmittedMiningMedia({
  required BaseAnkiRepository repo,
  required Map<String, String> fields,
  required bool omitCover,
  required bool omitAudio,
  AnkiNoteHandle? updateNote,
}) async {
  MiningFieldMappings? mappings;
  if (!(omitCover && omitAudio)) {
    try {
      mappings = await repo.effectiveFieldMappings(
        overrides: MiningRequestOverrides.readFrom(fields),
        into: updateNote == null ? null : ExistingNoteTarget.note(updateNote),
      );
      if (mappings != null && mappings.byField.isEmpty) mappings = null;
    } on Exception catch (error) {
      // 落卡会撞上同一个错误并报给用户；这里只是取媒体前的预判。
      engineLog.logDiagnostic('Anki.immersion.fieldMappings', error);
    }
  }
  return OmittedMiningMedia(
    cover: omitCover || mappings?.consumesCardImage == false,
    audioDeclined: omitAudio,
    audioUnmapped: mappings?.consumesSentenceAudio == false,
  );
}
