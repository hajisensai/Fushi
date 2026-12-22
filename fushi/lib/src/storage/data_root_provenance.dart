import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:fushi_engine/utils/misc/atomic_text_file.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fushi/src/storage/app_paths.dart';
import 'package:fushi/src/storage/app_storage_areas.dart';
import 'package:fushi/src/storage/secure_storage_file.dart';
import 'package:fushi/src/storage/storage_entity_identity.dart';

/// 「这个数据根确认是本机用过的」的凭证，只能由 [DataRootProvenance.confirm] 发出。从数据根
/// 恢复平台固定项（`restorePlatformFixedEntries`）只收它：没确认过就没有东西可传。
class ConfirmedDataRoot {
  const ConfirmedDataRoot._(
    this.support,
    this.platform, {
    required this.archivePasswordsForgotten,
  });

  /// 单测直接造一个，跳过确认。
  @visibleForTesting
  const ConfirmedDataRoot.forTesting({
    required this.support,
    required this.platform,
    this.archivePasswordsForgotten = false,
  });

  /// 数据根里的 support 目录。
  final Directory support;

  /// 平台 support 目录。
  final Directory platform;

  /// 用户「忘记全部密码」过：旧文件里记住的压缩包密码不许再带回来。误搬的文件都是旧版留下的，
  /// 一定早于那次操作；之后新存的密码在现用文件里，不受影响。
  final bool archivePasswordsForgotten;
}

/// 本机用过哪些自定义数据根。
///
/// 平台固定项（签名私钥、记住的密码……）只有旧版误搬过去的才该移回平台目录（BUG-6372）。而
/// 迁移的目标可以是一个本来就放着这些名字的目录——别人的数据根、别处拷来的备份；把里面的
/// 私钥、密码当成自己的收进来，等于让那个目录的主人替用户做主。所以**确认用过才恢复**，
/// 没登记、路径对不上、标记读不到，一律当作没用过，只列出、不导入。
///
/// 登记表在平台目录的偏好文件里（[registryPrefKey]，每项是 support 目录的路径，用过的另带
/// 一个随机 ID）；数据根里放一个写着同一 ID 的标记（[AppStorageArea.dataRootMarker]）。
/// 两边都对上才算：
/// - 只有路径：同一路径换了盘、换了内容，标记不在或 ID 不同，不认；
/// - 只有标记：标记被连同目录拷到别处，那里的路径没登记，不认。标记不随数据根搬移，备份与
///   同步也不带它（它们只收指定的内容树）。
///
/// 谁会登记成用过：只有 [registerLegacyRootOnce]，即升级到这一版时正在用的那个——它是旧版
/// 迁移过去的，旧版拒绝任何已有数据的目标，里面的固定项只能是本机搬去的。这一版不再把固定项
/// 搬进数据根，所以新选的目录里若有，就不是本机放的：[adopt] 登记成未核实，之后成为当前数据
/// 根也一样。
class DataRootProvenance {
  const DataRootProvenance(this._prefs);

  static Future<DataRootProvenance> load() async =>
      DataRootProvenance(await SharedPreferences.getInstance());

  static const String registryPrefKey = 'data_root_registry';
  static const String legacyRegisteredPrefKey =
      'data_root_registry_legacy_done';

  final SharedPreferences _prefs;

  /// 登记过的 support 目录，用过的与未核实的都在内。
  List<String> get knownSupportRoots => <String>[
    for (final _Entry e in _entries()) e.path,
  ];

  /// 登记为用过、但已经不是当前数据根的：迁走时有没移成的，还留着登记。
  List<String> get unfinishedSupportRoots {
    final String? current = _configuredSupport();
    return <String>[
      for (final _Entry e in _entries())
        if (e.id != null && (current == null || !p.equals(e.path, current)))
          e.path,
    ];
  }

  bool get hasConfiguredRoot => _configuredSupport() != null;

  /// 可信判断的唯一入口：[support] 确认是本机用过的才给凭证，否则 `root` 为 null；其中读盘
  /// 出错、这次判断不了的，`undecided` 为 true，下次可能就确认得了。[isCurrent] = 它是当前数据根，此时还要求与 `data_root` 偏好里写的是同一个目录
  /// （macOS 的书签会跟着改名的文件夹走，解析出的可能已不是当初登记的那个），因此必须在
  /// 改写该偏好**之前**调用。
  Future<({ConfirmedDataRoot? root, bool undecided})> confirm({
    required Directory support,
    required Directory platform,
    required bool isCurrent,
  }) async {
    try {
      if (isCurrent) {
        final String? configured = _configuredSupport();
        if (configured == null ||
            !await _isSameRoot(configured, support.path)) {
          return (root: null, undecided: false);
        }
      }
      final String? id = await _readMarker(support.path);
      if (id == null) return (root: null, undecided: false);
      for (final _Entry e in _entries()) {
        if (e.id == id && await isSameStorageEntity(e.path, support.path)) {
          return (
            root: ConfirmedDataRoot._(
              support,
              platform,
              archivePasswordsForgotten:
                  _prefs.getBool(archivePasswordsForgottenPrefKey) ?? false,
            ),
            undecided: false,
          );
        }
      }
    } on FileSystemException {
      return (root: null, undecided: true);
    }
    return (root: null, undecided: false);
  }

