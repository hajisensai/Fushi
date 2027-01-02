// tests-for-changes: fushi/tool/sched/**
// Which files the scheduler is made of, and its behaviour as one hash. Apart
// from sched_launch.dart, and with next to nothing to compile: a workflow
// gives develop's scheduler its number with a bare Dart SDK, no packages
// (sched_generation.dart). So dart: libraries only.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

/// The files the daemon is built from: tool/sched.dart, everything under
/// tool/sched/, and every file under tool/ those import (relative imports,
/// transitively). Sorted, absolute.
List<String> schedSourceFiles(String toolDir) {
  final String root = Directory(toolDir).absolute.path.replaceAll(r'\', '/');
  final Set<String> seen = <String>{};
  final List<String> todo = <String>['$root/sched.dart'];
  final Directory schedDir = Directory('$root/sched');
  if (schedDir.existsSync()) {
    for (final FileSystemEntity e in schedDir.listSync(recursive: true)) {
      if (e is File && e.path.endsWith('.dart')) {
        todo.add(e.absolute.path.replaceAll(r'\', '/'));
      }
    }
  }
  final RegExp directive = RegExp(
    r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
    multiLine: true,
  );
  while (todo.isNotEmpty) {
    final String path = schedNormalPath(todo.removeLast());
    if (!seen.add(path)) continue;
    final File f = File(path);
    if (!f.existsSync()) continue;
    for (final RegExpMatch m in directive.allMatches(f.readAsStringSync())) {
      final String uri = m.group(1)!;
      if (uri.contains(':')) continue; // dart: / package:
      todo.add('${f.parent.path.replaceAll(r'\', '/')}/$uri');
    }
  }
  return seen.toList()..sort();
}

String schedNormalPath(String path) {
  final List<String> out = <String>[];
  for (final String part in path.split('/')) {
    if (part == '..' && out.isNotEmpty && out.last != '..') {
      out.removeLast();
    } else if (part != '.') {
      out.add(part);
    }
  }
  return out.join('/');
}

/// Files under tool/ (relative to it) the daemon needs at run time besides
/// its code. The daemon runs from bin/ with <state>/sched as its working
/// directory, outside every checkout, so it must never read a checkout's
/// file by a relative path or by where its script is: the launcher copies
/// these next to the kernel ([schedCompileKernel], `<hash>.res/`), they
/// count in the source and behaviour hashes like code, and the daemon loads
/// them once at start ([SchedResources.load]) and fails right there when
/// one is missing.
const List<String> kSchedResourceFiles = <String>['dist_test/worker_slot.sh'];

/// Which scheduler is the released one (relative to tool/):
/// `{"generation": N, "behaviourHash": "..."}`. Written on develop only, after
/// a merge (sched_generation.dart --settle).
const String kSchedGenerationFile = 'sched/sched_generation.json';

/// The line that holds the number of this scheduler, in
/// sched/sched_protocol.dart.
final RegExp kSchedGenerationLine = RegExp(
  r'^const int kSchedGeneration = (\d+);',
  multiLine: true,
);

/// The daemon's behaviour as text: the code of [schedSourceFiles] and of
/// [kSchedResourceFiles] with full-line comments (`//`, `#` in the
/// resources) and all whitespace taken out, so a comment, a
/// reformat or a doc edit leaves it alone and any code change does not.
///
/// Without [kSchedGenerationLine]: the number is given to a behaviour and is no
/// part of it. So a checkout made between a merge and its number has the
/// behaviour that the record then names.
///
/// Whether the machine's shared daemon may serve a checkout goes by this hash
/// ([schedScope]), and a released daemon is replaced by generation alone, never
/// by its source hash (released checkouts of different source would replace
/// each other's daemon back and forth); one that is not released
/// ([SchedEndpoint.released]) by any released code. A private daemon serves one
/// checkout and is replaced whenever its source hash differs from the
/// checkout's (sched_client.dart _connect: the branch moved on).
String schedBehaviourHash(String toolDir) {
  final String root = Directory(toolDir).absolute.path.replaceAll(r'\', '/');
  final BytesBuilder b = BytesBuilder(copy: false);
  final RegExp space = RegExp(r'\s+');
  for (final String path in schedSourceFiles(toolDir)) {
    final String rel = path.startsWith(root)
        ? path.substring(root.length)
        : path;
    final String code = File(path)
        .readAsLinesSync()
        .where(
          (String l) =>
              !l.trimLeft().startsWith('//') &&
              !kSchedGenerationLine.hasMatch(l),
        )
        .join('\n')
        .replaceAll(space, '');
    b.add(utf8.encode('file $rel\n$code\n'));
  }
  for (final String rel in kSchedResourceFiles) {
    final String code = File('$root/$rel')
        .readAsLinesSync()
        .where((String l) => !l.trimLeft().startsWith('#'))
        .join('\n')
        .replaceAll(space, '');
    b.add(utf8.encode('resource $rel\n$code\n'));
  }
  return _fingerprint(b.takeBytes());
}

/// 128 bits over [bytes]: FNV-1a (64 bit), forwards and backwards. Tells our
/// own versions apart; nothing relies on it against somebody who forges one.
String _fingerprint(List<int> bytes) {
  const int prime = 0x100000001b3;
  int a = 0xcbf29ce484222325;
  int b = a;
  for (int i = 0; i < bytes.length; i++) {
    a = (a ^ bytes[i]) * prime;
    b = (b ^ bytes[bytes.length - 1 - i]) * prime;
  }
  String hex(int v) => <int>[
    v >>> 32,
    v & 0xffffffff,
  ].map((int w) => w.toRadixString(16).padLeft(8, '0')).join();
  return '${hex(a)}${hex(b)}';
}
