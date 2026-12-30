// The local consent boundary shared by the hook, the job client and the
// daemon. A command, a filename in a checkout or a reply from a worker
// never grants permission. Only a recorded decision for the same Git
// repository and the same cloud destinations does.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' show sha1, sha256;
import 'package:path/path.dart' as p;

import '../sched/sched_remote_cloud.dart' show CloudPool, schedCloudPools;
import 'heavy_commands.dart' show heavyProjectId;

String _digest(Object value) =>
    sha256.convert(utf8.encode(jsonEncode(value))).toString();
String _key(String path) =>
    Platform.isWindows ? p.normalize(path).toLowerCase() : p.normalize(path);
final RegExp _id = RegExp(r'^[a-f0-9]{32}$');
final RegExp _code = RegExp(r'^[a-f0-9]{12}$');
final RegExp _safe = RegExp(r'[^\p{L}\p{N}_.-]', unicode: true);

/// A bounded label, for display as quoted data only, never a command.
String heavyProjectLabel(String text) {
  final String safe = text.replaceAll(_safe, '_');
  return safe.isEmpty ? 'project' : String.fromCharCodes(safe.runes.take(48));
}

bool _plainFile(String path) =>
    FileSystemEntity.typeSync(path, followLinks: false) ==
    FileSystemEntityType.file;

String _small(String file, {int limit = 1024 * 1024}) {
  if (!_plainFile(file) || File(file).lengthSync() > limit) {
    throw const FormatException('unexpected file');
  }
  return File(file).readAsStringSync();
}

/// A project without a commit cannot be snapshotted. Resolve only simple
/// branch refs and a detached HEAD, without invoking Git from the hook.
bool _hasCommit(String own, String common) {
  final RegExp oid = RegExp(r'^[a-f0-9]{40}(?:[a-f0-9]{24})?$');
  final String head = _small(p.join(own, 'HEAD'), limit: 8192).trim();
  if (oid.hasMatch(head)) return true;
  if (!head.startsWith('ref: refs/heads/')) return false;
  final String ref = head.substring(5);
  if (ref.contains(RegExp(r'[:\\\x00-\x1f]')) ||
      ref
          .split('/')
          .any((String part) => part.isEmpty || part == '.' || part == '..')) {
    return false;
  }
  final String file = p.join(common, ref);
  if (_plainFile(file)) return oid.hasMatch(_small(file, limit: 128).trim());
  final String packed = p.join(common, 'packed-refs');
  return _plainFile(packed) &&
      const LineSplitter()
          .convert(_small(packed, limit: 8 * 1024 * 1024))
          .any(
            (String line) =>
                line.endsWith(' $ref') && oid.hasMatch(line.split(' ').first),
          );
}

