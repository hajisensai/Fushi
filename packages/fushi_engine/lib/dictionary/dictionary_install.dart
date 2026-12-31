import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import 'package:fushi_engine/foundation/engine_log.dart';

/// 一次导入只有一个提交点：含 [stampKey] 的新行与旧行的删除同时提交。
/// 在这以前进程退出就恢复旧目录，在这以后只清理备份。不能靠 revision 或
/// 标题判断是否提交，同一个包也能重导。
///
/// 文件导入、在线更新、同步拉取、互联推送、无头服务端导入都走 [run] 这一条：旧本在新本
/// 完整落地并提交之后才删，中途失败或断电都回到旧本。
final class DictionaryInstall {
  DictionaryInstall._(this.root, this.holding, this.names, this.hadDestination);

  static const String stampKey = 'localInstallStamp';
  static const String _prefix = '.fushi-dict-install-';
  static const String _stagePrefix = '${_prefix}stage-';
  static const String _journal = '.fushi-dict-install.json';

  final Directory root;
  final Directory holding;
  final List<String> names;
  final bool hadDestination;

  String get stamp => path.basename(holding.path);
  Directory get destination => _live(0);
  Directory _live(int i) => Directory(path.join(root.path, names[i]));
  Directory _backup(int i) => Directory(path.join(holding.path, 'old-$i'));
  static File _manifest(Directory root) => File(path.join(root.path, _journal));

  /// 元数据列里的安装印记；没有 / 畸形为 null。
  static String? stampOf(String metadataJson) {
    try {
      final Object? decoded = jsonDecode(metadataJson);
      final Object? stamp = decoded is Map ? decoded[stampKey] : null;
      return stamp is String ? stamp : null;
    } on FormatException {
      return null;
    }
  }

  static void checkName(String name) {
    final String lower = name.toLowerCase();
    if (name.isEmpty ||
        name == '.' ||
        name == '..' ||
        name.contains(RegExp(r'[/\\:]')) ||
        lower == _journal ||
        lower.startsWith(_prefix) ||
        lower == 'import_temp' ||
        lower == 'import_multi_temp' ||
        lower == 'import_temp_dir.zip' ||
        lower == '.pending_delete' ||
        lower == 'auto_update_temp') {
      throw const FormatException('Invalid dictionary directory name');
    }
  }

  static Future<void> _tail = Future<void>.value();

