/// 漫画演出稿上的「判定名字指的是谁」（见 `cast_name_referent_pass.dart`）：挑出本卷
/// 里含「几个角色共用的名字写法」、还没判定的台词，问模型，结果写回
/// [MangaScriptLine.nameRefs]。纯逻辑；调用模型与存盘由应用层做。
library;

import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_name_referent_pass.dart';
import 'package:fushi_engine/tts/cast/cast_name_referents.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_render_plan.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

/// 本卷还要判定的行：[MangaAudioScript.lines] 下标 → 这句里还没有有效指代的写法。
/// 只算会念出来、照 OCR 念的句子（手填念法不过替换表；页码越界的句子没有文字）。
Map<int, Set<String>> pendingMangaNameReferents({
  required MangaAudioScript script,
  required List<List<MokuroBlock>> pageBlocks,
}) {
  final CastNameAmbiguity ambiguity = CastNameAmbiguity(
    script.substitutions,
    roster: script.seriesRoster,
  );
  if (ambiguity.isEmpty) return const <int, Set<String>>{};
  final Map<int, Set<String>> out = <int, Set<String>>{};
  for (int i = 0; i < script.lines.length; i++) {
    final MangaScriptLine line = script.lines[i];
    if (!line.kind.isAudible || line.page >= pageBlocks.length) continue;
    final String? spoken = mangaLineSpokenBeforeSubstitutions(
      line,
      pageBlocks,
      substitutions: script.substitutions,
    );
    if (spoken == null) continue;
    final Set<String> pending = ambiguity.pendingIn(spoken, line.nameRefs);
    if (pending.isNotEmpty) out[i] = pending;
  }
  return out;
}

/// 判定本卷里 [pendingMangaNameReferents] 的行，判出的指代并进各行的
/// [MangaScriptLine.nameRefs]（行在请求期间被别处改掉 / 挪走的不写）。[ask] 抛的失败
/// 原样往外抛，之前判出的已经写在 [script] 上。
Future<CastNameReferentSummary> resolveMangaNameReferents({
  required MangaAudioScript script,
  required List<List<MokuroBlock>> pageBlocks,
  required Iterable<TtsCastCharacter> roster,
  required CastNameReferentAsk ask,
  bool Function()? isCancelled,
  SettingMap settings = SettingMap.empty,
}) async {
  final Map<int, Set<String>> targets = pendingMangaNameReferents(
    script: script,
    pageBlocks: pageBlocks,
  );
  if (targets.isEmpty) return (asked: 0, resolved: 0, failure: null);
  final List<MangaScriptLine> asked = List<MangaScriptLine>.of(script.lines);
  return resolveCastNameReferents(
    settings: settings,
    lines: <CastNameReferentLine>[
      for (final MangaScriptLine line in asked)
        (
          speaker: line.speaker,
          text: mangaLineText(
            line,
            pageBlocks,
            substitutions: script.substitutions,
          ),
        ),
    ],
    targets: targets,
    candidates: CastNameAmbiguity(script.substitutions).candidates,
    roster: roster,
    ask: ask,
    isCancelled: isCancelled,
    onResolved: (int index, CastNameReferents refs) {
      final MangaScriptLine line = asked[index];
      final int at = script.lines.indexOf(line);
      if (at < 0) return;
      script.lines[at] = line.copyWith(
        nameRefs: Map<String, String>.unmodifiable(<String, String>{
          ...line.nameRefs,
          ...refs,
        }),
      );
    },
  );
}
