// Which bash / sh to start: split out of pre_push_ci_gates.dart so a test that
// only needs a shell does not import that ledger (and its scan scope), and so
// standalone packages (such as packages/fushi_lints) can import it with only
// dart:io.
import 'dart:convert';
import 'dart:io';

/// Standard skip reason when a test requires Git Bash on Windows and none is
/// installed.
const String kGitBashUnavailableReason =
    'Git Bash (Git for Windows bash.exe) not found on Windows; refusing to '
    'fall back to bare bash (WSL System32\\bash.exe)';

/// Git Bash on Windows (never System32's WSL `bash.exe`), `'bash'` elsewhere.
///
/// Throws [StateError] on Windows when no Git for Windows `bash.exe` can be
/// found rather than silently falling back to a bare `'bash'` (which Windows
/// resolves to `System32\bash.exe` / WSL). Tests that should skip cleanly when
/// Git Bash is absent should call [findGitBash] or [resolveGitBashOrSkip].
String resolveBash({
  bool? isWindows,
  Map<String, String>? environment,
  bool Function(String path)? fileExists,
  String? Function()? gitExecPath,
  List<String> Function()? whereGit,
}) => _requireGitShell(
  'bash',
  isWindows: isWindows,
  environment: environment,
  fileExists: fileExists,
  gitExecPath: gitExecPath,
  whereGit: whereGit,
);

/// Git hooks use sh semantics. Git for Windows can put only cmd/git.exe
/// on PATH, leaving the sibling bin/sh.exe invisible to direct launches.
final String shExecutable = _requireGitShell('sh');

/// Resolves Git Bash on Windows, or `'bash'` on POSIX hosts.
///
/// Returns `null` on Windows when no Git for Windows `bash.exe` can be found,
/// avoiding WSL (`System32\bash.exe`, `SysWOW64\bash.exe`, `Sysnative\bash.exe`,
/// `WindowsApps\bash.exe`) and standalone MSYS2 / Cygwin shells on PATH.
String? findGitBash({
  bool? isWindows,
  Map<String, String>? environment,
  bool Function(String path)? fileExists,
  String? Function()? gitExecPath,
  List<String> Function()? whereGit,
}) => findGitShell(
  'bash',
  isWindows: isWindows,
  environment: environment,
  fileExists: fileExists,
  gitExecPath: gitExecPath,
  whereGit: whereGit,
);

/// Resolves Git Bash (or `'bash'` on POSIX), invoking [onMissing] with
/// [kGitBashUnavailableReason] and returning `null` if unavailable.
///
/// Tests pass `markTestSkipped` as [onMissing] so missing Git Bash on a Windows
/// node skips with a clear reason instead of launching WSL `bash.exe`.
String? resolveGitBashOrSkip(
  void Function(String reason) onMissing, {
  bool? isWindows,
  Map<String, String>? environment,
  bool Function(String path)? fileExists,
  String? Function()? gitExecPath,
  List<String> Function()? whereGit,
}) {
  final String? bash = findGitBash(
    isWindows: isWindows,
    environment: environment,
    fileExists: fileExists,
    gitExecPath: gitExecPath,
    whereGit: whereGit,
  );
  if (bash == null) {
    onMissing(kGitBashUnavailableReason);
    return null;
  }
  return bash;
}

/// Resolves a Git for Windows shell (`bash` or `sh`) on Windows, or returns
/// [name] on POSIX hosts. Returns `null` on Windows when no Git for Windows
/// `<name>.exe` exists.
String? findGitShell(
  String name, {
  bool? isWindows,
  Map<String, String>? environment,
  bool Function(String path)? fileExists,
  String? Function()? gitExecPath,
  List<String> Function()? whereGit,
}) {
  final bool win = isWindows ?? Platform.isWindows;
  if (!win) return name;

  final bool simulated =
      isWindows != null || environment != null || fileExists != null;
  final Map<String, String> env = environment ?? Platform.environment;
  final bool Function(String path) exists = fileExists ?? _defaultFileExists;
  final String? Function() execPathProbe =
      gitExecPath ?? (simulated ? _noGitExecPath : _defaultGitExecPath);
  final List<String> Function() whereGitProbe =
      whereGit ?? (simulated ? _noWhereGit : _defaultWhereGit);

  // 1. `git --exec-path` -> `<Git>\mingw64\libexec\git-core` (works even when
  //    `where git` resolves to a Scoop / Chocolatey shim).
  final String? execPath = execPathProbe();
  if (execPath != null && execPath.trim().isNotEmpty) {
    final String? found = _shellFromGitPath(
      execPath,
      name,
      env,
      exists,
      isDirectory: true,
    );
    if (found != null) return found;
  }

  // 2. `where git` and `git.exe` entries on PATH -> walk up to `<Git>`.
  final List<String> pathEntries = _splitWindowsPath(env);
  final List<String> gitCandidates = <String>[
    ...whereGitProbe(),
    for (final String entry in pathEntries)
      if (exists(_winJoin(entry, 'git.exe'))) _winJoin(entry, 'git.exe'),
  ];
  for (final String gitPath in gitCandidates) {
    final String? found = _shellFromGitPath(
      gitPath,
      name,
      env,
      exists,
      isDirectory: false,
    );
    if (found != null) return found;
  }

  // 3. Git for Windows shell directories directly on PATH (skipping WSL
  //    System32 / SysWOW64 / Sysnative / WindowsApps and standalone MSYS2 /
  //    Cygwin directories).
  for (final String entry in pathEntries) {
    final String? gitRoot = _gitRootOfPathEntry(entry, exists);
    if (gitRoot == null) continue;
    final String? found = _shellUnderGitRoot(gitRoot, name, env, exists);
    if (found != null) return found;
  }

  // 4. Standard Git for Windows install directories (same set as
  //    tool/git_bash.ps1).
  final List<String> standardRoots = <String>[
    for (final String key in const <String>[
      'ProgramFiles',
      'ProgramFiles(x86)',
      'ProgramW6432',
    ])
      if (_envIgnoreCase(env, key) case final String base
          when base.trim().isNotEmpty)
        _winJoin(base, 'Git'),
    if (_envIgnoreCase(env, 'LOCALAPPDATA') case final String local
        when local.trim().isNotEmpty)
      _winJoin(local, r'Programs\Git'),
  ];
  for (final String root in standardRoots) {
    final String? found = _shellUnderGitRoot(root, name, env, exists);
    if (found != null) return found;
  }

  return null;
}

