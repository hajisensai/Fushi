import 'dart:io';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';
import 'package:fushi_core/fushi_core.dart' show filesHaveSameContent;
import 'package:fushi_engine/leaderboard/leaderboard_identity.dart';
import 'package:fushi_engine/storage/long_path_tree.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fushi/src/media/privacy/media_lock_auth.dart'
    show MediaLockThrottle;
import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/data_root_provenance.dart';
import 'package:fushi/src/storage/secure_storage_file.dart';
import 'package:fushi/src/storage/storage_entity_identity.dart';

/// BUG-6372：把旧版数据根迁移误搬进 `<数据根>/support` 的平台固定项
/// （[platformFixedAreaOf]）移回平台目录。
///
/// 旧版迁移只把偏好文件留在平台目录，其余连同浏览器扩展副本、签名私钥、图标、日志一起
/// 搬走，而读写方一直按平台目录找它们。
///
/// - **只移不可再生的**：用户数据与控制状态（图标、日志、私钥、记住的密码……）。能重新生成 /
///   重新下载的（扩展副本、运行时 DLL、安装包、缓存）一律不从数据根导入，留在原处；浏览器
///   扩展由 [_PlatformFixedRestore._scheduleExtensionRebuild] 安排从内置资产重建。
/// - **不覆盖**：平台目录已有同名内容时按文件合并进去，仍撞名的文件两份都留。
/// - **可中断、可重复**：同盘改名；跨盘先复制进 [AppStorageArea.platformFixedRestore]、
///   落盘、逐字节核对，再改名就位，最后才删源。任何时刻被杀，至少有一份完整的在原处或
///   已就位。
/// - **不删唯一一份**：用户可能自己把平台目录（或里面某一项）做成了指向数据根的链接，两个
///   路径其实是同一份东西。所以按真实路径与文件身份判断，不按路径字面；每次删源之前都再判
///   一次（[_PlatformFixedRestore._deleteSource]），删了什么都写进报告。
/// - **没有误搬时**只列一次 `<数据根>/support` 的顶层。
///
/// 签名私钥与加密存储另有规则，见 [_PlatformFixedRestore._restoreCrxKey] 与
/// [_PlatformFixedRestore._restoreSecrets]。只收确认过是本机用过的数据根
/// （[DataRootProvenance.confirm]）。
Future<PlatformFixedRestoreReport> restorePlatformFixedEntries(
  ConfirmedDataRoot root, {
  @visibleForTesting
  PlatformFixedRestoreHooks hooks = const PlatformFixedRestoreHooks(),
}) => _PlatformFixedRestore(root, hooks).run();

/// 启动时的入口：数据根在自定义位置才有事可做。必须早于任何读平台固定项的代码
/// （窗口图标、日志、扩展刷新），晚于偏好存储就绪（要读 `data_root`）。绝不抛错。
Future<void> restorePlatformFixedEntriesAtStartup() async {
  // 中途出了任何岔子，都当作旧钥匙还没处理。
  bool keyPending = true;
  try {
    // 数据根所在的盘不可达时，解析会在限时内退回平台目录，两者相同就没什么可恢复的。
    final Directory from = await AppPaths.supportRootDirectory();
    final Directory to = await AppPaths.platformSupportRootDirectory();
    final DataRootProvenance provenance = await DataRootProvenance.load();
    final bool registered = await provenance.registerLegacyRootOnce(
      support: from,
      platform: to,
    );
    final bool earlierKeyPending = await _retryUnfinishedRoots(provenance, to);
    if (p.equals(from.path, to.path)) {
      keyPending = earlierKeyPending || provenance.hasConfiguredRoot;
      return;
    }
    final (:ConfirmedDataRoot? root, :bool undecided) = await provenance
        .confirm(support: from, platform: to, isCurrent: true);
    if (root == null) {
      final List<String> left = await platformFixedLeftovers(
        support: from,
        platform: to,
      );
      keyPending =
          earlierKeyPending ||
          ((undecided || !registered) &&
              _anyIn(left, AppStorageArea.browserExtensionCrxKey));
      if (left.isNotEmpty) {
        _addStartupReport(
          'data root not confirmed as used here, not imported: '
          '${left.join(', ')}',
        );
      }
      return;
    }
    final PlatformFixedRestoreReport report = await restorePlatformFixedEntries(
      root,
    );
    keyPending = earlierKeyPending || report.signingKeyPending;
    if (!report.isEmpty) _addStartupReport('$report');
    _startupUnmergedSecrets = <String>[
      ..._startupUnmergedSecrets,
      ...report.unmergedSecrets,
    ];
  } catch (e) {
    _addStartupReport('skipped: $e');
  } finally {
    _signingKeyPending = keyPending;
  }
}