  /// 换上一本词典。调用者持有引擎映射作用域（[root] 里的目录要改名）。
  ///
  /// [publish] 把新本的文件放进 [name] 的目录（进来时它不存在）；[commit] 在**一个事务**
  /// 里写新行（元数据 [stampKey] = 给它的印记）、删 [previous] 的行，事务一成立就调用
  /// `committed`——在那之前抛错一律恢复旧目录，在那之后只清理旧本。
  ///
  /// 进程内排队：日志只有一份，同步与本机导入同时装词典时一前一后，不撞日志。
  static Future<void> run({
    required Directory root,
    required String name,
    required String? previous,
    required Future<void> Function(Directory destination) publish,
    required Future<void> Function(String stamp, void Function() committed)
    commit,
    required Future<void> Function() flushCommits,
  }) {
    final Future<void> result = _tail.then((_) async {
      bool committed = false;
      final DictionaryInstall plan = await prepare(root, name, previous);
      try {
        await plan.saveOriginals();
        await publish(plan.destination);
        await commit(plan.stamp, () => committed = true);
      } finally {
        await plan.finish(committed: committed, flushCommits: flushCommits);
      }
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// 在 [root] 里建一个解包用的暂存目录（同一个卷，发布时是一次改名）。
  static Future<Directory> createStage(Directory root) async {
    await root.create(recursive: true);
    return root.createTemp(_stagePrefix);
  }

  /// 清掉进程中途退出留下的解包暂存。只在启动、还没有任何安装时调用。
  static Future<void> purgeStages(Directory root) async {
    if (!await root.exists()) return;
    await for (final FileSystemEntity e in root.list(followLinks: false)) {
      if (e is! Directory || !path.basename(e.path).startsWith(_stagePrefix)) {
        continue;
      }
      try {
        await e.delete(recursive: true);
      } on FileSystemException catch (error, stack) {
        engineLog.log('DictImport.purgeStage', error, stack);
      }
    }
  }

  /// 先持久化完整计划才允许移动第一个目录。目标排第一，覆盖撞名时
  /// 同时保留被点击本与同名本。临时文件与实际目录在同一个卷。
  static Future<DictionaryInstall> prepare(
    Directory root,
    String name,
    String? previous,
  ) async {
    final List<String> names = <String>[
      name,
      if (previous != null && previous != name) previous,
    ];
    names.forEach(checkName);
    final File journal = _manifest(root);
    if (await journal.exists()) {
      throw const DictionaryInstallRecoveryPending(null);
    }
    final Directory holding = await root.createTemp(_prefix);
    final bool existed = await Directory(path.join(root.path, name)).exists();
    final DictionaryInstall plan = DictionaryInstall._(
      root,
      holding,
      names,
      existed,
    );
    final File draft = File(path.join(holding.path, 'prepare.json'));
    await draft.writeAsString(
      jsonEncode(<String, Object>{
        'stamp': plan.stamp,
        'names': names,
        'hadDestination': existed,
      }),
      flush: true,
    );
    await draft.rename(journal.path);
    return plan;
  }

  Future<void> saveOriginals() async {
    for (int i = 0; i < names.length; i++) {
      final Directory live = _live(i);
      if (await live.exists()) await live.rename(_backup(i).path);
    }
  }

  /// 已恢复的目录没有对应的 old-i，重放不会再碰它。未完成的复制也
  /// 整体挪走，不在原路径做递归删除，保证回滚中断时可继续。
  ///
  /// 提交成立时先经 [flushCommits] 让元数据落盘，再摘日志、删旧本：断电后库退回旧词典而
  /// 日志与旧本已经没了，就无从恢复。落盘失败抛出，日志与旧本原样留给下次恢复。
  Future<void> finish({
    required bool committed,
    required Future<void> Function() flushCommits,
  }) async {
    if (committed) {
      await flushCommits();
    } else {
      if ((!hadDestination || await _backup(0).exists()) &&
          await destination.exists()) {
        await destination.rename(path.join(holding.path, 'discard'));
      }
      for (int i = 0; i < names.length; i++) {
        final Directory backup = _backup(i);
        if (await backup.exists()) await backup.rename(_live(i).path);
      }
    }
    // 先摘日志。摘掉以后就算清理失败，孤立目录也不会再被当作恢复源。
    await _manifest(root).delete();
    try {
      await holding.delete(recursive: true);
    } on FileSystemException catch (error, stack) {
      engineLog.log('DictImport.cleanup', error, stack);
    }
  }

  static Future<void> recover(
    Directory root,
    String? Function(String name) installedStamp, {
    required Future<void> Function() flushCommits,
  }) async {
    final File journal = _manifest(root);
    if (!await journal.exists()) return;
    // 日志是本机写的，但可能被截断 / 改坏：任何形状不对都按 FormatException 报，
    // 交给调用方登记成「恢复待处理」，不让类型错误冒成程序错误。
    final Object? decoded = jsonDecode(await journal.readAsString());
    final Object? stamp = decoded is Map ? decoded['stamp'] : null;
    final Object? rawNames = decoded is Map ? decoded['names'] : null;
    final Object? hadDestination = decoded is Map
        ? decoded['hadDestination']
        : null;
    if (stamp is! String ||
        rawNames is! List ||
        hadDestination is! bool ||
        rawNames.any((Object? n) => n is! String) ||
        !stamp.startsWith(_prefix) ||
        stamp.contains(RegExp(r'[/\\:]')) ||
        rawNames.isEmpty ||
        rawNames.length > 2) {
      throw FormatException('Invalid dictionary install journal', journal.path);
    }
    final List<String> names = rawNames.cast<String>();
    names.forEach(checkName);
    final Directory holding = Directory(path.join(root.path, stamp));
    if (await FileSystemEntity.type(holding.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw FileSystemException(
        'Missing dictionary staging directory',
        holding.path,
      );
    }
    final DictionaryInstall plan = DictionaryInstall._(
      root,
      holding,
      names,
      hadDestination,
    );
    await plan.finish(
      committed: installedStamp(names.first) == stamp,
      flushCommits: flushCommits,
    );
  }
}

/// 上一次词典安装的日志还没收尾（启动恢复失败，或别的进程留下的日志）：在它处理掉之前
/// 不能开始新的安装，否则两份安装的目录切换会叠在一起。[cause] 是最近一次恢复失败的
/// 原因（日志损坏、暂存目录缺失、回滚改名被占用……），没有尝试过恢复时为 null。
final class DictionaryInstallRecoveryPending implements Exception {
  const DictionaryInstallRecoveryPending(this.cause);

  final Object? cause;

  @override
  String toString() =>
      'DictionaryInstallRecoveryPending: the previous dictionary install has '
      'not been recovered yet${cause == null ? '' : ' ($cause)'}';
}
