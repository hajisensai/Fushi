/// 删除朗读声音的唯一实现：查它还被哪里用着（确认框据此写清后果）、删除、撤销。
/// 朗读声音页与 `fushi_cli voice rm` 共用。不渲染，与设计系统无关。
///
/// 删除只清「作品用哪个声音」那张表里的条目（留着会让「这本书用了单独的声音」失真）
/// 并把默认声音退到剩下的第一份；制卡 / 例句 / 游戏台词 / 选角表里点名的地方原样留着，
/// 合成时按「声音已删除」处理。所以撤销只要把声音本身、默认声音、作品表条目与参考音频
/// 放回去，其余引用自然恢复。
library;

import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:fushi_core/fushi_core.dart' show runIsolateWithRoots;
import 'package:fushi_engine/foundation/engine_paths.dart';
import 'package:fushi_engine/foundation/pref_store.dart';
import 'package:fushi_engine/tts/providers/gpt_sovits_tts_provider.dart';
import 'package:fushi_engine/tts/tts_voice_preset.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/i18n/strings.g.dart';
import 'package:fushi/src/creator/mining_tts_fallback.dart';
import 'package:fushi/src/lookup/gal_line_tts.dart';
import 'package:fushi/src/media/audiobook/tts/tts_services.dart';
import 'package:fushi/src/media/audiobook/tts/tts_voice_choice.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// 一批声音还被哪里用着。
class TtsVoiceUsage {
  const TtsVoiceUsage({
    this.readAloud = false,
    this.works = 0,
    this.cards = const <TtsVoiceUse>{},
    this.gameLines = false,
    this.productions = 0,
  });

  /// 是朗读的默认声音。
  final bool readAloud;

  /// 单独指定了它的书 / 系列有几处。
  final int works;

  /// 词语 / 例句音频（通用或按语言）用着它。
  final Set<TtsVoiceUse> cards;

  /// 游戏台词朗读（默认、按语言、按游戏或某条规则）用着它。
  final bool gameLines;

  /// 用着它的选角表 / 演出稿 / 系列档案有几份。
  final int productions;

  Map<String, Object?> toJson() => <String, Object?>{
    'readAloud': readAloud,
    'works': works,
    'wordAudio': cards.contains(TtsVoiceUse.word),
    'sentenceAudio': cards.contains(TtsVoiceUse.sentence),
    'gameLines': gameLines,
    'productions': productions,
  };
}

/// 查 [ids] 这些声音还被哪里用着。[castDir]：选角表 / 演出稿 / 系列档案所在目录。
Future<TtsVoiceUsage> findTtsVoiceUsage(
  PrefStore prefs,
  Set<String> ids, {
  required Directory castDir,
}) async {
  final TtsPresetStore store = TtsPresetStore(prefs);
  final TtsMediaVoices media = store.loadMediaVoices();
  bool uses(MiningTtsFallbackVoice? voice) => ids.contains(voice?.presetId);
  final String castPath = castDir.path;
  return TtsVoiceUsage(
    readAloud: ids.contains(store.activePreset()?.id),
    works: <String>[
      ...media.books.values,
      for (final Map<String, String> m in media.series.values) ...m.values,
    ].where(ids.contains).length,
    cards: <TtsVoiceUse>{
      for (final TtsVoiceUse use in TtsVoiceUse.values)
        if (uses(
              ttsFallbackVoiceOverrideOf(
                prefs,
                contentLanguage: null,
                use: use,
              ),
            ) ||
            ttsLanguageVoices(prefs, use: use).values.any(uses))
          use,
    },
    gameLines: GalLineTtsSettings.decode(
      prefs.getPref(kGalLineTtsSettingsPrefKey, defaultValue: ''),
    ).voiceIds.any(ids.contains),
    productions: await runIsolateWithRoots(
      () => _countProductions(castPath, ids),
    ),
  );
}

/// 选角目录里有几份文件点了 [ids] 的名。补回账本与标注账本只记过往尝试，不算使用。
/// 预设 id 随机、不会撞上正文，所以只比对带引号的 id，不为计数解析整份稿子。
int _countProductions(String castPath, Set<String> ids) {
  final Directory dir = Directory(castPath);
  if (!dir.existsSync()) return 0;
  final List<String> quoted = <String>[for (final String id in ids) '"$id"'];
  int count = 0;
  for (final FileSystemEntity f in dir.listSync()) {
    if (f is! File ||
        !f.path.endsWith('.json') ||
        f.path.endsWith('.voicing.json') ||
        f.path.endsWith('.manga-annotate.json')) {
      continue;
    }
    try {
      final String text = f.readAsStringSync();
      if (quoted.any(text.contains)) count++;
    } on FileSystemException {
      // 正被别处改名 / 改写：这份不计，确认框少报一处不影响删除与撤销。
    }
  }
  return count;
}

