/// 离线命令收几个位置参数，分发前统一核（在线的 `ctl` 由 `CtlCommandContext.rejectUnread` 管）。
library;

import 'package:args/args.dart';
import 'package:fushi_cli/cli_output.dart';
import 'package:fushi_server/src/commands/cli_module.dart'
    show commandChainLabel;

/// 一条离线命令的位置参数约定。
class CliPositionals {
  const CliPositionals(int this.max) : deletes = false;

  /// 变长（一批文件、搜索词）。
  const CliPositionals.any() : max = null, deletes = false;

  /// 不可恢复的删除 / 吊销：要 `--yes`，恰好 [max] 个且都不能是空白。
  const CliPositionals.deletes(int this.max) : deletes = true;

  final int? max;
  final bool deletes;
}

/// 命令链 → 约定。没登记的命令一个都不收：新命令要收参数就得在这里写明，忘了会当场报错，
/// 不会悄悄丢掉多给的（BUG-6840）。动词写在位置参数里的命令（`pair revoke` 这类没有子参数表的）
/// 连动词一起登记。
const Map<String, CliPositionals> kCliPositionals = <String, CliPositionals>{
  'pair ls': CliPositionals(0),
  'pair revoke': CliPositionals.deletes(1),
  'pair allow-note-purge': CliPositionals(1),
  'pair deny-note-purge': CliPositionals(1),
  'admin reset-token': CliPositionals(0),
  'admin reset-tls': CliPositionals(0),
  'models status': CliPositionals(0),
  'models pull': CliPositionals(0),
  'models pull moss': CliPositionals(0),
  'transcribe': CliPositionals(1),
  'audiobook align': CliPositionals(1),
  'backup create': CliPositionals(0),
  'backup restore': CliPositionals(1),
  'backup status': CliPositionals(0),
  'backup run': CliPositionals(0),
  'backup settings': CliPositionals(0),
  'dict ls': CliPositionals(0),
  'dict add': CliPositionals(1),
  'dict rm': CliPositionals.deletes(1),
  'discover search': CliPositionals.any(),
  'export': CliPositionals(2),
  'import epub': CliPositionals.any(),
  'import manga': CliPositionals.any(),
  'import text': CliPositionals.any(),
  'import auto': CliPositionals.any(),
  'leaderboard logout': CliPositionals.deletes(0),
  'manga panels': CliPositionals.any(),
  'manga panel-model': CliPositionals(1),
  'media-server plex ls': CliPositionals(1),
  'ocr manga': CliPositionals(1),
  'ocr models': CliPositionals(1),
  'ocr screen': CliPositionals.any(),
  'subgen': CliPositionals.any(),
  'subs search': CliPositionals(1),
  'subs download': CliPositionals(1),
  'subs sync': CliPositionals(2),
  'subs restore': CliPositionals(1),
  'subs check': CliPositionals(2),
  'sync pull': CliPositionals(1),
  'sync pair': CliPositionals(1),
  'sync forget': CliPositionals.deletes(1),
  'video hash': CliPositionals(1),
  'video identify': CliPositionals(1),
  'video sidecar write': CliPositionals(1),
  'video clip': CliPositionals(1),
  'video probe-bluray': CliPositionals(1),
};

/// [command]（[root] 解析出来的顶层命令）的位置参数合不合约定：合返回 null，不合报用法错误。
/// 没给全子命令、动词不认识、参数给少了都放行，由命令自己报用法。
ExitCode? refuseCliPositionals(
  ArgParser root,
  ArgResults command,
  CommandIo io,
) {
  ArgParser parser = root.commands[command.name]!;
  ArgResults leaf = command;
  while (leaf.command != null) {
    leaf = leaf.command!;
    parser = parser.commands[leaf.name]!;
  }
  if (parser.commands.isNotEmpty) return null;
  final String label = commandChainLabel(command);
  String key(int verbs) =>
      <String>[label, ...leaf.rest.take(verbs)].join(' ').toLowerCase();
  int verbs = leaf.rest.length;
  while (verbs > 0 && !kCliPositionals.containsKey(key(verbs))) {
    verbs--;
  }
  final CliPositionals? found = kCliPositionals[key(verbs)];
  if (found == null &&
      kCliPositionals.keys.any((String k) => k.startsWith('$label '))) {
    return null;
  }
  final CliPositionals rule = found ?? const CliPositionals(0);
  final List<String> args = leaf.rest.sublist(verbs);
  final int? max = rule.max;
  if (max == null || args.length < max) return null;
  if (args.length > max) {
    final String extra = args.skip(max).join(' ');
    return io.fail(
      kExitUsage,
      tr(
        '多余的参数：$extra（${key(verbs)} 只收 $max 个）',
        'Unexpected arguments: $extra (${key(verbs)} takes $max)',
      ),
    );
  }
  if (!rule.deletes) return null;
  if (args.any((String value) => value.trim().isEmpty)) {
    return io.fail(
      kExitUsage,
      tr('有参数是空的，没有删除', 'An argument is empty; nothing was deleted'),
    );
  }
  return leaf.flag('yes')
      ? null
      : io.fail(kExitUsage, irreversibleDeleteRefusal(tr));
}