/// Read the common Git directory without running programs in an untrusted
/// checkout. A borrowed .git pointer is not a linked worktree: verify the
/// backlink as well as the location of the per-worktree admin directory.
({String common, String own}) heavyProjectGit(String root) {
  final String real = Directory(root).resolveSymbolicLinksSync();
  final String dot = p.join(real, '.git');
  final FileSystemEntityType type = FileSystemEntity.typeSync(
    dot,
    followLinks: false,
  );
  final String own;
  final String common;
  if (type == FileSystemEntityType.directory) {
    own = Directory(dot).resolveSymbolicLinksSync();
    common = own;
    if (_key(own) != _key(dot)) {
      throw const FormatException('linked Git directory');
    }
  } else if (type == FileSystemEntityType.file) {
    final String ref = _small(dot, limit: 8192).trim();
    if (!ref.startsWith('gitdir:')) {
      throw const FormatException('not a Git worktree');
    }
    String local(String path) {
      if (path.isEmpty ||
          path.replaceAll(r'\', '/').startsWith('//') ||
          path.contains(RegExp(r'[\x00-\x1f]'))) {
        throw const FormatException('not a local Git path');
      }
      return path;
    }

    own = Directory(
      p.join(real, local(ref.substring(7).trim())),
    ).resolveSymbolicLinksSync();
    final String shared = _small(p.join(own, 'commondir'), limit: 8192).trim();
    common = Directory(p.join(own, local(shared))).resolveSymbolicLinksSync();
    final String back = _small(p.join(own, 'gitdir'), limit: 8192).trim();
    if (_key(p.dirname(own)) != _key(p.join(common, 'worktrees')) ||
        _key(File(p.join(own, local(back))).resolveSymbolicLinksSync()) !=
            _key(dot)) {
      throw const FormatException('unverified worktree');
    }
  } else {
    throw const FormatException('no Git checkout');
  }
  if (!_hasCommit(own, common) ||
      FileSystemEntity.typeSync(
            p.join(common, 'objects'),
            followLinks: false,
          ) !=
          FileSystemEntityType.directory ||
      !_plainFile(p.join(common, 'config'))) {
    throw const FormatException('incomplete Git repository');
  }
  return (common: common, own: own);
}

/// Linked worktrees share the decision. A different clone, a nested
/// checkout or a changed origin must never silently inherit one.
class HeavyProject {
  const HeavyProject._(this.id, this.name, this.common);
  final String id;
  final String name;
  final String common;
  static HeavyProject? at(String root) {
    try {
      final String common = heavyProjectGit(root).common;
      final String text = _small(p.join(common, 'config'));
      final List<String> origins = <String>[];
      bool remote = false;
      for (final String line in const LineSplitter().convert(text)) {
        final String s = line.trim();
        if (s.startsWith('[')) {
          remote = RegExp(
            r'^\[remote\s+"origin"\]',
            caseSensitive: false,
          ).hasMatch(s);
        } else if (remote &&
            RegExp(r'^url\s*=', caseSensitive: false).hasMatch(s)) {
          origins.add(s);
        }
      }
      final String id = _digest(<Object>[
        _key(common),
        origins,
      ]).substring(0, 32);
      final String label = p.basename(common) == '.git'
          ? p.basename(p.dirname(common))
          : p.basename(common);
      return HeavyProject._(id, heavyProjectLabel(label), common);
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }
}

class HeavyProjectCloud {
  const HeavyProjectCloud._(this.key, this.providers, this.nodes);
  final String key;
  final String providers;
  final Map<String, String> nodes;

  static final RegExp _github = RegExp(
    r'^(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)[a-zA-Z0-9-]+/[a-zA-Z0-9_.-]+/*$',
    caseSensitive: false,
  );

  /// Claude Code can mount the selected repository behind a loopback
  /// proxy. A matching leaf name alone never establishes its identity.
  /// Only session.mjs has the explicit GitHub setting and the mounted URL.
  static bool _mailbox(CloudPool c, String workersConfig) {
    if (_github.hasMatch(c.box.trim())) return true;
    if (c.desk == null || c.provider.name != 'claude' || c.countForCi) {
      return false;
    }
    final Uri? proxy = Uri.tryParse(c.box);
    if (proxy == null ||
        !const <String>{'http', 'https'}.contains(proxy.scheme) ||
        !const <String>{'127.0.0.1', '::1', 'localhost'}.contains(proxy.host) ||
        proxy.hasQuery ||
        proxy.hasFragment ||
        c.box.contains(r'\')) {
      return false;
    }
    final Object? data = jsonDecode(_small(c.configPath(workersConfig)));
    if (data is! Map || data['desk'] != c.desk || data['box'] != c.box) {
      return false;
    }
    final Object? repo = data['projectRepository'];
    if (repo is! String ||
        !RegExp(r'^[a-z0-9-]+/[a-z0-9_.-]+$').hasMatch(repo)) {
      return false;
    }
    final String route = proxy.path
        .toLowerCase()
        .replaceFirst(RegExp(r'/+$'), '')
        .replaceFirst(RegExp(r'\.git$'), '');
    return route.endsWith('/$repo');
  }

  /// Bind consent to mailbox identity, not to credentials, subscription
  /// renewals or the number of slots. Keep raw URLs out of persisted data.
  static HeavyProjectCloud? read(String? workersConfig) {
    if (workersConfig == null ||
        !File(workersConfig).isAbsolute ||
        !File(workersConfig).existsSync()) {
      return null;
    }
    final Object? workers = jsonDecode(_small(workersConfig));
    if (workers is! Map || workers['workers'] is! List) return null;
    final List<CloudPool> pools = schedCloudPools(workersConfig).toList();
    if (pools.isEmpty ||
        pools.any((CloudPool c) => !_mailbox(c, workersConfig))) {
      return null;
    }
    return HeavyProjectCloud._(
      _digest(<Object>[
        for (final CloudPool c in pools)
          <String>[c.provider.name, c.box.trim()],
      ]),
      pools
          .map(
            (CloudPool c) => c.provider.name == 'claude' ? 'Claude' : 'Codex',
          )
          .join(' / '),
      <String, String>{
        for (final CloudPool c in pools)
          for (int i = 1; i <= c.machines; i++)
            c.provider.nodeName(i): _digest(c.box.trim()),
      },
    );
  }
}

enum HeavyProjectChoice { pending, allow, local, later }

class HeavyProjectRecord {
  const HeavyProjectRecord._({
    required this.id,
    required this.name,
    required this.destination,
    required this.providers,
    required this.task,
    required this.choice,
    required this.time,
    required this.revision,
  });
  final String id;
  final String name;
  final String destination;
  final String providers;
  final String task;
  final HeavyProjectChoice choice;
  final DateTime time;
  final int revision;

  /// A checked tree is valid only under the exact grant that prepared it.
  /// These empty local markers live in the rotating bare store, never in
  /// the git tree. The daemon still checks the current choice and mailbox.
  File checkedSnapshot(String store, String repo, String commit, String tree) {
    final String digest = _digest(<Object>[
      repo,
      commit,
      tree,
      destination,
      revision,
      time.millisecondsSinceEpoch,
    ]);
    return File(p.join(store, 'project-checked-$digest'));
  }

  /// A stale response cannot approve the same repository for a new mailbox.
  String get code => _digest(<String>[id, destination]).substring(0, 12);

  Map<String, Object?> toJson() => <String, Object?>{
    'version': 1,
    'id': id,
    'name': name,
    'destination': destination,
    'providers': providers,
    'task': task,
    'choice': choice.name,
    'time': time.millisecondsSinceEpoch,
    'revision': revision,
  };

  static HeavyProjectRecord? parse(Object? data, String id) {
    if (data is! Map ||
        data['version'] != 1 ||
        data['id'] != id ||
        !_id.hasMatch(id)) {
      return null;
    }
    final Object? name = data['name'],
        dest = data['destination'],
        providers = data['providers'],
        task = data['task'],
        revision = data['revision'],
        time = data['time'];
    final HeavyProjectChoice? choice = HeavyProjectChoice.values
        .where((HeavyProjectChoice c) => c.name == data['choice'])
        .firstOrNull;
    if (name is! String ||
        heavyProjectLabel(name) != name ||
        dest is! String ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(dest) ||
        providers is! String ||
        !const <String>{
          'Claude',
          'Codex',
          'Claude / Codex',
        }.contains(providers) ||
        task is! String ||
        !RegExp(r'^[a-zA-Z0-9. _-]{1,48}$').hasMatch(task) ||
        choice == null ||
        revision is! int ||
        revision < 1 ||
        revision > 0x7fffffff ||
        time is! int ||
        time < 0 ||
        time > 8640000000000000) {
      return null;
    }
    return HeavyProjectRecord._(
      id: id,
      name: name,
      destination: dest,
      providers: providers,
      task: task,
      choice: choice,
      revision: revision,
      time: DateTime.fromMillisecondsSinceEpoch(time),
    );
  }

  bool get allowed => choice == HeavyProjectChoice.allow;
  String get status => switch (choice) {
    HeavyProjectChoice.pending => '待确认',
    HeavyProjectChoice.allow => '允许上云',
    HeavyProjectChoice.local => '只在本机',
    HeavyProjectChoice.later => '稍后提醒',
  };
}

/// No approval is written during discovery. Lock across the read and
/// write so concurrent agents cannot both ask or undo the user's answer.
/// Never fall back to an old 'allow' on read error or corruption.
class HeavyProjectStore {
  HeavyProjectStore(Directory stateDir, {DateTime Function()? clock})
    : dir = Directory(p.join(stateDir.path, 'project-choices')),
      _clock = clock ?? DateTime.now;
  final Directory dir;
  final DateTime Function() _clock;
  File _file(String id) => File(p.join(dir.path, '$id.json'));

  bool _usable() {
    if (!dir.isAbsolute ||
        !dir.existsSync() ||
        FileSystemEntity.typeSync(dir.path, followLinks: false) !=
            FileSystemEntityType.directory) {
      return false;
    }
    return _outsideGit(Directory(dir.resolveSymbolicLinksSync()));
  }

  bool _outsideGit(Directory start) {
    // Never accept a policy checked into a project, including when
    // FUSHI_HEAVY_DIR was supplied by a shell command.
    for (Directory d = start; ; d = d.parent) {
      if (FileSystemEntity.typeSync(
            p.join(d.path, '.git'),
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound) {
        return false;
      }
      if (d.parent.path == d.path) break;
    }
    return true;
  }

  HeavyProjectRecord? read(String id) {
    if (!_id.hasMatch(id)) return null;
    try {
      if (!_usable()) return null;
      final File f = _file(id);
      if (!f.existsSync()) return null;
      return HeavyProjectRecord.parse(
        jsonDecode(_small(f.path, limit: 4096)),
        id,
      );
    } on FormatException {
      return null;
    } on FileSystemException {
      return null;
    }
  }

  List<HeavyProjectRecord> list() {
    if (!_usable()) return <HeavyProjectRecord>[];
    final List<HeavyProjectRecord> rows = <HeavyProjectRecord>[];
    for (final File f in dir.listSync(followLinks: false).whereType<File>()) {
      if (p.extension(f.path) != '.json') continue;
      final HeavyProjectRecord? r = read(p.basenameWithoutExtension(f.path));
      if (r != null) rows.add(r);
    }
    return rows..sort(
      (HeavyProjectRecord a, HeavyProjectRecord b) => b.time.compareTo(a.time),
    );
  }

  T _locked<T>(T Function() action) {
    if (!dir.isAbsolute || !_outsideGit(dir)) {
      throw const FormatException('no local state');
    }
    dir.createSync(recursive: true);
    if (!_usable()) {
      throw const FormatException('unsafe project choice directory');
    }
    final File lock = File(p.join(dir.path, 'choices.lock'));
    if (lock.existsSync() && !_plainFile(lock.path)) {
      throw const FormatException('unsafe lock');
    }
    final RandomAccessFile handle = lock.openSync(mode: FileMode.append);
    try {
      handle.lockSync(FileLock.blockingExclusive);
      return action();
    } finally {
      handle.closeSync();
    }
  }

  void _save(HeavyProjectRecord r) {
    final File dest = _file(r.id);
    final File tmp = File('${dest.path}.$pid.tmp');
    tmp.createSync(exclusive: true);
    try {
      tmp.writeAsStringSync('${jsonEncode(r.toJson())}\n', flush: true);
      tmp.renameSync(dest.path);
    } finally {
      if (tmp.existsSync()) tmp.deleteSync();
    }
  }

  /// Return a notice only for a newly due project. An unanswered notice
  /// is quiet for a day, an explicit deferral for a week.
  HeavyProjectRecord? notice(
    HeavyProject project,
    HeavyProjectCloud cloud,
    String task,
  ) => _locked<HeavyProjectRecord?>(() {
    final DateTime now = _clock();
    final HeavyProjectRecord? old = read(project.id);
    if (old != null) {
      if (old.choice == HeavyProjectChoice.local) return null;
      if (old.destination == cloud.key) {
        if (old.allowed) return null;
        final Duration quiet = old.choice == HeavyProjectChoice.later
            ? const Duration(days: 7)
            : const Duration(days: 1);
        if (now.difference(old.time) < quiet) return null;
      }
    }
    final HeavyProjectRecord r = HeavyProjectRecord._(
      id: project.id,
      name: project.name,
      destination: cloud.key,
      providers: cloud.providers,
      task: task,
      choice: HeavyProjectChoice.pending,
      revision: (old?.revision ?? 0) + 1,
      time: now,
    );
    _save(r);
    return r;
  });

  HeavyProjectRecord decide(String code, HeavyProjectChoice choice) =>
      _locked<HeavyProjectRecord>(() {
        if (!_code.hasMatch(code)) {
          throw const FormatException('invalid project identifier');
        }
        final List<HeavyProjectRecord> rows = list()
            .where((HeavyProjectRecord r) => r.code == code)
            .toList();
        if (rows.length != 1) {
          throw const FormatException('unknown or stale project identifier');
        }
        final HeavyProjectRecord old = rows.single;
        if (old.allowed && choice == HeavyProjectChoice.allow) return old;
        final HeavyProjectRecord r = HeavyProjectRecord._(
          id: old.id,
          name: old.name,
          destination: old.destination,
          providers: old.providers,
          task: old.task,
          choice: choice,
          revision: old.revision + 1,
          time: choice == HeavyProjectChoice.pending
              ? DateTime.fromMillisecondsSinceEpoch(0)
              : _clock(),
        );
        _save(r);
        return r;
      });
}

String heavyProjectStoreTag(String common) => sha1
    .convert(utf8.encode(common.replaceAll(r'\', '/').toLowerCase()))
    .toString()
    .substring(0, 10);

/// Recheck in the client before building a snapshot as well as in the
/// shared daemon immediately before sending it. A marker, path, job flag
/// or stale copy of a project choice is never sufficient.
bool heavyProjectMayUpload({
  required String repoId,
  required String? root,
  required Directory stateDir,
  required String? workersConfig,
  String? snapshotRepo,
  String? snapshotCommit,
  String? snapshotTree,
  String? nodeName,
  String? mailbox,
}) {
  final String? id = heavyProjectId(repoId);
  if (id == null || root == null || !Directory(root).isAbsolute) return false;
  try {
    final HeavyProjectRecord? record = HeavyProjectStore(stateDir).read(id);
    if (record == null || !record.allowed) return false;
    final HeavyProject? project = HeavyProject.at(root);
    if (project == null || project.id != id) return false;
    final HeavyProjectCloud? cloud = HeavyProjectCloud.read(workersConfig);
    if (cloud == null ||
        record.destination != cloud.key ||
        (nodeName != null && !cloud.nodes.containsKey(nodeName))) {
      return false;
    }
    if (mailbox != null &&
        (nodeName == null ||
            cloud.nodes[nodeName] != _digest(mailbox.trim()))) {
      return false;
    }
    if (snapshotRepo == null) {
      return snapshotCommit == null && snapshotTree == null && nodeName == null;
    }
    if (snapshotCommit == null || snapshotTree == null) return false;
    final String store = Directory(snapshotRepo).resolveSymbolicLinksSync();
    final String expected = Directory(
      p.join(stateDir.path, 'guest'),
    ).resolveSymbolicLinksSync();
    final String suffix = p.basename(store);
    final String prefix = '$repoId-${heavyProjectStoreTag(project.common)}-';
    if (!Directory(snapshotRepo).isAbsolute ||
        _key(p.dirname(store)) != _key(expected) ||
        !suffix.startsWith(prefix) ||
        !RegExp(r'^[0-9]+[.]git$').hasMatch(suffix.substring(prefix.length))) {
      return false;
    }
    final File checked = record.checkedSnapshot(
      store,
      repoId,
      snapshotCommit,
      snapshotTree,
    );
    if (!_plainFile(checked.path) || checked.lengthSync() != 0) return false;
    final String link = _small(
      p.join(store, 'objects', 'info', 'alternates'),
      limit: 8192,
    ).trim();
    return _key(p.normalize(link)) == _key(p.join(project.common, 'objects'));
  } on FileSystemException {
    return false;
  } on FormatException {
    return false;
  }
}
