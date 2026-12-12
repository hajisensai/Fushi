/// 绝对路径 ↔ [StoredPath] 的**唯一**一份换算（第 3 批 D2-core，设计
/// `docs/specs/2026-12-01-batch3-single-migration.md` §3.1）。
///
/// v183 的 `d2/*` 段（用开库上下文的根表）与运行期的引擎根注册表（用宿主注册的根）共用
/// 这一个实现：迁移把旧库里的绝对路径改写成逻辑路径、运行期把新选中的文件写进库，两条路
/// 判「属于哪个根」的口径必须逐字节一致，否则同一个文件迁移前后得到两种形态。
///
/// 改写规则（设计 §3.1，对每个非空值）：
///
/// 1. 已是 `fushi-` 前缀 → 原样解析（重入）。
/// 2. URI 形态（`<scheme>://`）→ [UriPath] 原样。
/// 3. 规范化（分隔符统一、去 `.` / `..`、iOS 去 `/private` 前缀；Windows 形路径大小写不
///    敏感）后按**最长前缀**匹配根表与来源根（来源根比受管根长时来源根优先）。根有作用域
///    （[StorageRootTable.scopeOf]：只覆盖随它搬走的顶层项）时，作用域外的值不归它，接着
///    试更短的锚点。
///    同一处的别名写法（Android `/data/data/<pkg>` = `/data/user/0/<pkg>`）先按根表的
///    [StorageRootTable.pathAliases] 归一——它是宿主事实，迁移与运行期都认。
/// 4. 第 3 步没匹配上时才按 [LegacyRootHints] 认旧根：先找显式登记的旧根
///    （[LegacyRootHints.aliases]，最长前缀；与某个当前宿主根同一处的别名不算），再按 iOS
///    应用容器模式不论 UUID（升级本身就会换 UUID）。旧根不与当前根同轮排序：当前根与来源
///    永远先认。
/// 5. 仍不匹配 → [ExternalPath]（`fushi-ext:<规范形>`，`canonicalExternalPath`：只归一分隔符 /
///    `.` 段等不改变指向的写法，v187 起；同一个根外文件只有一种库内文本，按路径的等值查
///    只查一种写法，BUG-5878）。
///
/// 纯 Dart、不碰文件系统（只做字符串换算），app 与无头服务端共用。
library;

import 'package:fushi_failures/fushi_failures.dart' show ContractError;
import 'package:path/path.dart' as p;

import '../database/database_host_context.dart';
import 'storage_root_id.dart';
import 'stored_path.dart';

/// [StoredPathMapper.resolve] 解析不了：宿主上没有这个根，或来源行已不存在。
final class UnresolvableStoredPathException implements Exception {
  /// 见字段。
  const UnresolvableStoredPathException(this.path, this.reason);

  /// 解析不了的逻辑路径。
  final StoredPath path;

  /// 为什么。
  final String reason;

  @override
  String toString() =>
      'UnresolvableStoredPathException(${path.encode()}): '
      '$reason';
}

/// 一个可匹配的锚点：受管根、来源根或旧根别名。
final class _Anchor {
  _Anchor.root(StorageRootId this.root, this.canonical, this.scope)
    : sourceId = null;
  _Anchor.source(int this.sourceId, this.canonical) : root = null, scope = null;

  final StorageRootId? root;
  final int? sourceId;

  /// 规范形（`/` 分隔、无尾 `/`；Windows 形已转小写比较键见 [_Canon]）。
  final _Canon canonical;

  /// 根只覆盖的顶层项（小写，[StorageRootTable.scopeOf]）；null = 整个根。
  final Set<String>? scope;

  /// 根下相对路径 [rel] 是否归这个锚点：有作用域时首段（大小写不敏感）必须在作用域里，
  /// 根目录本身不归（它不随根搬）。
  bool covers(String rel) {
    final Set<String>? owned = scope;
    if (owned == null) return true;
    if (rel.isEmpty) return false;
    return owned.contains(rel.split('/').first.toLowerCase());
  }
}

/// 一个路径的规范形。
final class _Canon {
  _Canon(this.text, {required this.windows})
    : key = windows ? text.toLowerCase() : text;

  /// `/` 分隔、无尾 `/`、无 `.` / `..`、无重复 `/` 的文本（保留原大小写，rel 从这里切）。
  final String text;

  /// 比较键：Windows 形转小写。
  final String key;

  /// 是不是 Windows 形（盘符或 UNC）。
  final bool windows;
}

final RegExp _windowsDrive = RegExp(r'^[A-Za-z]:[\\/]');

