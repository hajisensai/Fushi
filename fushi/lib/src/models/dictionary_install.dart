import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as path;

import 'package:fushi/src/utils/misc/error_log_service.dart';

/// 一次导入只有一个提交点：含 [stampKey] 的新行与旧行的删除同时提交。
/// 在这以前进程退出就恢复旧目录，在这以后只清理备份。不能靠 revision 或
/// 标题判断是否提交，同一个包也能重导。调用者持有元数据写队列与引擎映射作用域。
final class DictionaryInstall {
  DictionaryInstall._(this.root, this.holding, this.names, this.hadDestination);

  static const String stampKey = 'localInstallStamp';
  static const String _prefix = '.fushi-dict-install-';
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
      throw FileSystemException('Dictionary recovery pending', journal.path);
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
  Future<void> finish({required bool committed}) async {
    if (!committed) {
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
      ErrorLogService.instance.log('DictImport.cleanup', error, stack);
    }
  }

  static Future<void> recover(
    Directory root,
    String? Function(String name) installedStamp,
  ) async {
    final File journal = _manifest(root);
    if (!await journal.exists()) return;
    final Map<String, dynamic> data =
        jsonDecode(await journal.readAsString()) as Map<String, dynamic>;
    final String stamp = data['stamp'] as String;
    final List<String> names = (data['names'] as List<dynamic>).cast<String>();
    if (!stamp.startsWith(_prefix) ||
        stamp.contains(RegExp(r'[/\\:]')) ||
        names.isEmpty ||
        names.length > 2) {
      throw FormatException('Invalid dictionary install journal', journal.path);
    }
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
      data['hadDestination'] as bool,
    );
    await plan.finish(committed: installedStamp(names.first) == stamp);
  }
}