  /// 升级步骤，一辈子只做一次：把此刻正在用的数据根 [support] 登记为用过。做过之后再出现的
  /// 没登记的数据根一律不认。它与 `data_root` 偏好写的不是同一个目录时登记成未核实。
  ///
  /// 返回做完没有。数据根所在的盘这次没接上（[support] 退回了 [platform]）、标记写不成或读不
  /// 回来时什么都不登记，留到下次再做；其间新选的目录都先经 [adopt] 登记，不会被它顺手认成
  /// 用过。
  Future<bool> registerLegacyRootOnce({
    required Directory support,
    required Directory platform,
  }) async {
    if (_prefs.getBool(legacyRegisteredPrefKey) ?? false) return true;
    final String? configured = _configuredSupport();
    if (configured != null) {
      if (p.equals(support.path, platform.path)) return false;
      if (!_isRegistered(configured) && !_isRegistered(support.path)) {
        final String? id;
        try {
          id = await _isSameRoot(configured, support.path)
              ? await _mark(support.path)
              : null;
        } on FileSystemException {
          return false;
        }
        await _write(<_Entry>[..._entries(), _Entry(support.path, id)]);
      }
    }
    if (!await _prefs.setBool(legacyRegisteredPrefKey, true)) {
      throw const FileSystemException('cannot record the data root upgrade');
    }
    return true;
  }

  /// 就要把 [supportRoot] 写成新的数据根：没登记过就登记成未核实。必须先于写 `data_root`。
  /// 写不进去就抛，调用方不得继续。
  Future<void> adopt(String supportRoot) async {
    if (_isRegistered(supportRoot)) return;
    await _write(<_Entry>[..._entries(), _Entry(supportRoot, null)]);
  }

  /// 已经从 [supportRoot] 迁走、里面误搬的也处理完了：撤销登记，它以后就是个普通目录。
  /// [keepListed]：里面还留着加密存储的旧文件，保留一条未核实的，「忘记全部密码」时要找它。
  Future<void> release(String supportRoot, {required bool keepListed}) async {
    await _write(<_Entry>[
      for (final _Entry e in _entries())
        if (!p.equals(e.path, supportRoot)) e,
      if (keepListed) _Entry(supportRoot, null),
    ]);
    // 登记已撤，标记删不掉也不再有意义。
    try {
      final File marker = _marker(supportRoot);
      if (await marker.exists()) await marker.delete();
    } on FileSystemException {
      return;
    }
  }

  String? _configuredSupport() {
    final String? root = _prefs.getString(AppPaths.dataRootPrefKey);
    return root == null || root.trim().isEmpty
        ? null
        : p.join(root, AppPaths.dataRootSupportChild);
  }

  /// 在 [support] 里写下标记并读回，返回 ID；做不成就抛 [FileSystemException]。
  static Future<String> _mark(String support) async {
    // 写标记会顺手建目录：目录不在就是盘出了岔子，别建出一个空的来。
    if (!await Directory(support).exists()) {
      throw FileSystemException('data root is not there', support);
    }
    final Random random = Random.secure();
    final String id = <String>[
      for (int i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
    await writeTextFileAtomically(_marker(support), id);
    if (await _readMarker(support) != id) {
      throw FileSystemException('marker does not read back', support);
    }
    return id;
  }

  /// 偏好里写的 [configured] 与解析出的 [support] 是不是同一个目录。写法一致就不必读盘；写法
  /// 不同而 [configured] 已经不在（文件夹改了名），就不是。
  static Future<bool> _isSameRoot(String configured, String support) async =>
      p.equals(configured, support) ||
      (await Directory(configured).exists() &&
          await isSameStorageEntity(configured, support));

  static File _marker(String support) =>
      File(AppStorageArea.dataRootMarker.pathUnder(support));

  static Future<String?> _readMarker(String support) async {
    try {
      final String? id = await readAtomicallyWrittenTextFileIfExists(
        _marker(support),
      );
      return id == null || id.trim().isEmpty ? null : id.trim();
    } on FormatException {
      return null;
    }
  }

  bool _isRegistered(String supportRoot) =>
      _entries().any((_Entry e) => p.equals(e.path, supportRoot));

  List<_Entry> _entries() {
    try {
      final Object? raw = jsonDecode(_prefs.getString(registryPrefKey) ?? '[]');
      return <_Entry>[
        if (raw is List<Object?>)
          for (final Object? e in raw)
            if (e is Map<String, Object?> && e['path'] is String)
              _Entry(e['path']! as String, e['id'] as String?),
      ];
    } on FormatException {
      return const <_Entry>[];
    }
  }

  Future<void> _write(List<_Entry> entries) async {
    final String json = jsonEncode(<Object>[
      for (final _Entry e in entries)
        <String, Object>{'path': e.path, 'id': ?e.id},
    ]);
    if (!await _prefs.setString(registryPrefKey, json)) {
      throw const FileSystemException('cannot record the data root');
    }
  }
}

/// [id] 为 null = 未核实。
class _Entry {
  const _Entry(this.path, this.id);

  final String path;
  final String? id;
}
