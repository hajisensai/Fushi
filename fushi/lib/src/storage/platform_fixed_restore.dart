import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart' show filesHaveSameContent;
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:path/path.dart' as p;

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';

/// BUG-6372：把旧版数据根迁移误搬进 `<数据根>/support` 的平台固定项
/// （[platformFixedAreaOf]）移回平台目录。
///
/// 旧版迁移只把偏好文件留在平台目录，其余连同浏览器扩展副本、签名私钥、图标、日志一起
/// 搬走，而读写方一直按平台目录找它们。
///
/// - **不覆盖**：平台目录已有同名内容时，用户数据与控制状态按文件合并进去，仍撞名的文件
///   两份都留；能重新生成的（扩展副本、缓存）整项以平台目录那份为准，不把两个版本混在一起。
/// - **可中断、可重复**：同盘改名；跨盘先复制进 [AppStorageArea.platformFixedRestore]，
///   校验完再改名就位，最后才删源。任何时刻被杀，至少有一份完整的在原处或已就位。
/// - **没有误搬时**只列一次 `<数据根>/support` 的顶层。
///
/// 签名私钥（[AppStorageArea.browserExtensionCrxKey]）另有规则，见 [_restoreCrxKey]。
Future<PlatformFixedRestoreReport> restorePlatformFixedEntries({
  required Directory from,
  required Directory to,
  @visibleForTesting
  PlatformFixedRestoreHooks hooks = const PlatformFixedRestoreHooks(),
}) => _PlatformFixedRestore(from, to, hooks).run();

/// 启动时的入口：数据根在自定义位置才有事可做。必须早于任何读平台固定项的代码
/// （窗口图标、日志、扩展刷新），晚于偏好存储就绪（要读 `data_root`）。绝不抛错。
Future<void> restorePlatformFixedEntriesAtStartup() async {
  try {
    // 数据根所在的盘不可达时，解析会在限时内退回平台目录，两者相同就什么都不做。
    final PlatformFixedRestoreReport report = await restorePlatformFixedEntries(
      from: await AppPaths.supportRootDirectory(),
      to: await AppPaths.platformSupportRootDirectory(),
    );
    if (!report.isEmpty) _startupReport = '$report';
  } catch (e) {
    _startupReport = 'skipped: $e';
  }
}

String? _startupReport;

/// 启动那次做了什么（没事可做为 null），取走即清。移回发生在错误日志就绪之前（日志目录
/// 自己就在要移回的东西里），由 `main` 在日志就绪后写进数据位置取证环。
String? takePlatformFixedRestoreStartupReport() {
  final String? report = _startupReport;
  _startupReport = null;
  return report;
}

/// [restorePlatformFixedEntries] 做了什么。
class PlatformFixedRestoreReport {
  /// 移回平台目录的（数据根里的旧路径）。
  final List<String> restored = <String>[];

  /// 平台目录已有另一份、所以留在数据根里的。
  final List<String> conflicts = <String>[];

  /// 跨盘、又不值得让启动等它复制的临时文件 / 可重新下载的，留在数据根里。
  final List<String> skipped = <String>[];

  /// 没移成的，`路径: 原因`；下次启动重试。
  final List<String> failures = <String>[];

  /// 签名私钥怎么处理的。
  final List<String> notes = <String>[];

  /// [conflicts] 与没移成的里面，丢了找不回的用户数据。
  final List<String> unrestoredUserData = <String>[];

  bool get isEmpty =>
      restored.isEmpty &&
      conflicts.isEmpty &&
      skipped.isEmpty &&
      failures.isEmpty &&
      notes.isEmpty;

  @override
  String toString() => <String>[
    for (final String path in restored) 'moved back: $path',
    for (final String note in notes) note,
    for (final String path in conflicts) 'kept both, left in place: $path',
    for (final String path in skipped) 'on another volume, left: $path',
    for (final String failure in failures) 'failed: $failure',
  ].join('\n');
}

