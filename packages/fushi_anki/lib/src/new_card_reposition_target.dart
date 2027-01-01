import 'anki_models.dart';

/// 「按词频重排新卡」要读写的那一端：取新卡、分配位置、写回。
///
/// 手动重排与制卡后自动重排的编排器只认这个接口。Anki 后端（`BaseAnkiRepository`）与 Fushi 复习
/// （直接在复习库上读写，不经 Anki 仓库的装饰链）各有实现。
abstract interface class NewCardRepositionTarget {
  /// 这一端有没有重排能力（静态：按后端类型）。
  bool get supportsDeckReposition;

  /// 此刻真能不能重排；下不了结论时抛。
  Future<bool> probeDeckReposition();

  /// 改写**已有**新卡的位置，同步时会不会盖掉别的设备上还没同步过来的学习进度。
  ///
  /// true（缺省，Anki）= 会：Anki 按整张卡的修改时间裁决冲突（反馈 aA3fKlAm45），所以无人值守的自动重排只许
  /// 写本机刚制的卡。false（Fushi 复习）= 不会：位置是单独一个字段的修改记录，与复习记录互不覆盖。
  bool get repositionCanOverwriteProgress;

  /// [deckName]（含子牌组）里的全部新卡。
  Future<List<AnkiCardInfo>> listNewCards(String deckName);

  /// [deckName] 里此刻全部新卡的 id。
  Future<Set<int>> newCardIdsIn(String deckName);

  /// 给已按目标出卡顺序排好的 [ordered] 分配新位置。
  List<int> assignNewCardPositions(List<AnkiCardInfo> ordered);

  /// 批量写回新卡位置。
  Future<AnkiCardDueWriteResult> setNewCardPositions(
    List<AnkiCardDueUpdate> updates,
  );
}
