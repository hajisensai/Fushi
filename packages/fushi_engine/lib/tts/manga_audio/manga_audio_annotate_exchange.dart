/// 漫画标注的「问」与「答」：一次请求发什么（系统提示词、用户消息、遮盖后的文字），
/// 一份回复怎么还原、校验、落进演出稿与失败账本。
///
/// 谁来答不归这里管，两条路共用同一份：
/// - app 自己请求 AI 服务商：`MangaAnnotateRunner`（另管取消、限频、失败记账、复核）；
/// - 外部 AI 经命令行 / MCP 来标：操作 `tts.manga.annotation.input` 把 [pagePrompt] /
///   [rosterPrompt] 交出去，`tts.manga.annotation.submit` 把回复交回 [submit]。
///
/// 所以两条路看到的提示词、占位符规则与丢弃理由逐字相同，改一处两边都变。
library;

import 'dart:convert';

import 'package:fushi_engine/ai/ai_reply_json.dart';
import 'package:fushi_engine/media/manga/mokuro_payload.dart';
import 'package:fushi_engine/text/setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_line_direction.dart'
    show kCastReplyMaxChars;
import 'package:fushi_engine/tts/cast/cast_prompt_roster.dart';
import 'package:fushi_engine/tts/cast/cast_setting_map.dart';
import 'package:fushi_engine/tts/cast/cast_text_substitution.dart';
import 'package:fushi_engine/tts/cast/series_cast.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_annotate_ledger.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_script.dart';
import 'package:fushi_engine/tts/manga_audio/manga_audio_validate.dart';
import 'package:fushi_engine/tts/render/tts_cast.dart';

/// 一次请求要发的文字（页图由调用方按同一顺序附上）。
class MangaAnnotatePrompt {
  const MangaAnnotatePrompt({
    required this.system,
    required this.user,
    required this.promptRoster,
  });

  final String system;
  final String user;

  /// 这次提示词里角色表的写法 ↔ 规范名；还原回复要用同一份。
  final CastPromptRoster promptRoster;
}

/// 角色表一遍的回复落地结果；[code] 非空 = 没落地（[MangaAnnotateFailureCode]）。
class MangaRosterLanding {
  const MangaRosterLanding.landed(this.characters) : code = null;
  const MangaRosterLanding.failed(String this.code)
    : characters = const <TtsCastCharacter>[];

  final List<TtsCastCharacter> characters;
  final String? code;

  /// 落地的角色有几个。
  int get characterCount => characters.length;
}

/// 一页的回复落地结果；[code] 非空 = 这一页没落地（[MangaAnnotateFailureCode]）。
class MangaPageLanding {
  const MangaPageLanding({this.annotation, this.code, this.detail});

  /// 解析结果；回复不是约定的 JSON 时为 null。整页被校验丢光时也在（列出原因）。
  final MangaPageAnnotation? annotation;
  final String? code;
  final String? detail;

  bool get landed => code == null;
  int get rejectedCount => annotation?.validation.rejected.length ?? 0;
}

/// 外部交回来的一批（[MangaAnnotateExchange.submit]）逐项的结果。
class MangaAnnotateSubmission {
  const MangaAnnotateSubmission({required this.roster, required this.pages});

  /// 没交角色表为 null。
  final MangaRosterLanding? roster;

  /// 页（0 起）→ 结果，页号升序。
  final Map<int, MangaPageLanding> pages;

  bool get anyLanded =>
      (roster != null && roster!.code == null) ||
      pages.values.any((MangaPageLanding p) => p.landed);
}

class MangaAnnotateExchange {
  MangaAnnotateExchange({
    required this.payload,
    required this.script,
    required this.ledger,
    required this.seriesRoster,
    this.settings = SettingMap.empty,
    List<CastTextSubstitution> substitutions = const <CastTextSubstitution>[],
  }) : substitutions = settings.maskingTable(substitutions);

  final MokuroPayload payload;
  final MangaAudioScript script;
  final MangaAnnotationLedger ledger;

  /// 系列角色表（`SeriesCastProfile.roster`）；只读，学回系列由调用方做。
  final Map<String, TtsCastCharacter> seriesRoster;

  final SettingMap settings;

  /// 发出去的文字与页图用的替换表（已并进 [settings] 的遮盖）。
  final List<CastTextSubstitution> substitutions;

  /// 此刻认识的全部角色：系列的在前、本卷的在后，回复里的新角色就地并进来。
  late final Map<String, TtsCastCharacter> workingRoster = mergedMangaRoster(
    series: seriesRoster,
    volume: script.roster,
  );

  int get pageCount => payload.images.length;