String _requireGitShell(
  String name, {
  bool? isWindows,
  Map<String, String>? environment,
  bool Function(String path)? fileExists,
  String? Function()? gitExecPath,
  List<String> Function()? whereGit,
}) {
  final String? resolved = findGitShell(
    name,
    isWindows: isWindows,
    environment: environment,
    fileExists: fileExists,
    gitExecPath: gitExecPath,
    whereGit: whereGit,
  );
  if (resolved != null) return resolved;
  throw StateError(
    'Git for Windows $name.exe not found on Windows; refusing to fall back to '
    'bare "$name" (which launches WSL System32\\bash.exe). Install Git for '
    'Windows or skip tests via findGitBash().',
  );
}

bool _defaultFileExists(String path) => File(path).existsSync();

String? _noGitExecPath() => null;

List<String> _noWhereGit() => const <String>[];

String? _defaultGitExecPath() {
  try {
    final ProcessResult r = Process.runSync(
      'git',
      const <String>['--exec-path'],
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
    if (r.exitCode != 0) return null;
    final String out = '${r.stdout}'.trim();
    return out.isEmpty ? null : out;
  } on ProcessException {
    return null;
  }
}

List<String> _defaultWhereGit() {
  try {
    final ProcessResult r = Process.runSync('where', const <String>['git']);
    if (r.exitCode != 0) return const <String>[];
    return <String>[
      for (final String line in '${r.stdout}'.split(RegExp(r'\r?\n')))
        if (line.trim().isNotEmpty) line.trim(),
    ];
  } on ProcessException {
    return const <String>[];
  }
}

String? _envIgnoreCase(Map<String, String> env, String key) {
  final String? direct = env[key];
  if (direct != null) return direct;
  final String target = key.toLowerCase();
  for (final MapEntry<String, String> e in env.entries) {
    if (e.key.toLowerCase() == target) return e.value;
  }
  return null;
}

List<String> _splitWindowsPath(Map<String, String> env) {
  final String? raw = _envIgnoreCase(env, 'PATH');
  if (raw == null || raw.isEmpty) return const <String>[];
  final List<String> out = <String>[];
  for (final String part in raw.split(';')) {
    final String norm = _winNorm(part);
    if (norm.isNotEmpty) out.add(norm);
  }
  return out;
}

String _winNorm(String raw) {
  String s = raw.trim();
  if (s.length >= 2 && s.startsWith('"') && s.endsWith('"')) {
    s = s.substring(1, s.length - 1).trim();
  }
  if (s.isEmpty) return '';
  s = s.replaceAll('/', r'\');
  final bool unc = s.startsWith(r'\\');
  final String body = unc ? s.substring(2) : s;
  final String collapsed = body.replaceAll(RegExp(r'\\+'), r'\');
  s = unc ? r'\\' + collapsed : collapsed;
  while (s.length > 1 && s.endsWith(r'\')) {
    if (s.length == 3 && s[1] == ':') break;
    s = s.substring(0, s.length - 1);
  }
  return s;
}

bool _isDriveRoot(String s) =>
    s == r'\' || (s.length == 3 && s[1] == ':' && s[2] == r'\');

String _winJoin(String base, String rel) {
  final String b = _winNorm(base);
  final String r = _winNorm(rel).replaceFirst(RegExp(r'^\\+'), '');
  if (b.isEmpty) return r;
  if (r.isEmpty) return b;
  return b.endsWith(r'\') ? '$b$r' : '$b\\$r';
}

String? _winParent(String raw) {
  final String s = _winNorm(raw);
  if (s.isEmpty || _isDriveRoot(s)) return null;
  if (s.length == 2 && s[1] == ':') return null;
  if (s == r'\\') return null;
  final int sep = s.lastIndexOf(r'\');
  if (sep <= 0) return null;
  if (sep == 2 && s[1] == ':') return s.substring(0, 3);
  if (s.startsWith(r'\\') && sep <= 1) return null;
  return s.substring(0, sep);
}

bool _isWslOrSystemShell(String candidate, Map<String, String> env) {
  final String lower = _winNorm(candidate).replaceAll(r'\', '/').toLowerCase();
  if (lower.contains('/windowsapps/')) return true;
  if (RegExp(
    r'(?:^|/)windows/(?:system32|syswow64|sysnative)/',
  ).hasMatch(lower)) {
    return true;
  }
  for (final String key in const <String>['SystemRoot', 'WINDIR']) {
    final String? root = _envIgnoreCase(env, key);
    if (root == null || root.trim().isEmpty) continue;
    final String sys = _winNorm(root).replaceAll(r'\', '/').toLowerCase();
    for (final String sub in const <String>[
      'system32',
      'syswow64',
      'sysnative',
    ]) {
      if (lower.startsWith('$sys/$sub/')) return true;
    }
  }
  return false;
}

bool _isNonGitMsysOrCygwin(
  String candidate,
  bool Function(String path) exists,
) {
  final String norm = _winNorm(candidate);
  final List<String> segments = norm
      .replaceAll(r'\', '/')
      .toLowerCase()
      .split('/');
  final bool looksForeign = segments.any(
    (String seg) =>
        seg == 'msys64' ||
        seg == 'msys32' ||
        seg == 'msys2' ||
        seg == 'cygwin' ||
        seg == 'cygwin64' ||
        seg == 'cygwin32',
  );
  if (!looksForeign) return false;
  // A Git for Windows installation carries `git-bash.exe` at its root; a
  // standalone MSYS2 / Cygwin tree does not.
  String? dir = _winParent(norm);
  for (int i = 0; i < 3 && dir != null; i++) {
    if (exists(_winJoin(dir, 'git-bash.exe'))) return false;
    dir = _winParent(dir);
  }
  return true;
}

String? _acceptCandidate(
  String candidate,
  Map<String, String> env,
  bool Function(String path) exists,
) {
  final String norm = _winNorm(candidate);
  if (norm.isEmpty) return null;
  if (_isWslOrSystemShell(norm, env)) return null;
  if (_isNonGitMsysOrCygwin(norm, exists)) return null;
  return exists(norm) ? norm : null;
}

/// Checks `<root>\bin\<name>.exe` first (the official Git for Windows launcher),
/// then `<root>\usr\bin\<name>.exe`.
String? _shellUnderGitRoot(
  String root,
  String name,
  Map<String, String> env,
  bool Function(String path) exists,
) {
  for (final String rel in <String>['bin\\$name.exe', 'usr\\bin\\$name.exe']) {
    final String? found = _acceptCandidate(_winJoin(root, rel), env, exists);
    if (found != null) return found;
  }
  return null;
}

String? _shellFromGitPath(
  String path,
  String name,
  Map<String, String> env,
  bool Function(String path) exists, {
  required bool isDirectory,
}) {
  final String norm = _winNorm(path);
  if (norm.isEmpty) return null;
  String? dir = isDirectory ? norm : _winParent(norm);
  for (int i = 0; i < 5 && dir != null; i++) {
    if (_isDriveRoot(dir)) break;
    final String? found = _shellUnderGitRoot(dir, name, env, exists);
    if (found != null) return found;
    dir = _winParent(dir);
  }
  return null;
}

String? _gitRootOfPathEntry(String entry, bool Function(String path) exists) {
  final String norm = _winNorm(entry);
  if (norm.isEmpty) return null;
  final List<String> segments = norm
      .replaceAll(r'\', '/')
      .toLowerCase()
      .split('/')
      .where((String s) => s.isNotEmpty)
      .toList();
  final int len = segments.length;
  if (len < 2 || segments[len - 1] != 'bin') return null;
  final String? gitRoot = (len >= 3 && segments[len - 2] == 'usr')
      ? _winParent(_winParent(norm)!)
      : _winParent(norm);
  if (gitRoot == null || _isDriveRoot(gitRoot)) return null;
  final String rootName = gitRoot
      .replaceAll(r'\', '/')
      .split('/')
      .last
      .toLowerCase();
  if (rootName == 'git' ||
      rootName == 'portablegit' ||
      rootName.startsWith('git-') ||
      rootName.endsWith('-git')) {
    return gitRoot;
  }
  for (final String marker in const <String>[
    r'cmd\git.exe',
    'git-bash.exe',
    r'mingw64\bin\git.exe',
    r'mingw32\bin\git.exe',
    r'clangarm64\bin\git.exe',
  ]) {
    if (exists(_winJoin(gitRoot, marker))) return gitRoot;
  }
  return null;
}
