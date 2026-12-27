import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// Look-up signals kept on this device.
abstract final class SrsLookupOps {
  static const OpParam days = OpParam.integer(
    'days',
    min: 1,
    description: 'How many days back to read. Default 30.',
  );
  static const OpSpec exposures = OpSpec(
    id: 'srs.lookup.exposures',
    method: 'GET',
    pattern: '/api/admin/srs/lookup/exposures',
    summary:
        'Known words the user read past without looking them up, inferred from '
        'sentences where another word was looked up, plus how often the '
        'automatic word splitting agrees with the words actually looked up. '
        'Never returns the sentences.',
    params: <OpParam>[days],
  );
}
