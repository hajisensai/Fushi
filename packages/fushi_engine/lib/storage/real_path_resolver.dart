import 'dart:io';
import 'dart:math' as math;

import 'package:fushi_core/fushi_core.dart';
import 'package:path/path.dart' as p;

/// 成批解析「这条路径此刻落在哪个真实物理位置」，结果与逐条调
/// [resolveRealPathIdentity] 相同，盘上往返少得多：
///
/// - 同一目录下的多条路径只解析一次目录、列一次目录。目录里**不是链接**的那一项，真实
///   位置就是「目录的真实位置 + 它自己的名字」；是链接的（末级本身是链接、OneDrive 占位
///   这类重解析点也算）、或列表里对不上名字的（短文件名、大小写 / 归一化不同、已经不在），
///   仍单独解析，不漏判；
/// - 目录本身够不着时，下面的只问一次；整个盘符 / 网络共享都不在时，上面的都不再逐条去等
///   超时；
/// - 不同目录之间限并发（[concurrency]）。
///
/// 结果在本实例里缓存，一个实例只代表一个时刻；要再核一次用 [recheck]。
class RealPathResolver {
  RealPathResolver({
    this.concurrency = 8,
    Future<ResolvedPathIdentity> Function(String path) resolveOne =
        resolveRealPathIdentity,
  }) : _resolveOne = resolveOne;

  final int concurrency;
  final Future<ResolvedPathIdentity> Function(String path) _resolveOne;

  /// 键是 [platformPathKey]。
  final Map<String, ResolvedPathIdentity> _identities =
      <String, ResolvedPathIdentity>{};
  final Map<String, Future<bool>> _rootGone = <String, Future<bool>>{};
  final Set<String> _goneRoots = <String>{};

  static const ResolvedPathIdentity _unresolvable = (
    kind: PathIdentityKind.unresolvable,
    key: null,
  );

  /// [path] 的真实位置。单条直接问盘；一批先交给 [resolveAll]。
  Future<ResolvedPathIdentity> resolve(String path) async {
    if (!_resolvable(path)) return _unresolvable;
    final String key = platformPathKey(path);
    return _identities[key] ??= await _ask(path);
  }

  /// [path] 已解析出的结果；没解析过返回 null。
  ResolvedPathIdentity? identityOf(String path) =>
      _resolvable(path) ? _identities[platformPathKey(path)] : _unresolvable;

  Future<void> resolveAll(Iterable<String> paths) async {
    final Map<String, Map<String, String>> byDirectory =
        <String, Map<String, String>>{};
    for (final String path in paths) {
      if (!_resolvable(path)) continue;
      final String key = platformPathKey(path);
      if (_identities.containsKey(key)) continue;
      (byDirectory[p.dirname(key)] ??= <String, String>{})[key] = path;
    }
    final Iterator<Map<String, String>> groups = byDirectory.values.iterator;
    Future<void> worker() async {
      while (groups.moveNext()) {
        await _resolveSiblings(groups.current);
      }
    }

    await Future.wait(<Future<void>>[
      for (int i = 0; i < math.min(concurrency, byDirectory.length); i++)
        worker(),
    ]);
  }

  /// 再核一次用的新实例：只沿用不可能变成 [candidates] 的结果——末级名与候选都不同、自己
  /// 也不是改了名的链接。与候选有关的、之前没见过的，都重新问盘。
  RealPathResolver recheck(Iterable<String> candidates) {
    final Set<String> names = <String>{
      for (final String path in candidates) ...<String>{
        pathLeafName(path),
        if (identityOf(path)?.key case final String real) pathLeafName(real),
      },
    };
    final RealPathResolver next = RealPathResolver(
      concurrency: concurrency,
      resolveOne: _resolveOne,
    );
    for (final MapEntry<String, ResolvedPathIdentity> e
        in _identities.entries) {
      final String leaf = pathLeafName(e.key);
      final String? real = e.value.key;
      if (names.contains(leaf)) continue;
      if (real != null && pathLeafName(real) != leaf) continue;
      next._identities[e.key] = e.value;
    }
    return next;
  }

  static bool _resolvable(String path) {
    final String trimmed = path.trim();
    return trimmed.isNotEmpty && p.isAbsolute(trimmed);
  }

  /// [siblings]（[platformPathKey] → 原路径）同在一个目录下。
  Future<void> _resolveSiblings(Map<String, String> siblings) async {
    String normalized(String path) => p.normalize(p.absolute(path.trim()));
    Map<String, String> rest = siblings;
    if (siblings.length > 1) {
      final String directory = p.dirname(normalized(siblings.values.first));
      final ResolvedPathIdentity parent = await _ask(directory);
      if (parent.key case final String realDirectory) {
        final Set<String> plain = await _plainEntries(directory);
        rest = <String, String>{};
        for (final MapEntry<String, String> e in siblings.entries) {
          final String name = p.basename(e.key);
          if (plain.contains(name)) {
            _identities[e.key] = (
              kind: PathIdentityKind.resolved,
              key: platformPathKey(p.join(realDirectory, name)),
            );
          } else {
            rest[e.key] = e.value;
          }
        }
      } else {
        // 目录都够不着，里面各条的答案只能一样。
        final ResolvedPathIdentity first = await _ask(siblings.values.first);
        if (first.kind != PathIdentityKind.resolved) {
          for (final String key in siblings.keys) {
            _identities[key] = first;
          }
          return;
        }
      }
    }
    for (final MapEntry<String, String> e in rest.entries) {
      _identities[e.key] = await _ask(e.value);
    }
  }

  /// [directory] 里不是链接的各项的名字（[platformPathKey] 口径的大小写）；列不出就是空，
  /// 调用方逐条解析。
  Future<Set<String>> _plainEntries(String directory) async {
    try {
      return <String>{
        await for (final FileSystemEntity entity in Directory(
          directory,
        ).list(followLinks: false))
          if (entity is! Link) p.basename(platformPathKey(entity.path)),
      };
    } on FileSystemException {
      return const <String>{};
    }
  }

  Future<ResolvedPathIdentity> _ask(String path) async {
    final String root = p.rootPrefix(platformPathKey(path));
    if (_goneRoots.contains(root)) return _unresolvable;
    final ResolvedPathIdentity identity = await _resolveOne(path);
    if (identity.kind == PathIdentityKind.unresolvable &&
        await (_rootGone[root] ??= _isGone(root))) {
      _goneRoots.add(root);
    }
    return identity;
  }

  static Future<bool> _isGone(String root) async {
    try {
      return !await Directory(root).exists();
    } on FileSystemException {
      return true;
    }
  }
}

/// [path] 的末级名，按不区分大小写比较；盘符 / 共享根没有名字，是空串。
///
/// 解析不了真实位置的在库引用靠它判断「有没有可能就是要删的那份」：同一个文件经不同的
/// 映射盘 / 挂载点看到的末级名总是一样的。
String pathLeafName(String path) {
  final String normalized = p.normalize(path.trim());
  return p.dirname(normalized) == normalized
      ? ''
      : p.basename(normalized).toLowerCase();
}