/// 确认框正文：删掉之后各处会怎样，每处一行；末行说明能撤销。[nextVoice]：默认声音被
/// 删时接替它的声音名（null = 一个不剩）。
String ttsVoiceDeleteMessage(TtsVoiceUsage usage, {String? nextVoice}) =>
    <String>[
      if (usage.readAloud)
        nextVoice == null
            ? t.audiobook_tts_voice_delete_read_aloud_none
            : t.audiobook_tts_voice_delete_read_aloud(name: nextVoice),
      if (usage.works > 0) t.audiobook_tts_voice_delete_works(n: usage.works),
      for (final TtsVoiceUse use in usage.cards)
        switch (use) {
          TtsVoiceUse.word => t.audiobook_tts_voice_delete_word_audio,
          TtsVoiceUse.sentence => t.audiobook_tts_voice_delete_sentence_audio,
        },
      if (usage.gameLines) t.audiobook_tts_voice_delete_game_lines,
      if (usage.productions > 0)
        t.audiobook_tts_voice_delete_productions(n: usage.productions),
      t.audiobook_tts_voice_delete_undo_hint,
    ].join('\n');

/// 删掉 [ids] 这些声音后的清单与使用中的声音：删的正是使用中的就退回第一份
/// （一份不剩则为 null）。
({List<TtsVoicePreset> presets, String? activeId}) ttsPresetsAfterDelete(
  List<TtsVoicePreset> presets,
  String? activeId,
  Set<String> ids,
) {
  final List<TtsVoicePreset> remaining = <TtsVoicePreset>[
    for (final TtsVoicePreset preset in presets)
      if (!ids.contains(preset.id)) preset,
  ];
  return (
    presets: remaining,
    activeId: ids.contains(activeId) ? remaining.firstOrNull?.id : activeId,
  );
}

/// 删掉 [removed] 这份声音后，它的参考音频副本能不能一起删：只认 app 复制进
/// [referenceDir] 的文件（用户手填的任意路径绝不碰），且 [remaining] 里没有别的
/// 声音还在用。能删返回该路径，否则 null。
String? ttsOrphanedReferenceAudio({
  required TtsVoicePreset removed,
  required Iterable<TtsVoicePreset> remaining,
  required String referenceDir,
}) {
  if (removed.providerId != GptSovitsTtsDescriptor.providerId) return null;
  final String path = removed.param(GptSovitsTtsDescriptor.refAudioKey).trim();
  if (path.isEmpty || !p.isWithin(referenceDir, path)) return null;
  final String normalized = p.normalize(path);
  for (final TtsVoicePreset other in remaining) {
    final String used = other.param(GptSovitsTtsDescriptor.refAudioKey).trim();
    if (used.isNotEmpty && p.equals(p.normalize(used), normalized)) {
      return null;
    }
  }
  return path;
}

/// 一次删除留下的撤销数据。只在内存里：含凭据与参考音频，不落盘。
class TtsVoiceRemoval {
  TtsVoiceRemoval._({
    required this.removed,
    required this.activeId,
    required TtsVoiceSelection selectionBefore,
    required TtsVoiceSelection selectionAfter,
    required TtsMediaVoices mediaBefore,
    required Map<String, Uint8List> referenceAudio,
  }) : _selectionBefore = selectionBefore,
       _selectionAfter = selectionAfter,
       _mediaBefore = mediaBefore,
       _referenceAudio = referenceAudio;

  /// 删掉的声音与它原来在清单里的位置（按位置升序）。
  final List<({int index, TtsVoicePreset preset})> removed;

  /// 删完之后朗读实际用的声音（与 [TtsPresetStore.activePreset] 同口径：默认声音没存 /
  /// 悬空时就是清单第一份）；null = 一个不剩。
  final String? activeId;
  final TtsVoiceSelection _selectionBefore;
  final TtsVoiceSelection _selectionAfter;
  final TtsMediaVoices _mediaBefore;
  final Map<String, Uint8List> _referenceAudio;