  /// 一句的台词文本（按 OCR 块拼，手填的 `say` 优先），与发出去的文字同样遮盖。
  String textOf(MangaScriptLine line) {
    if (line.page < 0 || line.page >= payload.images.length) return '';
    final String text = resolveMangaLineText(
      line,
      payload.images[line.page].blocks,
    );
    return line.say != null
        ? settings.mask(text)
        : applyCastSubstitutions(text, substitutions);
  }

  /// 一块发出去的文字（与提示词里 `[text blocks]` 的同一份）。
  String blockTextOf(MokuroBlock block) =>
      applyCastSubstitutions(block.lines.join(), substitutions);

  /// 本次认识的人全写回本卷角色表（系列的由调用方学）。
  void syncRoster() => mergeCastRoster(script.roster, workingRoster.values);

  /// 此刻角色表发出去的写法。
  CastPromptRoster promptRoster() => CastPromptRoster(
    roster: workingRoster.values,
    settings: settings,
    substitutions: substitutions,
  );

  /// 系统提示词 + 占位符规则（没有占位符时就是原文）。
  String systemPrompt(String base) =>
      settings.isEmpty ? base : '$base\n${settings.instruction}';

  MangaAnnotatePrompt _prompt(
    String system,
    String Function(CastPromptRoster roster) user,
  ) {
    final CastPromptRoster roster = promptRoster();
    return MangaAnnotatePrompt(
      system: systemPrompt(system),
      user: user(roster),
      promptRoster: roster,
    );
  }

  /// 角色表那一遍。[pages] = 页图读得出的那几页（[mangaRosterImagePages] 的子集）。
  MangaAnnotatePrompt rosterPrompt({
    required List<int> pages,
    required bool hasCover,
  }) => _prompt(
    kMangaRosterSystemPrompt,
    (CastPromptRoster roster) => buildMangaRosterUserPrompt(
      roster: workingRoster.values,
      pages: <({int page, MokuroImage image})>[
        for (final int p in pages) (page: p, image: payload.images[p]),
      ],
      hasCover: hasCover,
      substitutions: substitutions,
      promptRoster: roster,
    ),
  );

  MangaAnnotatePrompt pagePrompt(int page) => _prompt(
    kMangaPageSystemPrompt,
    (CastPromptRoster roster) => buildMangaPageUserPrompt(
      page: page,
      pageCount: pageCount,
      image: payload.images[page],
      roster: workingRoster.values,
      previous: mangaPreviousLines(script, page, textOf),
      substitutions: substitutions,
      promptRoster: roster,
    ),
  );

  MangaAnnotatePrompt reviewPrompt(MangaScene scene) => _prompt(
    kMangaSceneReviewSystemPrompt,
    (CastPromptRoster roster) => buildMangaSceneReviewUserPrompt(
      script: script,
      scene: scene,
      roster: workingRoster.values,
      textOf: textOf,
      substitutions: substitutions,
      promptRoster: roster,
    ),
  );

  /// 回复里的占位符换回原词；对不上抛 [FormatException]。
  ///
  /// 角色、演出指示是结构化增量，不要求复述台词。只有 fix 重写原块，必须逐块守恒；
  /// 落盘恢复原词，渲染端另按当时的表决定显示与朗读。
  String _restore(String reply, MangaAnnotatePrompt prompt, {int? page}) {
    if (settings.isEmpty) return reply;
    final Map<String, Object?>? json = decodeAiJsonObject(reply);
    if (json == null) throw const FormatException('invalid annotation');
    final Object? lines = json['lines'];
    if (page != null && lines is List) {
      final List<MokuroBlock> blocks = payload.images[page].blocks;
      for (final Object? line in lines) {
        if (line is! Map) continue;
        // say 是手工覆盖，模型只可通过 fix 改文字。
        line.remove('say');
        final Object? fixes = line['fix'];
        if (fixes is! Map) continue;
        for (final MapEntry<dynamic, dynamic> entry in fixes.entries) {
          final int? index = int.tryParse(entry.key.toString());
          if (index == null ||
              index < 0 ||
              index >= blocks.length ||
              entry.value is! String) {
            throw const FormatException('invalid fix');
          }
          settings.restoreChecked(
            blockTextOf(blocks[index]),
            entry.value as String,
            original: true,
          );
        }
      }
    }
    return jsonEncode(
      settings.restoreJson(
        json,
        maskedSource: prompt.user,
        original: true,
        maxChars: kCastReplyMaxChars,
      ),
    );
  }

