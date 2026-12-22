import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// Deck settings that decide which card comes next. The allowed values are the
/// wire values of `SrsNewCardOrder` / `SrsNewCardMix` / `SrsReviewCardOrder`
/// (`fushi_srs`, which this package does not depend on); the engine test
/// `srs_ctl_deck_order_test.dart` fails when either side gains one alone.
abstract final class SrsDeckOps {
  static const OpParam deck = OpParam.string(
    'deck',
    required: true,
    description: 'Deck id or full name.',
  );
  static const OpParam newOrder = OpParam.string(
    'newOrder',
    enumValues: <String>['frequency', 'position', 'deck', 'frequencyWaiting'],
    description:
        'Which new cards come first: frequency (rank saved on the card, '
        'default), position, deck (deck list order), or frequencyWaiting (1 in '
        'every 4 new cards is the one created earliest, ranked or not, the '
        'others follow frequency).',
  );
  static const OpParam newMix = OpParam.string(
    'newMix',
    enumValues: <String>['afterReviews', 'beforeReviews', 'mixed'],
    description: 'New cards after reviews (default), before them, or mixed.',
  );
  static const OpParam reviewOrder = OpParam.string(
    'reviewOrder',
    enumValues: <String>[
      'retrievability',
      'dueDate',
      'difficulty',
      'intervalAscending',
      'random',
    ],
    description:
        'Order of due reviews. Decks scheduled by RWKV always use '
        'retrievability.',
  );
  static const OpSpec order = OpSpec(
    id: 'srs.deck.order',
    method: 'GET',
    pattern: '/api/admin/srs/deck/order',
    summary:
        'Read the card order settings of a deck (newOrder, newMix, '
        'reviewOrder) and which deck they are inherited from.',
    params: <OpParam>[deck],
  );
  static const OpSpec updateOrder = OpSpec(
    id: 'srs.deck.order.update',
    method: 'POST',
    pattern: '/api/admin/srs/deck/order',
    summary:
        'Change the card order settings of a deck. Omitted settings are kept. '
        'A deck that inherits its settings is rejected: change the deck it '
        'inherits from. Undo writes the old values back.',
    risk: OpRisk.write,
    params: <OpParam>[deck, newOrder, newMix, reviewOrder],
  );
}
