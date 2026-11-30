import 'dart:io';

/// `pubspec.lock` 的结构化读取：测试里凡是要看「某个包解析成了什么」，一律走这里，
/// 不再各写一份正则。纯解析工具，与设计系统无关。
///
/// 为什么要单一实现：lock 里的包块随来源不同长得不一样——hosted 包的
/// `description:` 下有 `name:` / `sha256:` / `url:`，git 包有 `url:` / `ref:` /
/// `resolved-ref:`，path 包（包括 `fushi/tool/patched_pub.dart` 建的补丁副本，
/// `.dart_tool/fushi_patched/<包>`）只有 `path:` / `relative:`。早先各测试拿
/// `name: <包>\n` 当包块锚点，补丁包一改成 path 依赖就全部找不到块。这里按顶层
/// `  <包名>:` 切块，来源字段按块内实际出现的键取，三种来源一视同仁。
/// `pubspec_lock_parsing_guard_test.dart` 禁止测试绕开本文件直接读 lock 文本。
class LockedPackage {
  const LockedPackage({
    required this.name,
    required this.dependency,
    required this.source,
    required this.version,
    required this.description,
  });

  /// 顶层块的键，即包名。
  final String name;

  /// `dependency:`，如 `direct main`、`transitive`、`direct overridden`。
  final String? dependency;

  /// `source:`：`hosted` / `git` / `path` / `sdk`。
  final String? source;

  /// `version:`（去掉引号）。
  final String? version;

  /// `description:` 下的键值（去掉引号）；sdk 包那种单行 `description: "flutter"`
  /// 存在键 `''` 下。
  final Map<String, String> description;

  /// hosted 包的归档 sha256；path / git 包没有。
  String? get sha256 => description['sha256'];

  /// hosted 包的源站 / git 包的仓库地址。
  String? get url => description['url'];

  /// path 包的路径（lock 里原样，相对时以 lock 所在目录为基准）。
  String? get path => description['path'];

  /// git 包锁定的提交。
  String? get resolvedRef => description['resolved-ref'];

  bool get isHosted => source == 'hosted';
  bool get isGit => source == 'git';
  bool get isPath => source == 'path';
  bool get isSdk => source == 'sdk';

  @override
  String toString() =>
      'LockedPackage($name, source: $source, version: $version, '
      'description: $description)';
}

/// 一份解析好的 `pubspec.lock`。
class PubspecLock {
  PubspecLock._(this.packages);

  /// 解析 lock 文本。只认 `packages:` 段里两格缩进的顶层包块。
  factory PubspecLock.parse(String text) {
    final List<String> lines = text.replaceAll('\r\n', '\n').split('\n');
    final Map<String, LockedPackage> out = <String, LockedPackage>{};
    final RegExp header = RegExp(r'^  ([A-Za-z0-9_]+):\s*$');
    final RegExp field = RegExp(r'^    ([A-Za-z0-9_-]+):\s*(.*?)\s*$');
    final RegExp nested = RegExp(r'^      ([A-Za-z0-9_-]+):\s*(.*?)\s*$');
    bool inPackages = false;
    String? name;
    Map<String, String> fields = <String, String>{};
    Map<String, String> description = <String, String>{};

    void flush() {
      final String? n = name;
      if (n == null) return;
      out[n] = LockedPackage(
        name: n,
        dependency: fields['dependency'],
        source: fields['source'],
        version: fields['version'],
        description: Map<String, String>.unmodifiable(description),
      );
      name = null;
      fields = <String, String>{};
      description = <String, String>{};
    }

    for (final String line in lines) {
      if (line.trim().isEmpty || line.trimLeft().startsWith('#')) continue;
      if (!line.startsWith(' ')) {
        // 顶层键（packages: / sdks:）：切换段落。
        flush();
        inPackages = line.trimRight() == 'packages:';
        continue;
      }
      if (!inPackages) continue;
      final RegExpMatch? h = header.firstMatch(line);
      if (h != null) {
        flush();
        name = h.group(1);
        continue;
      }
      if (name == null) continue;
      final RegExpMatch? d = nested.firstMatch(line);
      if (d != null) {
        description[d.group(1)!] = _unquote(d.group(2)!);
        continue;
      }
      final RegExpMatch? f = field.firstMatch(line);
      if (f != null) {
        final String key = f.group(1)!;
        final String value = _unquote(f.group(2)!);
        if (key == 'description') {
          if (value.isNotEmpty) description[''] = value;
        } else {
          fields[key] = value;
        }
      }
    }
    flush();
    return PubspecLock._(Map<String, LockedPackage>.unmodifiable(out));
  }

  /// 读 [file] 并解析。
  factory PubspecLock.readFile(File file) =>
      PubspecLock.parse(file.readAsStringSync());

  /// 仓库根的 `pubspec.lock`（workspace 唯一的那份）。[repoRoot] 缺省时从当前目录
  /// 往上找：测试的 cwd 恒为 `fushi/`，根在它的父目录。
  factory PubspecLock.ofRepo([String? repoRoot]) {
    final String root = repoRoot ?? findRepoRoot().path;
    return PubspecLock.readFile(File('$root/pubspec.lock'));
  }

  /// 包名 → 包块。
  final Map<String, LockedPackage> packages;

  bool contains(String name) => packages.containsKey(name);

  /// [name] 的包块；不在 lock 里时抛 [StateError]（说清是哪个包）。
  LockedPackage operator [](String name) {
    final LockedPackage? p = packages[name];
    if (p == null) throw StateError('pubspec.lock 里没有 $name');
    return p;
  }

  /// [name] 解析到的版本；包不在或没有 version 行时抛 [StateError]。
  String versionOf(String name) {
    final String? v = this[name].version;
    if (v == null) throw StateError('pubspec.lock 里 $name 没有 version 行');
    return v;
  }
}

/// 含根 `pubspec.lock` 与 `fushi/` 应用目录的仓库根。
Directory findRepoRoot() {
  Directory d = Directory.current.absolute;
  for (int i = 0; i < 6; i++) {
    if (File('${d.path}/pubspec.lock').existsSync() &&
        Directory('${d.path}/fushi').existsSync()) {
      return d;
    }
    final Directory parent = d.parent;
    if (parent.path == d.path) break;
    d = parent;
  }
  throw StateError('从 ${Directory.current.path} 往上找不到仓库根的 pubspec.lock');
}

String _unquote(String v) {
  if (v.length >= 2 &&
      ((v.startsWith('"') && v.endsWith('"')) ||
          (v.startsWith("'") && v.endsWith("'")))) {
    return v.substring(1, v.length - 1);
  }
  return v;
}
