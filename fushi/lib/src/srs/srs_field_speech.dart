/// 笔记编辑器里「用 TTS 生成」音频的取字口径：一个音频字段该念哪个文字字段、念什么字。
///
/// 只服务用户在编辑器里**主动点按钮**生成音频；制卡时自动生成例句音频
/// 见 creator/mining_sentence_tts.dart（原声抽取失败的卡不生成，BUG-172）。
library;

import 'package:fushi_anki/fushi_anki_core.dart'
    show FushiCardFields, FushiFieldRole;

/// 音频字段 [audioFieldName] 的朗读来源字段名（按优先级，取第一个非空的）；
/// 空表 = 这个音频字段没有已知的文字来源，不提供 TTS。
///
/// 按字段角色匹配（Lapis 名与 Fushi 卡片名都认，[FushiFieldRole.ofFieldName]），不限于内置
/// 笔记类型：从 Anki 导入的 Lapis 牌组同样适用。单词音频优先念读音、没有读音才念
/// 词头，与制卡单词音频兜底同一口径（`wordAudioTtsText`）。
List<String> srsSpeechSourceFieldNames(String audioFieldName) =>
    switch (FushiFieldRole.ofFieldName(audioFieldName)) {
      FushiFieldRole.termAudio => <String>[
        FushiFieldRole.termReading.fushiCardName,
        FushiFieldRole.term.fushiCardName,
      ],
      FushiFieldRole.sentenceAudio => <String>[
        FushiFieldRole.sentence.fushiCardName,
      ],
      _ => const <String>[],
    };

/// [srsSpeechSourceFieldNames] 里的一个名字是否指 [fieldName]（新旧名都认）。
bool srsIsSpeechSourceField(String sourceName, String fieldName) =>
    FushiCardFields.canonical(fieldName) == sourceName;

// 念哪段文字（去注音 / 标签 / `[sound:]`、解实体、收空白）只有一份实现：引擎
// `srsTtsSpeechText`（fushi_engine/srs/srs_card_tts.dart），复习卡面朗读键与这里的「用 TTS 生成」共用。

/// 编辑页按 [srsSpeechSourceFieldNames] 的优先级，从笔记的 [fields]（字段名 → 值）里
/// 挑出音频字段 [audioFieldName] 的朗读来源。没有来源返回空表。
List<T> srsSpeechSourcesOf<T>(
  String audioFieldName,
  Iterable<({String name, T value})> fields,
) => <T>[
  for (final String source in srsSpeechSourceFieldNames(audioFieldName))
    for (final ({String name, T value}) f in fields)
      if (srsIsSpeechSourceField(source, f.name)) f.value,
];
