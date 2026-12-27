/// 有声书包（`.fushi-audiobook`）的操作声明。实现在 app
/// `fushi/lib/src/ops/ctl_audiobook_package_routes.dart`，CLI 命令在
/// `commands/audiobook_package_commands.dart`，都引用这里的同一个对象。
///
/// 导入写库但整份可撤销（新建的书删掉，被替换的有声书、选角、系列与规则放回），所以是
/// `write`；替换本机已有的内容要调用方明说（[replace]），没说就 409 并列出会替换什么。
library;

import 'package:fushi_cli/src/ops/fushi_op.dart';
import 'package:fushi_cli/src/ops/op_spec.dart';

abstract final class AudiobookPackageOps {
  /// 路由根。
  static const String root = '/api/admin/audiobook-packages';

  static const OpParam key = OpParam.entityRef(
    'key',
    description: 'Book key book:<bookKey> (see library ls; EPUB books only).',
    required: true,
  );

  static const OpParam out = OpParam.writePath(
    'out',
    description:
        'Absolute path of the package file to write (.fushi-audiobook is '
        'appended when missing).',
    required: true,
  );

  static const OpParam wait = OpParam.boolean(
    'wait',
    description: 'Wait until the task ends.',
  );

  static const OpSpec export = OpSpec(
    id: 'audiobook.package.export',
    method: 'POST',
    pattern: '$root/export',
    summary:
        'Export an EPUB book with its audiobook as one package '
        '(.fushi-audiobook: book, audio, timings, cast, character avatars, '
        'voice assignments, series cast, unvoiced lines and the reading rules '
        'it uses; no voice models) that another Fushi device imports, plays '
        'and keeps editing line by line. Writes one file (overwrites it when '
        'it exists); nothing else changes. Returns a task id.',
    risk: OpRisk.irreversible,
    longRunning: true,
    params: <OpParam>[key, out, wait],
  );

  static const OpParam file = OpParam.readPath(
    'file',
    description: 'Absolute path of the .fushi-audiobook file.',
    required: true,
  );

  static const OpParam asNew = OpParam.boolean(
    'asNew',
    description:
        'When a local book has the same title but different text, import the '
        'package as a separate book.',
  );

  static const OpSpec plan = OpSpec(
    id: 'audiobook.package.plan',
    method: 'GET',
    pattern: '$root/plan',
    summary:
        'Read an audiobook package without importing it: which local book it '
        'matches (create / useExisting / conflict), whether importing replaces '
        'an audiobook or cast, voices missing here, and reading rules this '
        'device does not have.',
    params: <OpParam>[file, asNew],
  );

  static const OpParam replace = OpParam.boolean(
    'replace',
    description:
        'Allow replacing the audiobook / cast the matched local book already '
        'has (needsConfirm in audiobook.package.plan).',
  );

  static const OpParam addRules = OpParam.boolean(
    'addRules',
    description:
        'Also add the package\'s reading rules this device does not have. '
        'They apply to every book (default off).',
  );

  static const OpSpec importPackage = OpSpec(
    id: 'audiobook.package.import',
    method: 'POST',
    pattern: '$root/import',
    summary:
        'Import an audiobook package: the audiobook, cast and avatars go to '
        'the same local book (title and text match) or to a newly added book, '
        'and the series cast is merged (local voice assignments win). Undo '
        'deletes the book it added or restores what it replaced. Returns a '
        'task id.',
    risk: OpRisk.write,
    longRunning: true,
    params: <OpParam>[file, asNew, replace, addRules, wait],
  );

  static const OpParam taskId = OpParam.string(
    'id',
    description: 'Task id from audiobook.package.export / import.',
    required: true,
    inPath: true,
  );

  static const OpSpec task = OpSpec(
    id: 'audiobook.package.task',
    method: 'GET',
    pattern: '$root/tasks/:id',
    summary: 'One audiobook package export / import task.',
    params: <OpParam>[taskId, wait],
  );

  static const OpSpec cancel = OpSpec(
    id: 'audiobook.package.cancel',
    method: 'POST',
    pattern: '$root/tasks/:id/cancel',
    summary:
        'Cancel an audiobook package export (the partial file is deleted) or '
        'an import that has not started writing to the library yet.',
    risk: OpRisk.irreversible,
    params: <OpParam>[taskId],
  );
}