/// 路径 [path] 是不是 Windows 形（盘符或 UNC），按它自己的写法判，不看本机平台。
bool _isWindowsShaped(String path) =>
    _windowsDrive.hasMatch(path) || path.startsWith(r'\\');

/// 别的设备上的路径 [path] 该用哪个 path 上下文：Windows 形（盘符或 UNC）用 [p.windows]，
/// 其余用 [p.posix]。按路径自己的形态判、不跟本机平台走——备份包里记的源设备根、旧库里
/// 的绝对路径可能来自任何平台。换算器拼接与判根、备份包按源设备根拼根表共用这一个判据。
p.Context foreignPathContext(String path) =>
    _isWindowsShaped(path) ? p.windows : p.posix;

/// 本机按文本切分 / 拼接库里的路径 [path] 用哪个 path 上下文：Windows 形（盘符或 UNC）
/// 一律 [p.windows]，其余跟本机平台（[p.context]）。
///
/// 与 [foreignPathContext] 的分工：那个给「肯定来自别的设备」的路径，非 Windows 形一律按
/// POSIX；这个给本机库里的路径——多数是本机写的（本机相对路径照本机规则切），但根外路径
/// 存规范形（`canonicalExternalPath`，Windows 形一律反斜杠）、也可能是别的平台经互联 /
/// 备份带来的，POSIX 宿主（fushi_server、Linux / macOS 桌面）用 [p.posix] 切
/// `D:\Show\BDMV\PLAYLIST\00001.mpls` 只得到一段，认不出任何结构。
p.Context pathContextFor(String path) =>
    _isWindowsShaped(path) ? p.windows : p.context;
final RegExp _iosContainer = RegExp(
  r'^/var/mobile/Containers/Data/Application/([0-9A-Fa-f-]+)(/.*)?$',
);

/// iOS 应用容器里的子目录 → 根（当前宿主不在 iOS 容器里、认不出「现在的容器」时的兜底
/// 映射；设计 §3.1 第 4 步）。
const List<(String, StorageRootId)> _iosContainerSubdirs =
    <(String, StorageRootId)>[
      ('Library/Application Support', StorageRootId.support),
      ('Library/Caches', StorageRootId.appCache),
      ('Documents', StorageRootId.documents),
      ('tmp', StorageRootId.temp),
    ];

/// 绝对路径 ↔ [StoredPath] 的换算（见库文档）。不可变；根或来源变了就换一个新实例。
final class StoredPathMapper {
  /// [roots]：受管根表；[sources]：`media_sources.id` → `root_path`（本地来源）；
  /// [legacyHints]：旧根提示（只有 v183 迁移需要，运行期为 [LegacyRootHints.none]）。
  StoredPathMapper({
    required StorageRootTable roots,
    Map<int, String> sources = const <int, String>{},
    LegacyRootHints legacyHints = LegacyRootHints.none,
  }) : _roots = roots,
       _sources = Map<int, String>.unmodifiable(sources),
       _legacyHints = legacyHints {
    // 第 3 步的锚点：只有**当前**的宿主根与来源根。旧根别名是第 4 步，单独一轮（见
    // [_legacyAnchors]），不与它们一起排序——比来源根更长的旧根别名不能抢在来源根前面。
    final List<_Anchor> anchors = <_Anchor>[
      for (final MapEntry<StorageRootId, String> e in roots.roots.entries)
        _Anchor.root(e.key, _canon(e.value), roots.scopeOf(e.key)),
      // 来源根是库里的数据（用户填的），不保证合规：调用方经 `databaseDefinedRootsFrom` 只交
      // 能规范化的绝对根；这里再跳过一次，坏的一条不能让整个换算器（与整次升级）失败。
      for (final MapEntry<int, String> e in _sources.entries)
        if (e.key > 0)
          if (_tryCanon(e.value) case final _Canon canon)
            _Anchor.source(e.key, canon),
    ];
    _anchors = List<_Anchor>.unmodifiable(anchors..sort(_byLongestPrefix));
    // 第 4 步的显式旧根。与某个当前宿主根同一处的别名不算旧根：那个位置现在就由那个根
    // 定义（含它的作用域），第 3 步没认的值（作用域外）再按别名认，会把留在原处的文件
    // 判进别的根（Android 台账里的旧 documents 根恰好是现在的落选书库根）。
    final Set<String> hostRootKeys = <String>{
      for (final _Anchor anchor in anchors)
        if (anchor.root != null) anchor.canonical.key,
    };
    final List<_Anchor> legacy = <_Anchor>[
      for (final LegacyRootAlias alias in legacyHints.aliases)
        if (_tryCanon(alias.path) case final _Canon canon)
          if (!hostRootKeys.contains(canon.key))
            _Anchor.root(alias.root, canon, roots.scopeOf(alias.root)),
    ];
    _legacyAnchors = List<_Anchor>.unmodifiable(legacy..sort(_byLongestPrefix));
    _currentIosContainer = _findCurrentIosContainer(roots);
  }