/// 仅供单测的注入点。
class PlatformFixedRestoreHooks {
  const PlatformFixedRestoreHooks({this.forceCopy = false, this.onStep});

  /// 当作跨盘：不试改名，直接复制。
  final bool forceCopy;

  /// 每一步之前调用；抛错即模拟这一步失败，抛 [Error] 模拟进程在这里被杀。
  final void Function(PlatformFixedRestoreStep step, String path)? onStep;
}

/// [PlatformFixedRestoreHooks.onStep] 的步骤。
enum PlatformFixedRestoreStep {
  /// 改名移回之前。
  rename,

  /// 复制一个文件进暂存目录之前。
  copy,

  /// 暂存目录里复制好的那份改名就位之前。
  place,

  /// 就位之后、删源之前。
  deleteSource,
}

/// 复制回平台目录划不划算：临时文件与能重新下载的（安装包、入门卡包，动辄几百 MB）不值得
/// 让启动等它复制，跨盘就留在原处，需要时重新下。
bool _worthCopying(AppStorageArea area) =>
    area.lifecycle != StorageLifecycle.cache &&
    area.lifecycle != StorageLifecycle.redownloadable;

/// 两边都有时能不能逐文件合并：互相独立的用户数据 / 日志可以；扩展副本、运行时展开目录
/// 这类是一整份的，混进另一个版本的文件反而坏掉。
bool _mergesByFile(AppStorageArea area) =>
    area.lifecycle == StorageLifecycle.userData ||
    area.lifecycle == StorageLifecycle.control;

class _PlatformFixedRestore {
  _PlatformFixedRestore(this.from, this.to, this.hooks);

  final Directory from;
  final Directory to;
  final PlatformFixedRestoreHooks hooks;
  final PlatformFixedRestoreReport report = PlatformFixedRestoreReport();

  Directory get _staging =>
      Directory(AppStorageArea.platformFixedRestore.pathUnder(to.path));

  Future<PlatformFixedRestoreReport> run() async {
    if (p.equals(from.path, to.path)) return report;
    final List<(FileSystemEntity, AppStorageArea)> misplaced =
        <(FileSystemEntity, AppStorageArea)>[];
    try {
      if (!await from.exists()) return report;
      await for (final FileSystemEntity e in from.list(followLinks: false)) {
        final AppStorageArea? area = platformFixedAreaOf(p.basename(e.path));
        // 偏好文件旧版也不搬；数据根里若有一份，不是误搬来的。
        if (area == null || area == AppStorageArea.sharedPreferences) continue;
        misplaced.add((e, area));
      }
      if (misplaced.isEmpty) return report;
      await _clearStaging();
    } on FileSystemException catch (e) {
      report.failures.add('${from.path}: $e');
      return report;
    }
    // 私钥先归位：.crx 与扩展副本都从属于它。
    bool isKey((FileSystemEntity, AppStorageArea) e) =>
        e.$2 == AppStorageArea.browserExtensionCrxKey;
    for (final (FileSystemEntity entity, AppStorageArea area)
        in <(FileSystemEntity, AppStorageArea)>[
          ...misplaced.where(isKey),
          ...misplaced.where((e) => !isKey(e)),
        ]) {
      try {
        final String target = p.join(to.path, p.basename(entity.path));
        if (area == AppStorageArea.browserExtensionCrxKey &&
            entity is File &&
            p.equals(target, area.pathUnder(to.path))) {
          await _restoreCrxKey(entity, target);
        } else {
          await _restore(entity, target, area);
        }
      } on FileSystemException catch (e) {
        _failed(entity.path, area, e);
      }
    }
    try {
      await _clearStaging();
    } on FileSystemException catch (e) {
      debugPrint('PlatformFixedRestore: staging not removed: $e');
    }
    return report;
  }