/// 迁走时没移成的旧数据根再试一次，这次成了就撤销登记。返回签名私钥是不是还没处理成；盘没
/// 接上的不算——那块盘可能再也不会接上，不能一直不许签名。
Future<bool> _retryUnfinishedRoots(
  DataRootProvenance provenance,
  Directory to,
) async {
  bool keyPending = false;
  for (final String path in provenance.unfinishedSupportRoots) {
    final Directory support = Directory(path);
    if (!await support.exists().timeout(
      const Duration(seconds: 2),
      onTimeout: () => false,
    )) {
      continue;
    }
    final (:ConfirmedDataRoot? root, :bool undecided) = await provenance
        .confirm(support: support, platform: to, isCurrent: false);
    if (undecided) keyPending = true;
    if (root == null) continue;
    final PlatformFixedRestoreReport report = await restorePlatformFixedEntries(
      root,
    );
    if (report.signingKeyPending) keyPending = true;
    if (!report.isEmpty) _addStartupReport('$report');
    _startupUnmergedSecrets = <String>[
      ..._startupUnmergedSecrets,
      ...report.unmergedSecrets,
    ];
    if (report.failures.isEmpty) {
      await provenance.release(
        path,
        keepListed: _anyIn(
          await platformFixedLeftovers(support: support, platform: to),
          AppStorageArea.secureStorage,
        ),
      );
    }
  }
  return keyPending;
}

bool _anyIn(List<String> paths, AppStorageArea area) =>
    paths.any((String path) => platformFixedAreaOf(p.basename(path)) == area);

void _addStartupReport(String text) =>
    _startupReport = _startupReport == null ? text : '$_startupReport\n$text';

bool _signingKeyPending = false;

/// 数据根里还有（或可能有）旧的扩展签名私钥，这次启动没能处理成，下次再试。这期间不许新生成
/// 一把（`writeBrowserExtensionCrx`）：新的一旦占了现用位置，旧钥就只能靠边放，扩展 ID 永久
/// 改变。
bool get extensionSigningKeyPending => _signingKeyPending;

String? _startupReport;
List<String> _startupUnmergedSecrets = const <String>[];

/// 启动那次没能合并的加密存储文件（里面可能有记住的压缩包密码），取走即清。首页首帧据此
/// 告诉用户它们在哪（`secure_storage_unmerged_notice.dart`）。
List<String> takeUnmergedSecretsAtStartup() {
  final List<String> paths = _startupUnmergedSecrets;
  _startupUnmergedSecrets = const <String>[];
  return paths;
}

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

  /// 平台目录已有另一份、或是搬不了的链接，所以留在数据根里的。
  final List<String> conflicts = <String>[];

  /// 能重新生成 / 重新下载、所以没有导入的，留在数据根里。只有它们时 [isEmpty] 仍为 true，
  /// 免得每次启动都写一遍日志。
  final List<String> skipped = <String>[];

  /// 没移成的，`路径: 原因`；下次启动重试。
  final List<String> failures = <String>[];

  /// 已经确认平台目录有完整一份之后删掉的，`删掉的 (留着的那份)`。
  final List<String> removed = <String>[];

  /// 签名私钥这次没处理成，下次启动再试；见 [extensionSigningKeyPending]。
  bool signingKeyPending = false;

  /// 签名私钥、加密存储怎么处理的，以及哪些其实是同一份。不含任何密码、键名。
  final List<String> notes = <String>[];

  /// 没能合并、原样留着的加密存储文件（解不开的，或核对没通过的）。
  final List<String> unmergedSecrets = <String>[];

  bool get isEmpty =>
      restored.isEmpty &&
      conflicts.isEmpty &&
      failures.isEmpty &&
      removed.isEmpty &&
      unmergedSecrets.isEmpty &&
      notes.isEmpty;

  @override
  String toString() => <String>[
    for (final String path in restored) 'moved back: $path',
    for (final String note in notes) note,
    for (final String path in removed) 'removed duplicate: $path',
    for (final String path in unmergedSecrets)
      'secure storage file cannot be merged, left: $path',
    for (final String path in conflicts) 'left in the data root: $path',
    for (final String path in skipped) 'regenerable, not imported: $path',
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

  /// 复制进暂存目录、落盘之后，核对并改名就位之前。
  place,

  /// 就位之后、删源之前。
  deleteSource,
}