  /// 最长前缀优先；等长时受管根先于来源根，受管根按 [StorageRootId] 声明序、来源按 id——
  /// 全序，不依赖 `List.sort` 是否稳定（Dart 不保证）。
  static int _byLongestPrefix(_Anchor a, _Anchor b) {
    final int byLength = b.canonical.key.length.compareTo(
      a.canonical.key.length,
    );
    if (byLength != 0) return byLength;
    final int byKind = (a.root == null ? 1 : 0).compareTo(
      b.root == null ? 1 : 0,
    );
    if (byKind != 0) return byKind;
    final int byRoot = (a.root?.index ?? 0).compareTo(b.root?.index ?? 0);
    if (byRoot != 0) return byRoot;
    // 同一文件夹可以登记成多条来源（video / book 各一条）：取 id 小的那条。
    return (a.sourceId ?? 0).compareTo(b.sourceId ?? 0);
  }

  final StorageRootTable _roots;
  final Map<int, String> _sources;
  final LegacyRootHints _legacyHints;

  /// 第 3 步：当前宿主根与来源根（[_byLongestPrefix] 序）。
  late final List<_Anchor> _anchors;

  /// 第 4 步：显式登记的旧根（[LegacyRootHints.aliases]，[_byLongestPrefix] 序）。
  late final List<_Anchor> _legacyAnchors;
  late final String? _currentIosContainer;

  /// 受管根表。
  StorageRootTable get roots => _roots;

  /// 来源根（`media_sources.id` → `root_path`）。
  Map<int, String> get sources => _sources;

  /// 把一个持久化值 [value]（旧库里的绝对路径、URI，或已是逻辑路径的文本）换算成
  /// [StoredPath]。[value] 不得为空（空串在库里表示「没有」，由调用方先判）。
  StoredPath classify(String value) {
    if (value.isEmpty) {
      throw ContractError.value(value, 'value', 'must not be empty');
    }
    if (StoredPath.isFushiForm(value)) return StoredPath.parse(value);
    if (StoredPath.looksLikeUri(value)) return UriPath(value);
    final _Canon? canon = _tryCanon(value);
    if (canon == null) return ExternalPath(value);
    // 第 3 步：当前根表与来源，最长前缀。
    final StoredPath? direct = _matchAnchors(_anchors, canon);
    if (direct != null) return direct;
    // 第 4 步（第 3 步没认上才走）：显式登记的旧根，再按 iOS 容器模式认旧容器。
    final StoredPath? aliased = _matchAnchors(_legacyAnchors, canon);
    if (aliased != null) return aliased;
    final StoredPath? legacy = _matchIosContainer(canon);
    if (legacy != null) return legacy;
    return ExternalPath(value);
  }

  /// [path] 在本宿主上的绝对路径（[UriPath] 原样返回 URI 文本）。宿主上没有该根、或来源
  /// 已不在时抛 [UnresolvableStoredPathException]。
  String resolve(StoredPath path) => switch (path) {
    RootedPath(:final StorageRootId root, :final String rel) => _join(
      _roots.pathOf(root) ??
          (throw UnresolvableStoredPathException(
            path,
            'root ${root.name} is not registered on this host',
          )),
      rel,
    ),
    SourcePath(:final int sourceId, :final String rel) => _join(
      _sources[sourceId] ??
          (throw UnresolvableStoredPathException(
            path,
            'media source $sourceId is not registered on this host',
          )),
      rel,
    ),
    ExternalPath(:final String absolute) => absolute,
    UriPath(:final String uri) => uri,
  };

  /// 同 [resolve]，解析不了时返回 null。
  String? tryResolve(StoredPath path) {
    try {
      return resolve(path);
    } on UnresolvableStoredPathException {
      return null;
    }
  }

