import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

/// The same payloads as the corresponding AnkiConnect model actions.
abstract final class SrsModelOps {
  static const OpParam modelName = OpParam.string(
    'modelName',
    required: true,
    description: 'Existing review note type name.',
  );
  static const OpParam model = OpParam.object(
    'model',
    required: true,
    description:
        'AnkiConnect model with name and either css or templates (template name to Front and/or Back text).',
  );
  static const OpSpec templates = OpSpec(
    id: 'srs.model.templates',
    method: 'GET',
    pattern: '/api/admin/srs/model/templates',
    summary: 'Read all card templates using field names.',
    params: <OpParam>[modelName],
  );
  static const OpSpec styling = OpSpec(
    id: 'srs.model.styling',
    method: 'GET',
    pattern: '/api/admin/srs/model/styling',
    summary: 'Read the stylesheet of a review note type.',
    params: <OpParam>[modelName],
  );
  static const OpSpec updateTemplates = OpSpec(
    id: 'srs.model.templates.update',
    method: 'POST',
    pattern: '/api/admin/srs/model/templates',
    summary:
        'Update existing review templates by name. Unspecified sides are kept.',
    risk: OpRisk.write,
    params: <OpParam>[model],
  );
  static const OpSpec updateStyling = OpSpec(
    id: 'srs.model.styling.update',
    method: 'POST',
    pattern: '/api/admin/srs/model/styling',
    summary: 'Replace the stylesheet of an existing review note type.',
    risk: OpRisk.write,
    params: <OpParam>[model],
  );
}