  /// 撤销：放回原位置。删除之后用户又改过的（默认声音、某本书的声音）以新的为准。
  Future<void> restore(TtsPresetStore store) async {
    for (final MapEntry<String, Uint8List> e in _referenceAudio.entries) {
      final File file = File(e.key);
      if (await file.exists()) continue;
      await file.parent.create(recursive: true);
      await file.writeAsBytes(e.value, flush: true);
    }
    final List<TtsVoicePreset> presets = store.loadPresets().toList();
    for (final ({int index, TtsVoicePreset preset}) r in removed) {
      if (presets.any((TtsVoicePreset p) => p.id == r.preset.id)) continue;
      presets.insert(min(r.index, presets.length), r.preset);
    }
    final bool selectionUntouched = store.activeSelection == _selectionAfter;
    await store.savePresets(presets);
    if (selectionUntouched) {
      await store.restoreActiveSelection(_selectionBefore);
    }

    final Set<String> ids = <String>{
      for (final ({int index, TtsVoicePreset preset}) r in removed) r.preset.id,
    };
    final TtsMediaVoices media = store.loadMediaVoices();
    _mediaBefore.books.forEach((String book, String id) {
      if (ids.contains(id)) media.books.putIfAbsent(book, () => id);
    });
    _mediaBefore.series.forEach((String series, Map<String, String> voices) {
      voices.forEach((String language, String id) {
        if (!ids.contains(id)) return;
        (media.series[series] ??= <String, String>{}).putIfAbsent(
          language,
          () => id,
        );
      });
    });
    await store.saveMediaVoices(media);
  }
}

/// 删掉 [ids] 这些声音，连同只有它们在用的参考音频副本（「选择文件」复制进
/// [referenceDir] 的那份）。返回撤销数据。
///
/// 删音频之前先经 [flushCommitsToDisk] 把「声音已删」落盘：断电后预设若退回来，它引用的
/// 音频必须还在。
Future<TtsVoiceRemoval> removeTtsVoices(
  TtsPresetStore store,
  Set<String> ids, {
  required Directory referenceDir,
  required Future<void> Function() flushCommitsToDisk,
}) async {
  final List<TtsVoicePreset> presets = store.loadPresets();
  final List<({int index, TtsVoicePreset preset})> removed =
      <({int index, TtsVoicePreset preset})>[
        for (final (int i, TtsVoicePreset preset) in presets.indexed)
          if (ids.contains(preset.id)) (index: i, preset: preset),
      ];
  final TtsVoiceSelection before = store.activeSelection;
  final TtsMediaVoices media = store.loadMediaVoices();
  final ({List<TtsVoicePreset> presets, String? activeId}) next =
      ttsPresetsAfterDelete(presets, store.activePresetId, ids);

  await store.savePresets(next.presets);
  await store.setFallbackPresetId(next.activeId);
  for (final ({int index, TtsVoicePreset preset}) r in removed) {
    await store.forgetMediaVoicePreset(r.preset.id);
  }
  final Set<String> orphans = <String>{
    for (final ({int index, TtsVoicePreset preset}) r in removed)
      ?ttsOrphanedReferenceAudio(
        removed: r.preset,
        remaining: next.presets,
        referenceDir: referenceDir.path,
      ),
  };
  if (orphans.isNotEmpty) await flushCommitsToDisk();
  final Map<String, Uint8List> audio = <String, Uint8List>{};
  for (final String orphan in orphans) {
    try {
      final File file = File(orphan);
      if (!await file.exists()) continue;
      final Uint8List bytes = await file.readAsBytes();
      await file.delete();
      audio[orphan] = bytes;
    } on FileSystemException {
      // 删不掉（被占用）只是留一个小文件，不影响删除声音本身。
    }
  }
  return TtsVoiceRemoval._(
    removed: removed,
    activeId: store.activePreset()?.id,
    selectionBefore: before,
    selectionAfter: store.activeSelection,
    mediaBefore: media,
    referenceAudio: audio,
  );
}

/// app 里的入口：目录取自 [enginePaths]。
extension TtsVoiceRemovalServices on TtsServices {
  Future<TtsVoiceUsage> voiceUsage(Set<String> ids) async => findTtsVoiceUsage(
    prefs,
    ids,
    castDir: await enginePaths.areaDirectory(EngineStorageArea.ttsCast),
  );

  /// 删 [ids] 之前给用户看的后果。
  Future<String> voiceDeleteMessage(Set<String> ids) async {
    final TtsVoiceUsage usage = await voiceUsage(ids);
    final List<TtsVoicePreset> presets = store.loadPresets();
    final ({List<TtsVoicePreset> presets, String? activeId}) next =
        ttsPresetsAfterDelete(presets, store.activePreset()?.id, ids);
    final TtsVoicePreset? successor = next.presets
        .where((TtsVoicePreset p) => p.id == next.activeId)
        .firstOrNull;
    return ttsVoiceDeleteMessage(
      usage,
      nextVoice: successor == null ? null : ttsVoiceDisplayName(successor),
    );
  }

  Future<TtsVoiceRemoval> removeVoices(Set<String> ids) async =>
      removeTtsVoices(
        store,
        ids,
        referenceDir: await enginePaths.areaDirectory(
          AppStorageArea.ttsReferenceAudio,
        ),
        flushCommitsToDisk: () async {
          if (prefs case final DurablePrefStore durable) {
            await durable.flushCommitsToDisk();
          }
        },
      );
}