  /// 根 [base] 拼上逻辑相对路径 [rel]，沿用根自己的分隔符写法：反斜杠根（`C:\x`）按
  /// [p.windows] 拼；正斜杠写的 Windows 根（`D:/x`）与 POSIX 根一律用 `/` 拼。
  /// 不能对正斜杠 Windows 根套 [p.windows]——会拼出 `D:/x\rel` 这种分隔符混写，
  /// `resolve(classify(x)) != x`，下游在 POSIX 宿主上按 `/` 切目录就切错。
  static String _join(String base, String rel) {
    if (rel.isEmpty) return base;
    if (_isWindowsShaped(base) && base.contains(r'\')) {
      return p.windows.joinAll(<String>[base, ...rel.split('/')]);
    }
    return base.endsWith('/') ? '$base$rel' : '$base/$rel';
  }

  StoredPath? _matchAnchors(List<_Anchor> anchors, _Canon canon) {
    for (final _Anchor anchor in anchors) {
      if (anchor.canonical.windows != canon.windows) continue;
      final String rootKey = anchor.canonical.key;
      final String prefix = rootKey.endsWith('/') ? rootKey : '$rootKey/';
      final String rel;
      if (canon.key == rootKey) {
        rel = '';
      } else if (canon.key.startsWith(prefix)) {
        rel = canon.text.substring(prefix.length);
      } else {
        continue;
      }
      // 作用域外（不随这个根搬的顶层项）：交给更短的锚点，都不归就落外部路径。
      if (!anchor.covers(rel)) continue;
      // rel 不合规（例如 POSIX 文件名里有反斜杠）：表达不了，留给外部路径。构造前判，
      // 构造器的违规是调用方的编程错误（ContractError），不拿它当校验。
      if (!StoredPath.isValidRel(rel)) return null;
      final int? sourceId = anchor.sourceId;
      return sourceId != null
          ? SourcePath(sourceId, rel)
          : RootedPath(anchor.root!, rel);
    }
    return null;
  }

  StoredPath? _matchIosContainer(_Canon canon) {
    if (!_legacyHints.matchIosContainers || canon.windows) return null;
    final RegExpMatch? m = _iosContainer.firstMatch(canon.text);
    if (m == null) return null;
    final String tail = m.group(2) ?? '';
    final String? current = _currentIosContainer;
    if (current != null) {
      if (m.group(1) == current) return null; // 同一个容器：直接匹配已失败。
      final _Canon moved = _Canon(
        '/var/mobile/Containers/Data/Application/$current$tail',
        windows: false,
      );
      return _matchAnchors(_anchors, moved);
    }
    // 宿主不在 iOS 容器里（例如在别的平台上展开 iOS 设备的备份）：按容器子目录兜底。
    final String inContainer = tail.isEmpty ? '' : tail.substring(1);
    for (final (String subdir, StorageRootId root) in _iosContainerSubdirs) {
      if (inContainer == subdir || inContainer.startsWith('$subdir/')) {
        final String rel = inContainer == subdir
            ? ''
            : inContainer.substring(subdir.length + 1);
        return StoredPath.isValidRel(rel) ? RootedPath(root, rel) : null;
      }
    }
    return null;
  }

  /// 「现在的容器」只从**宿主根表**认：旧根别名（[LegacyRootHints.aliases]，沙盒重定位台账
  /// 里的旧根）可能就落在旧容器里，混进来按长度排序后会把旧容器认成当前容器，把所有旧容器
  /// 路径映射回旧容器。来源根是用户数据，同样不算。
  String? _findCurrentIosContainer(StorageRootTable roots) {
    if (!_legacyHints.matchIosContainers) return null;
    final List<String> hostRoots = <String>[
      for (final String path in roots.roots.values)
        if (_tryCanon(path) case final _Canon canon) canon.text,
    ]..sort((String a, String b) => b.length.compareTo(a.length));
    for (final String root in hostRoots) {
      final RegExpMatch? m = _iosContainer.firstMatch(root);
      if (m != null) return m.group(1);
    }
    return null;
  }

  _Canon _canon(String path) =>
      _tryCanon(path) ??
      (throw ContractError.value(path, 'path', 'not an absolute path'));

  /// 规范形；不是绝对路径（相对路径、裸文件名）时 null。
  _Canon? _tryCanon(String raw) {
    if (_isWindowsShaped(raw)) {
      String text = p.windows.normalize(raw).replaceAll(r'\', '/');
      while (text.length > 3 && text.endsWith('/')) {
        text = text.substring(0, text.length - 1);
      }
      return _Canon(text, windows: true);
    }
    if (!raw.startsWith('/')) return null;
    String text = p.posix.normalize(raw);
    // iOS：`/private/var/...` 与 `/var/...` 是同一处（`/var` 是指向 `/private/var` 的链接）。
    if (text.startsWith('/private/var/'))
      text = text.substring('/private'.length);
    for (final PathPrefixAlias alias in _roots.pathAliases) {
      final String from = alias.alias;
      if (text == from || text.startsWith('$from/')) {
        text = '${alias.canonical}${text.substring(from.length)}';
        break;
      }
    }
    return _Canon(text, windows: false);
  }
}
