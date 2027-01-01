/// 「按词频重排新卡」落在 Fushi 复习库上的那一端。手动重排（[SrsMiningAnkiRepository] 转交给它）与制卡后自动重排
/// （`srs_auto_reposition.dart`）共用这一份，不各写一套。
library;

import 'package:fushi_anki/fushi_anki.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/srs/srs_new_card_positions.dart';
import 'package:fushi_srs/fushi_srs.dart';

/// 见文件头。[_miner] 每次操作现取（复习库可能换代 / 换副本），取不到时抛。
final class SrsNewCardRepositionTarget implements NewCardRepositionTarget {
  const SrsNewCardRepositionTarget(this._miner);

  final Future<SrsMiner> Function() _miner;

  @override
  bool get supportsDeckReposition => true;

  @override
  Future<bool> probeDeckReposition() async => true;

  /// 位置是卡片上单独一个字段的修改记录（[SrsFieldKeys.cardNewPosition]），按字段合并；学习进度来自复习记录，
  /// 两者互不覆盖。
  @override
  bool get repositionCanOverwriteProgress => false;

  /// [deckName]（复习牌组全名，含子牌组）里的新卡，形状对齐 AnkiConnect `cardsInfo`：
  /// 整数 id = [SrsIds.ankiNumericId]，`due` = 此刻的出卡位置（从没排过的卡是临时编号，
  /// `hasStoredPosition` 为 false），`fields` 只给重排取 rank 用的三种角色（见
  /// [srsRepositionRoleFields]）。
  @override
  Future<List<AnkiCardInfo>> listNewCards(String deckName) async {
    final SrsMiner miner = await _miner();
    final Map<String, String> Function(SrsNoteTypeView type) mappingOf =
        await miner.miningFieldMappingLookup();
    final List<SrsNewCardEntry> entries = await miner.store.newCardsInDeck(
      deckName,
      fieldsOf: (SrsNoteTypeView type) =>
          srsRepositionRoleFields(type, mappingOf(type)),
    );
    return <AnkiCardInfo>[
      for (final SrsNewCardEntry e in entries)
        AnkiCardInfo(
          cardId: SrsIds.ankiNumericId(e.card.id),
          noteId: SrsIds.ankiNumericId(e.noteId),
          ord: e.ord,
          due: e.position,
          hasStoredPosition: e.card.newPosition != null,
          type: 0,
          queue: e.card.suspended ? -1 : 0,
          modelName: e.noteType.name,
          deckName: deckName,
          fields: e.fields,
        ),
    ];
  }

  /// 写回前重校验只要 id：只读卡片缓存的 ID 列，不读笔记、不物化。
  @override
  Future<Set<int>> newCardIdsIn(String deckName) async {
    final SrsMiner miner = await _miner();
    return <int>{
      for (final String id in await miner.store.newCardIdsInDeck(deckName))
        SrsIds.ankiNumericId(id),
    };
  }

  /// 复习的新卡位置只是排序键、每改一张就是一条要同步的修改记录：只移动必须移动的卡
  /// （[srsMinimalMovePositions]），不像 Anki 那样每次连续重编 1..N。
  @override
  List<int> assignNewCardPositions(List<AnkiCardInfo> ordered) =>
      srsMinimalMovePositions(<int?>[
        for (final AnkiCardInfo c in ordered)
          c.hasStoredPosition ? c.due : null,
      ]);

  /// 写回新卡位置。此刻已不是新卡（学过了 / 删了）或找不到的卡记进 failures、不写。
  @override
  Future<AnkiCardDueWriteResult> setNewCardPositions(
    List<AnkiCardDueUpdate> updates,
  ) async {
    if (updates.isEmpty) {
      return const AnkiCardDueWriteResult(
        written: 0,
        failures: <int, String>{},
      );
    }
    final SrsMiner miner = await _miner();
    final Map<String, int> positions = <String, int>{};
    final Map<String, int> handleOf = <String, int>{};
    final Map<int, String> failures = <int, String>{};
    final List<String?> ids = await miner.store.cardIdsForAnkiNumericIds(<int>[
      for (final AnkiCardDueUpdate u in updates) u.cardId,
    ]);
    for (int i = 0; i < updates.length; i++) {
      final AnkiCardDueUpdate u = updates[i];
      final String? id = ids[i];
      if (id == null) {
        failures[u.cardId] = 'card not found in Fushi review';
        continue;
      }
      positions[id] = u.due;
      handleOf[id] = u.cardId;
    }
    final Set<String> accepted = await miner.store.setNewCardPositions(
      positions,
    );
    for (final String id in positions.keys) {
      if (!accepted.contains(id)) {
        failures[handleOf[id]!] = 'card is no longer new';
      }
    }
    return AnkiCardDueWriteResult(written: accepted.length, failures: failures);
  }
}

/// 重排取 rank 用的字段（Lapis 字段名 → 字段 ID，表达式一定在内、没有对应字段时是 null）：按笔记类型**实际制卡用的映射**（[mapping]，fieldId →
/// 制卡占位符）找出表达式 / 读音 / 词频序三种角色落在哪个字段，以 Lapis 字段名
/// （`Expression` / `ExpressionReading` / `FreqSort`）交出去。`resolveNoteFieldRoles`
/// 的 Lapis 兜底按这些名字认，于是内置类型改过字段名、自建类型字段叫「正面 / 单词」
/// 都能认出词形，而不是落到「第一个字段」或整批判无词频。表达式没有映射时退到
/// 类型的词形字段，再退到第一个字段。
Map<String, String?> srsRepositionRoleFields(
  SrsNoteTypeView noteType,
  Map<String, String> mapping,
) {
  String? byToken(String token) {
    for (final SrsFieldDef f in noteType.fields) {
      if ((mapping[f.id] ?? '').contains(token)) return f.id;
    }
    return null;
  }

  final String? reading = byToken('{reading}');
  final String? rank = byToken('{frequency-harmonic-rank}');
  return <String, String?>{
    'Expression':
        byToken('{expression}') ??
        noteType.effectiveTermFieldId ??
        noteType.fields.firstOrNull?.id,
    'ExpressionReading': ?reading,
    'FreqSort': ?rank,
  };
}
