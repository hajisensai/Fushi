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

  // ── Visual layout (app only): fushi/lib/src/ops/ctl_srs_layout_routes.dart ──

  static const OpParam template = OpParam.string(
    'template',
    description:
        'Card template name. Required for writing when the note type has more '
        'than one; omit when reading to get all of them.',
  );
  static const OpParam layoutValue = OpParam.object(
    'layout',
    required: true,
    description:
        'New layout, same shape as srs.model.layout: {"front": [blocks], '
        '"back": [blocks], "fieldDescriptions": {"<field id>": "text"}}. A '
        'given side is replaced as a whole; leave a key out to keep it. '
        'Blocks reference existing fields by id; "options" of '
        'srs.model.layout lists the allowed values.',
  );
  static const OpParam revision = OpParam.string(
    'revision',
    required: true,
    description:
        'The `revision` of this template as returned by srs.model.layout. '
        'When the template or the field descriptions were edited after that, '
        'the write is refused with 409: read again and redo it.',
  );
  static const OpParam replaceCode = OpParam.boolean(
    'replaceCode',
    description:
        'Allow replacing a side whose state is "code" or "edited": its '
        'hand-written HTML is lost. Ask the user first. Without it such a '
        'write is refused with 409.',
  );
  static const OpParam dryRun = OpParam.boolean(
    'dryRun',
    description:
        'Only validate and report what would be written and which values '
        'were rejected.',
  );

  static const OpSpec layout = OpSpec(
    id: 'srs.model.layout',
    method: 'GET',
    pattern: '/api/admin/srs/model/layout',
    summary:
        'Read the visual layout (blocks) of review card templates and the '
        'field descriptions of the note type. Each side has a state: visual '
        '(blocks describe it), edited (built from blocks, then hand-edited: '
        'the blocks no longer describe it), code (hand-written HTML, no '
        'blocks; see srs.model.templates) or empty. Each template has a '
        '`revision` to send back when writing.',
    params: <OpParam>[modelName, template],
  );
  static const OpSpec updateLayout = OpSpec(
    id: 'srs.model.layout.update',
    method: 'POST',
    pattern: '/api/admin/srs/model/layout',
    summary:
        'Replace the visual layout of a review card template and / or field '
        'descriptions. Rejected values are listed in the result, together '
        'with the new `revision`.',
    risk: OpRisk.write,
    params: <OpParam>[
      modelName,
      template,
      revision,
      layoutValue,
      replaceCode,
      dryRun,
    ],
  );
}