  /// 扩展签名私钥。扩展 ID 由它算出，换了钥匙浏览器就把下一版当成另一个扩展：旧的那份再也
  /// 更新不了，在扩展里改过的设置也跟丢了。所以两把都在时**哪一把都不删**。
  ///
  /// 核实过的事实：
  /// - 钥匙只在 `writeBrowserExtensionCrx` 里、平台目录没有可用钥匙时生成。走到那里只有两条
  ///   路：用户在扩展页点「准备扩展文件」，或扩展副本刷新时旁边**已有** `.crx` 要跟着重打。
  /// - `.crx` 不经商店或服务器分发，就是本机这个文件，由用户自己装进只认 `.crx` 的浏览器
  ///   （安卓 Edge Canary，桌面打的可以拷过去）。`.crx` 头里带公钥，但只说明**最后一次打包**
  ///   用的哪把。
  /// - 装在浏览器里的是哪个 ID，程序没有记录：扩展只自报版本与 `packed`（是不是从 `.crx`
  ///   装的），不报 ID，服务端也不存 Origin。所以判断不了用户实际装的是哪把签的。
  ///
  /// 误搬会把 `.crx` 和钥匙一起带走，刷新那条路因此不会触发；平台目录里又有了新钥匙，只能是
  /// 用户在误搬之后重新点过「准备扩展文件」，拿到的正是新钥匙签的那份。于是：
  /// - 平台目录没有 → 旧钥归位，扩展 ID 不变；
  /// - 平台目录有，但不是一把完整的钥匙（写到一半断电）→ 它签不了名，改名留着，旧钥归位；
  /// - 平台目录有另一把 → 继续用它，旧钥改名放在旁边（`<钥匙>.<指纹>`）并写日志。旧扩展仍
  ///   装着的用户可以把它换回来。
  Future<void> _restoreCrxKey(File stray, String target) async {
    const AppStorageArea area = AppStorageArea.browserExtensionCrxKey;
    if (await _typeOf(target) == FileSystemEntityType.notFound) {
      await _place(stray, target, area);
      report.notes.add('extension signing key moved back to $target');
      return;
    }
    final File current = File(target);
    if (await filesHaveSameContent(stray, current)) {
      await _deleteSource(stray);
      return;
    }
    final bool strayUsable = await stray.length() == _crxKeyBytes;
    if (await current.length() != _crxKeyBytes && strayUsable) {
      final String aside = await _keyAside(current, target);
      if (await _typeOf(aside) == FileSystemEntityType.notFound) {
        await current.rename(aside);
        await _place(stray, target, area);
        report.notes.add(
          'extension signing key in $target was incomplete (kept as $aside); '
          'the previous key is back in use',
        );
        return;
      }
    }
    final String aside = await _keyAside(stray, target);
    if (await _typeOf(aside) == FileSystemEntityType.file &&
        await filesHaveSameContent(stray, File(aside))) {
      await _deleteSource(stray);
      return;
    }
    await _place(stray, aside, area);
    report.notes.add(
      'two extension signing keys: $target stays in use, the previous one is '
      'kept as $aside',
    );
  }

  /// `browser_extension_crx.dart` 存的是 32 字节私钥标量。
  static const int _crxKeyBytes = 32;

  static Future<String> _keyAside(File key, String target) async {
    final String digest = sha256.convert(await key.readAsBytes()).toString();
    return '$target.${digest.substring(0, 16)}';
  }

  Future<void> _restore(
    FileSystemEntity source,
    String target,
    AppStorageArea area,
  ) async {
    final FileSystemEntityType type = await _typeOf(target);
    if (type == FileSystemEntityType.notFound) {
      return _place(source, target, area);
    }
    if (source is File && type == FileSystemEntityType.file) {
      // 上次复制完、没来得及删源就被杀了。
      if (await filesHaveSameContent(source, File(target))) {
        return _deleteSource(source);
      }
    } else if (source is Directory && type == FileSystemEntityType.directory) {
      if (await _removeIfEmptyShell(Directory(target))) {
        return _place(source, target, area);
      }
      if (_mergesByFile(area)) {
        for (final FileSystemEntity child
            in await source.list(followLinks: false).toList()) {
          try {
            await _restore(child, p.join(target, p.basename(child.path)), area);
          } on FileSystemException catch (e) {
            _failed(child.path, area, e);
          }
        }
        if (await source.list(followLinks: false).isEmpty) {
          await source.delete();
        }
        return;
      }
    }
    report.conflicts.add(source.path);
    _countUserData(source.path, area);
  }

