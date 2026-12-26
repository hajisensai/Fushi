/// 弹窗长按 / 右键「＋」时能选的牌组。
library;

import 'package:fushi/src/anki/advanced_mining_deck_section.dart'
    show buildAdvancedMiningDeckSection;
import 'package:fushi/src/mining/advanced_mining/advanced_mining_capabilities.dart'
    show AdvancedMiningDeckSection;
import 'package:fushi/src/srs/srs_app_host.dart';
import 'package:fushi_anki/fushi_anki.dart' show BaseAnkiRepository;
import 'package:fushi_engine/mining/mining_destination.dart';
import 'package:fushi_engine/srs/srs_db_store.dart';
import 'package:fushi_engine/srs/srs_miner.dart';
import 'package:fushi_engine/srs/srs_mining_target.dart';
import 'package:fushi_srs/fushi_srs.dart' show SrsDeckTree, SrsDeckView;

/// `miningDecks` 桥的回包：长按 / 右键「＋」时能给这一张选的牌组与此刻默认写进的那个，应用内弹窗与
/// app 外覆盖窗共用。卡落进本机复习时列复习牌组，否则列 Anki 牌组（已缓存的设置，不联网）；卡由
/// 已配对设备制时牌组在那台设备上，这里列不出，回空。
Future<Map<String, Object?>> popupMiningDecksBridgeReply({
  required BaseAnkiRepository repository,
  required MiningDestination destination,
  required SrsMiningDestination srsDestination,
}) async {
  if (destination is PairedHostDestination) {
    return const <String, Object?>{'decks': <String>[], 'current': null};
  }
  if (destination.landsInLocalReview) {
    final SrsDbStore? store = await SrsAppHost.current?.readStore();
    if (store == null) {
      return const <String, Object?>{'decks': <String>[], 'current': null};
    }
    final SrsDeckTree tree = await store.deckTree();
    return <String, Object?>{
      'decks': <String>[
        for (final SrsDeckView deck in tree.decks) tree.fullName(deck.id),
      ]..sort(),
      'current': (await resolveSrsMiningDestination(
        store,
        srsDestination,
      )).deckName,
    };
  }
  final AdvancedMiningDeckSection section = buildAdvancedMiningDeckSection(
    await repository.loadSettings(),
  );
  return <String, Object?>{
    'decks': section.decks,
    'current': section.defaultDeckName,
  };
}