  /// 角色表的回复：并进角色表并清掉账本里这一遍的失败。
  MangaRosterLanding landRoster(MangaAnnotatePrompt prompt, String reply) {
    final List<TtsCastCharacter>? found;
    try {
      found = parseMangaRosterReply(
        _restore(reply, prompt),
        promptRoster: prompt.promptRoster,
      );
    } on FormatException {
      return const MangaRosterLanding.failed(
        MangaAnnotateFailureCode.badOutput,
      );
    }
    if (found == null) {
      return const MangaRosterLanding.failed(
        MangaAnnotateFailureCode.badOutput,
      );
    }
    mergeCastRoster(workingRoster, found);
    syncRoster();
    ledger.resolve(MangaAnnotateStage.roster, -1);
    return MangaRosterLanding.landed(found);
  }

  /// 没字的页不用问：时间表按无台词页处理（默认停留）。
  void landBlankPage(int page) {
    script.mergeAiPage(page, const <MangaScriptLine>[]);
    ledger.clearPage(page);
  }

  /// 某页的回复：逐行校验，留下的行整页换进演出稿（用户手改的行保留），被丢的行记进
  /// 账本。整页一行都没留下时演出稿不动、返回 `validation`。
  MangaPageLanding landPage(
    MangaAnnotatePrompt prompt,
    int page,
    String reply,
  ) {
    final MangaPageAnnotation? parsed;
    try {
      parsed = parseMangaPageReply(
        _restore(reply, prompt, page: page),
        page: page,
        blockCount: payload.images[page].blocks.length,
        roster: workingRoster,
        promptRoster: prompt.promptRoster,
      );
    } on FormatException {
      return const MangaPageLanding(code: MangaAnnotateFailureCode.badOutput);
    }
    if (parsed == null) {
      return const MangaPageLanding(code: MangaAnnotateFailureCode.badOutput);
    }
    ledger.setRejected(page, parsed.validation.rejected);
    if (parsed.allRejected) {
      return MangaPageLanding(
        annotation: parsed,
        code: MangaAnnotateFailureCode.validation,
        detail: parsed.validation.rejected.first.reason.name,
      );
    }
    script.mergeAiPage(
      page,
      parsed.validation.accepted,
      directive: parsed.directive,
    );
    ledger.resolve(MangaAnnotateStage.page, page);
    return MangaPageLanding(annotation: parsed);
  }

  /// 某场复核的回复；不是约定的 JSON 返回 null，否则返回改动的行数。
  int? landReview(MangaAnnotatePrompt prompt, MangaScene scene, String reply) {
    final List<MangaReviewEdit>? edits;
    try {
      edits = parseMangaSceneReviewReply(
        _restore(reply, prompt),
        roster: workingRoster,
        promptRoster: prompt.promptRoster,
      );
    } on FormatException {
      return null;
    }
    if (edits == null) return null;
    ledger.resolve(MangaAnnotateStage.review, scene.first);
    return applyMangaSceneReview(script, scene, edits);
  }

  /// 占位符还原后会和旁边的字连成别的受保护的词：外部看到的就不再是它交来的占位符。
  bool _garbles(String reply) {
    if (settings.isEmpty) return false;
    try {
      return !settings.restoresCleanly(decodeAiJsonObject(reply));
    } on FormatException {
      return false; // 占位符本身写坏的由还原那一步拒绝。
    }
  }

  /// 外部交回来的一批：先角色表，再按页号逐页落地（后面的页认得前面声明的新角色）。
  /// 各项互不牵连：一页不合格只有这一页不落地。没字的页不用谁来答，顺手按无台词页记下
  /// （与自己请求服务商时一样），整卷才数得到「标完了」。OCR 签名记进演出稿。只改内存里的演出稿
  /// 与账本，存不存盘由调用方定（预检就不存）。
  MangaAnnotateSubmission submit({
    String? roster,
    Map<int, String> pages = const <int, String>{},
  }) {
    script.engineSignature = mangaPayloadOcrSignature(payload);
    final MangaRosterLanding? rosterLanding = roster == null
        ? null
        : _garbles(roster)
        ? const MangaRosterLanding.failed(MangaAnnotateFailureCode.badOutput)
        : landRoster(
            rosterPrompt(
              pages: mangaRosterImagePages(payload.images),
              hasCover: true,
            ),
            roster,
          );
    final Map<int, MangaPageLanding> landed = <int, MangaPageLanding>{
      for (final int page in pages.keys.toList()..sort())
        page: _garbles(pages[page]!)
            ? const MangaPageLanding(code: MangaAnnotateFailureCode.badOutput)
            : landPage(pagePrompt(page), page, pages[page]!),
    };
    syncRoster();
    for (int page = 0; page < pageCount; page++) {
      if (payload.images[page].blocks.isEmpty &&
          !script.annotatedPages.contains(page)) {
        landBlankPage(page);
      }
    }
    return MangaAnnotateSubmission(roster: rosterLanding, pages: landed);
  }
}