/// 误搬走的扩展副本已经安排过重建（平台偏好，bool）。
@visibleForTesting
const String browserExtensionRebuiltPrefKey = 'browser_extension_rebuilt';

/// 能重新生成 / 重新下载的：不从数据根导入。扩展代码、运行时 DLL、安装包是可执行的，而数据根
/// 是用户能随便改、能拷来拷去的目录；重新生成的一定是这一版自己的。
bool _isRegenerable(AppStorageArea area) => switch (area.lifecycle) {
  StorageLifecycle.derived ||
  StorageLifecycle.cache ||
  StorageLifecycle.redownloadable => true,
  StorageLifecycle.userData ||
  StorageLifecycle.libraryContent ||
  StorageLifecycle.control => false,
};

class _PlatformFixedRestore {
  _PlatformFixedRestore(this.root, this.hooks);

  final ConfirmedDataRoot root;
  Directory get from => root.support;
  Directory get to => root.platform;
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
        // 暂存目录里只会是半成品。
        if (area == null ||
            area == AppStorageArea.sharedPreferences ||
            area == AppStorageArea.dataRootMoveJournal ||
            area == AppStorageArea.platformFixedRestore) {
          continue;
        }
        misplaced.add((e, area));
      }
      if (misplaced.isEmpty) return report;
      if (await to.exists() && await isSameStorageEntity(from.path, to.path)) {
        report.notes.add('${to.path} is the same directory as ${from.path}');
        return report;
      }
      await _clearStaging();
    } on FileSystemException catch (e) {
      report.failures.add('${from.path}: $e');
      report.signingKeyPending = true;
      return report;
    }
    final List<String> extensionCopies = <String>[];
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
        if (_isRegenerable(area)) {
          report.skipped.add(entity.path);
          if (area == AppStorageArea.browserExtension && entity is Directory) {
            extensionCopies.add(target);
          }
          continue;
        }
        if (await _typeOf(target) != FileSystemEntityType.notFound &&
            await isSameStorageEntity(entity.path, target)) {
          report.notes.add('$target is the same entry as ${entity.path}');
          continue;
        }
        if (area == AppStorageArea.browserExtensionCrxKey &&
            entity is File &&
            p.equals(target, area.pathUnder(to.path))) {
          await _restoreCrxKey(entity, target);
        } else if (area == AppStorageArea.secureStorage) {
          if (entity is File && p.equals(target, area.pathUnder(to.path))) {
            await _restoreSecrets(entity, target);
          } else {
            // 旧格式、改名留下的：插件不读它们，搬过来也没用。
            report.unmergedSecrets.add(entity.path);
          }
        } else {
          await _restore(entity, target);
        }
        // 没报错也可能没移成（用户把它做成了链接）：现用位置还空着就不许新生成。
        if (area == AppStorageArea.browserExtensionCrxKey &&
            await _typeOf(area.pathUnder(to.path)) ==
                FileSystemEntityType.notFound &&
            await _typeOf(entity.path) != FileSystemEntityType.notFound) {
          report.signingKeyPending = true;
        }
      } on FileSystemException catch (e) {
        report.failures.add('${entity.path}: $e');
        if (area == AppStorageArea.secureStorage) {
          report.unmergedSecrets.add(entity.path);
        }
        if (area == AppStorageArea.browserExtensionCrxKey) {
          report.signingKeyPending = true;
        }
      }
    }
    await _rebuildExtensionsOnce(extensionCopies);
    try {
      await _clearStaging();
    } on FileSystemException catch (e) {
      debugPrint('PlatformFixedRestore: staging not removed: $e');
    }
    return report;
  }

  /// 给 [targets]（平台目录里扩展副本该在的位置）安排重建。私钥还没处理成时不安排：副本和
  /// `.crx` 占位一出现，刷新就要签名。整件事一辈子只做一次：数据根里的旧副本不删，用户之后
  /// 自己删掉平台目录里的扩展，就不能每次启动又给他建回来。
  Future<void> _rebuildExtensionsOnce(List<String> targets) async {
    if (targets.isEmpty || report.signingKeyPending) return;
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(browserExtensionRebuiltPrefKey) ?? false) return;
    try {
      for (final String target in targets) {
        await _scheduleExtensionRebuild(target);
      }
      if (!await prefs.setBool(browserExtensionRebuiltPrefKey, true)) {
        report.failures.add('cannot record the browser extension rebuild');
      }
    } on FileSystemException catch (e) {
      report.failures.add('browser extension rebuild: $e');
    }
  }

  /// 旧版把扩展副本搬走了、平台目录里没有：浏览器还按平台目录的绝对路径记着它。不搬回那份
  /// 代码，只放一个空目录——启动时的刷新（`refreshBundledBrowserExtensionIfStale`）见到没有
  /// 指纹的副本就从内置资产整份重建。它只重打已经存在的 `.crx`，所以旧位置有 `.crx` 时一并
  /// 放个空的占位，由归位的私钥重新签。目录最后建：中途被杀，下次还会再走到这里。
  Future<void> _scheduleExtensionRebuild(String target) async {
    if (await _typeOf(target) != FileSystemEntityType.notFound) return;
    const AppStorageArea crx = AppStorageArea.browserExtensionCrx;
    if (p.equals(target, AppStorageArea.browserExtension.pathUnder(to.path)) &&
        await File(crx.pathUnder(from.path)).exists() &&
        await _typeOf(crx.pathUnder(to.path)) ==
            FileSystemEntityType.notFound) {
      await File(crx.pathUnder(to.path)).create(recursive: true);
    }
    await Directory(target).create(recursive: true);
    report.notes.add('browser extension will be rebuilt in $target');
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
  /// - 平台目录有，但不是一把有效的钥匙（写到一半断电、内容坏了；与 `browser_extension_crx`
  ///   读钥匙时同一判据）→ 它签不了名，改名留着，旧钥归位；旧钥也无效就只放在旁边，不占现用
  ///   位置（在那里会被当场覆盖）；
  /// - 平台目录有另一把 → 继续用它，旧钥改名放在旁边（`<钥匙>.<指纹>`）并写日志。旧扩展仍
  ///   装着的用户可以把它换回来。
  Future<void> _restoreCrxKey(File stray, String target) async {
    final bool strayUsable = await _isUsableKey(stray);
    final File current = File(target);
    if (await _typeOf(target) != FileSystemEntityType.notFound) {
      if (await filesHaveSameContent(stray, current)) {
        await _deleteSource(stray, keeper: target);
        return;
      }
      if (!strayUsable || await _isUsableKey(current)) {
        final String aside = await _keepBeside(stray, target);
        report.notes.add(
          'two extension signing keys: $target stays in use, the previous one '
          'is kept as $aside',
        );
        return;
      }
      final String aside = await _moveAside(current);
      report.notes.add(
        'extension signing key in $target was invalid (kept as $aside); '
        'the previous key is back in use',
      );
    }
    if (strayUsable) {
      await _place(stray, target);
    } else {
      await _keepBeside(stray, target);
    }
  }

  static Future<bool> _isUsableKey(File key) async {
    try {
      LeaderboardIdentity.fromPrivateKey(await key.readAsBytes());
      return true;
    } on FormatException {
      return false;
    } on ArgumentError catch (e) {
      // 原生库装不上：判断不了，什么都别动。
      throw FileSystemException('cannot check the key: $e', key.path);
    }
  }

  /// 加密存储文件（格式与绑定见 [WindowsSecureStorageFile]）。
  ///
  /// 旧版误搬之后，插件在平台目录另起了一份，旧密码就再也读不到了。两份都解得开时按键
  /// 合并：在用的那份一个字都不丢、同名键以它为准，只补上它没有的；写进暂存目录、落盘、
  /// 解回来核对一致才换上，换上后再核对一遍，然后**删掉旧文件**——留着的话，用户之后「忘记
  /// 全部密码」时那一份里还有。解不开或核对没通过的（换过 Windows 用户、文件坏了、
  /// 没有这种文件的平台）原样留着并告诉用户——插件读到解不开的文件会当场删掉，所以绝不能把
  /// 它放到现用位置。反过来现用那份解不开、旧的解得开时，现用那份改名留着、旧的归位。
  ///
  /// 里面有什么（Windows）：
  /// - 记住的压缩包密码：互相独立，合并补齐即可；用户「忘记全部密码」过就一个都不带回来
  ///   （[ConfirmedDataRoot.archivePasswordsForgotten]）——那时数据根所在的盘可能没接上；
  /// - 隐私锁输错口令的冷却记录（[MediaLockThrottle.storageKey]）：**不从旧文件带回来**。
  ///   隐私锁本身不在这里——有没有上锁、口令摘要都在数据库里，这个文件怎么合并都不会让锁
  ///   失效。带回旧的冷却记录反而可能把人锁在外面：在用的那份没有它（或整个文件都
  ///   还没有），就是误搬之后没输错过、或者输对后清零了，旧记录已经作废；而记录一旦读不懂，锁会按「一直在冷却」处理，Windows
  ///   上又没有系统验证可走，口令正确也进不去。不带回来至多少等一轮（最长一小时）冷却，口令
  ///   照样要输对。在用的那份里有冷却就原样保留，合并不能拿来跳过正在进行的冷却；
  /// - 音乐 / 追踪插件的数据密钥在 Windows 上不存这里（`music_plugin_vault_key.dart`）。
  Future<void> _restoreSecrets(File stray, String target) async {
    final SecureStorageFileCodec? codec = SecureStorageFileCodec.forPlatform();
    final Map<String, String>? old = codec?.decode(await stray.readAsBytes());
    final FileSystemEntityType type = await _typeOf(target);
    if (codec == null ||
        old == null ||
        (type != FileSystemEntityType.notFound &&
            type != FileSystemEntityType.file)) {
      report.unmergedSecrets.add(stray.path);
      return;
    }
    final File live = File(target);
    Uint8List? liveBytes;
    Map<String, String> current = const <String, String>{};
    if (type == FileSystemEntityType.file) {
      liveBytes = await live.readAsBytes();
      final Map<String, String>? decoded = codec.decode(liveBytes);
      if (decoded != null) {
        current = decoded;
      } else {
        final String aside = await _moveAside(live);
        report.unmergedSecrets.add(aside);
        report.notes.add(
          'secure storage in $target was unreadable (kept as $aside); '
          'the previous file is back in use',
        );
        liveBytes = null;
      }
    }
    bool forgotten(String key) =>
        root.archivePasswordsForgotten &&
        key.startsWith(archivePasswordKeyPrefix);
    bool dropped(String key) =>
        key == MediaLockThrottle.storageKey || forgotten(key);
    if (liveBytes == null && !old.keys.any(dropped)) {
      return _place(stray, target);
    }
    final Map<String, String> merged = <String, String>{
      for (final MapEntry<String, String> e in old.entries)
        if (!dropped(e.key)) e.key: e.value,
      ...current,
    };
    if (merged.length > current.length) {
      await _clearStaging();
      await _staging.create(recursive: true);
      final File staged = File(p.join(_staging.path, p.basename(target)));
      await staged.writeAsBytes(codec.encode(merged), flush: true);
      hooks.onStep?.call(PlatformFixedRestoreStep.place, stray.path);
      if (!mapEquals(codec.decode(await staged.readAsBytes()), merged)) {
        throw FileSystemException('merged copy does not read back', target);
      }
      final bool unchanged = liveBytes == null
          ? await _typeOf(target) == FileSystemEntityType.notFound
          : listEquals(await live.readAsBytes(), liveBytes);
      if (!unchanged) {
        throw FileSystemException('changed while merging', target);
      }
      await staged.rename(target);
      if (!mapEquals(codec.decode(await live.readAsBytes()), merged)) {
        throw FileSystemException('merged file does not read back', target);
      }
    }
    if (await _typeOf(target) == FileSystemEntityType.notFound) {
      // 里面只有不带回来的（作废的冷却记录、用户已经要求忘记的密码）：直接删。
      await stray.delete();
      report.removed.add('${stray.path} (nothing in it to carry over)');
      return;
    }
    await _deleteSource(stray, keeper: target);
    report.notes.add(
      'secure storage: ${merged.length - current.length} entries merged into '
      '$target',
    );
  }

  /// 把 [stray] 收在 [target] 旁边（名字带内容指纹），不占现用位置；返回那个路径。
  Future<String> _keepBeside(File stray, String target) async {
    final String aside = await _asidePath(stray, target);
    if (await _typeOf(aside) == FileSystemEntityType.file &&
        await filesHaveSameContent(stray, File(aside))) {
      await _deleteSource(stray, keeper: aside);
    } else {
      await _place(stray, aside);
    }
    return aside;
  }

  /// 把现用位置上坏掉的 [current] 改名挪开；返回新路径。
  static Future<String> _moveAside(File current) async {
    final String aside = await _asidePath(current, current.path);
    if (await _typeOf(aside) != FileSystemEntityType.notFound) {
      throw FileSystemException('name is taken', aside);
    }
    await current.rename(aside);
    return aside;
  }

  static Future<String> _asidePath(File content, String target) async {
    final String digest = sha256
        .convert(await content.readAsBytes())
        .toString();
    return '$target.${digest.substring(0, 16)}';
  }

  Future<void> _restore(FileSystemEntity source, String target) async {
    final FileSystemEntityType type = await _typeOf(target);
    if (type == FileSystemEntityType.notFound) {
      return _place(source, target);
    }
    if (source is File && type == FileSystemEntityType.file) {
      // 上次复制完、没来得及删源就被杀了。
      if (await filesHaveSameContent(source, File(target))) {
        return _deleteSource(source, keeper: target);
      }
    } else if (source is Directory && type == FileSystemEntityType.directory) {
      if (await _removeIfEmptyShell(Directory(target))) {
        report.removed.add('$target (empty)');
        return _place(source, target);
      }
      for (final FileSystemEntity child
          in await source.list(followLinks: false).toList()) {
        try {
          await _restore(child, p.join(target, p.basename(child.path)));
        } on FileSystemException catch (e) {
          report.failures.add('${child.path}: $e');
        }
      }
      if (await source.list(followLinks: false).isEmpty) {
        await source.delete();
        report.removed.add('${source.path} (empty)');
      }
      return;
    }
    report.conflicts.add(source.path);
  }

  /// 把 [source] 放到还空着的 [target]。
  ///
  /// app 自己从不在平台目录里建链接，有就是用户放的，这里也不新建：Windows 上建符号链接要
  /// 特权，开了 RedirectionGuard 的进程还会拒走链接（BUG-5805）。所以只改名；改名搬不了的
  /// （相对目标换了目录就指不到、跨盘只能重建）连同所在的整项原样留在数据根并记进报告。
  Future<void> _place(FileSystemEntity source, String target) async {
    if (source is Link && !p.isAbsolute(await source.target())) {
      report.conflicts.add(source.path);
      return;
    }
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
    if (await _containsLink(source)) {
      report.conflicts.add(source.path);
      return;
    }
    final String staged = p.join(_staging.path, p.basename(target));
    await _clearStaging();
    await _staging.create(recursive: true);
    await _copy(source, staged);
    hooks.onStep?.call(PlatformFixedRestoreStep.place, source.path);
    if (!await _isSameTree(source, staged)) {
      throw FileSystemException('copy differs from the original', source.path);
    }
    if (await _typeOf(target) != FileSystemEntityType.notFound) {
      throw FileSystemException('target appeared meanwhile', target);
    }
    await (source is Directory ? Directory(staged) : File(staged)).rename(
      target,
    );
    report.restored.add(source.path);
    await _deleteSource(source, keeper: target);
  }

  /// 复制，每个文件都落盘。目录项本身 Dart 没有落盘的接口，靠文件系统日志保证顺序：改名
  /// 就位与删源都排在这些数据之后。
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
        throw FileSystemException('a link appeared while copying', source.path);
      case File():
        hooks.onStep?.call(PlatformFixedRestoreStep.copy, source.path);
        final RandomAccessFile out = await File(
          target,
        ).open(mode: FileMode.write);
        try {
          await for (final List<int> chunk in source.openRead()) {
            await out.writeFrom(chunk);
          }
          await out.flush();
        } finally {
          await out.close();
        }
    }
  }

  static Future<bool> _containsLink(FileSystemEntity source) async {
    if (source is! Directory) return source is Link;
    await for (final FileSystemEntity e in listTree(source.path)) {
      if (e is Link) return true;
    }
    return false;
  }

  /// [copy] 与 [source] 是不是逐项、逐字节一致。
  static Future<bool> _isSameTree(FileSystemEntity source, String copy) async {
    final FileSystemEntityType type = await _typeOf(copy);
    switch (source) {
      case Directory():
        if (type != FileSystemEntityType.directory) return false;
        final List<FileSystemEntity> children = await source
            .list(followLinks: false)
            .toList();
        if (await Directory(copy).list(followLinks: false).length !=
            children.length) {
          return false;
        }
        for (final FileSystemEntity child in children) {
          if (!await _isSameTree(child, p.join(copy, p.basename(child.path)))) {
            return false;
          }
        }
        return true;
      case Link():
        return false;
      default:
        return type == FileSystemEntityType.file &&
            await filesHaveSameContent(source as File, File(copy));
    }
  }

  /// [keeper] 已经有完整一份之后删掉数据根里的 [source]；删不掉只是多占空间。
  ///
  /// 这是唯一会删文件的地方：两条路径指着同一份东西时绝不删。
  Future<void> _deleteSource(
    FileSystemEntity source, {
    required String keeper,
  }) async {
    if (await isSameStorageEntity(source.path, keeper, orNested: true)) {
      report.notes.add('$keeper is the same entry as ${source.path}');
      return;
    }
    hooks.onStep?.call(PlatformFixedRestoreStep.deleteSource, source.path);
    try {
      await source.delete(recursive: true);
      report.removed.add('${source.path} (kept: $keeper)');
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

/// 数据根的 [support] 顶层还留着的平台固定项（app 不会再从那里读它们）；[support] 就是平台
/// 目录 [platform]、或某一项其实是同一份时不算。
Future<List<String>> platformFixedLeftovers({
  required Directory support,
  required Directory platform,
}) async {
  final List<String> left = <String>[];
  if (!await support.exists() ||
      (await platform.exists() &&
          await isSameStorageEntity(support.path, platform.path))) {
    return left;
  }
  await for (final FileSystemEntity e in support.list(followLinks: false)) {
    final String name = p.basename(e.path);
    if (platformFixedAreaOf(name) == null) continue;
    final String home = p.join(platform.path, name);
    if (await FileSystemEntity.type(home) != FileSystemEntityType.notFound &&
        await isSameStorageEntity(e.path, home)) {
      continue;
    }
    left.add(e.path);
  }
  return left..sort();
}