  void _failed(String path, AppStorageArea area, FileSystemException e) {
    report.failures.add('$path: $e');
    _countUserData(path, area);
  }

  void _countUserData(String path, AppStorageArea area) {
    if (area.lifecycle == StorageLifecycle.userData ||
        area == AppStorageArea.browserExtensionCrxKey) {
      report.unrestoredUserData.add(path);
    }
  }

  /// 把 [source] 放到还空着的 [target]。
  Future<void> _place(
    FileSystemEntity source,
    String target,
    AppStorageArea area,
  ) async {
    await Directory(p.dirname(target)).create(recursive: true);
    if (!hooks.forceCopy) {
      try {
        hooks.onStep?.call(PlatformFixedRestoreStep.rename, source.path);
        await source.rename(target);
        report.restored.add(source.path);
        return;
      } on FileSystemException catch (e) {
        // 17 / 18 = 跨盘；1 / 13 = 沙盒 / 权限层不许跨目录改名。被占用（Windows 5 / 32 /
        // 33）不改走复制：复制完也删不掉源，下次启动再试。
        if (!const <int>{1, 13, 17, 18}.contains(e.osError?.errorCode)) {
          rethrow;
        }
      }
    }
    if (!_worthCopying(area)) {
      report.skipped.add(source.path);
      return;
    }
    final String staged = p.join(_staging.path, p.basename(target));
    await _clearStaging();
    await _staging.create(recursive: true);
    await _copy(source, staged);
    hooks.onStep?.call(PlatformFixedRestoreStep.place, source.path);
    if (await _typeOf(target) != FileSystemEntityType.notFound) {
      throw FileSystemException('target appeared meanwhile', target);
    }
    await (switch (source) {
      Directory() => Directory(staged),
      Link() => Link(staged),
      _ => File(staged),
    }).rename(target);
    report.restored.add(source.path);
    await _deleteSource(source);
  }

  Future<void> _copy(FileSystemEntity source, String target) async {
    switch (source) {
      case Directory():
        await Directory(target).create();
        await for (final FileSystemEntity child in source.list(
          followLinks: false,
        )) {
          await _copy(child, p.join(target, p.basename(child.path)));
        }
      case Link():
        await Link(target).create(await source.target());
      case File():
        hooks.onStep?.call(PlatformFixedRestoreStep.copy, source.path);
        final File copied = await source.copy(target);
        if (await copied.length() != await source.length()) {
          throw FileSystemException('copy is incomplete', target);
        }
    }
  }

  /// 平台目录已有完整一份之后删掉数据根里那份；删不掉只是多占空间。
  Future<void> _deleteSource(FileSystemEntity source) async {
    hooks.onStep?.call(PlatformFixedRestoreStep.deleteSource, source.path);
    try {
      await source.delete(recursive: true);
    } on FileSystemException catch (e) {
      report.failures.add('${source.path} (redundant copy): $e');
    }
  }

  Future<void> _clearStaging() async {
    if (await _staging.exists()) await _staging.delete(recursive: true);
  }

  /// [dir] 底下一个文件都没有时删掉空壳，返回 true。由深到浅非递归地删：有东西刚写进来就
  /// 删不掉。
  static Future<bool> _removeIfEmptyShell(Directory dir) async {
    final List<Directory> shell = <Directory>[dir];
    await for (final FileSystemEntity e in listTree(dir.path)) {
      if (e is! Directory) return false;
      shell.add(e);
    }
    shell.sort((Directory a, Directory b) => b.path.length - a.path.length);
    for (final Directory d in shell) {
      await d.delete();
    }
    return true;
  }

  static Future<FileSystemEntityType> _typeOf(String path) =>
      FileSystemEntity.type(path, followLinks: false);
}
