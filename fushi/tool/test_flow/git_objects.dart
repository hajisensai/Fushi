// Whether this clone has an object, without asking where it came from
// (BUG-6923).
//
// In a partial clone (`remote.<name>.promisor`) git answers "is <id> here?"
// for one that is not by trying to download it and then, downloaded or not
// (GIT_NO_LAZY_FETCH=1 leaves only the download out), by walking every object
// of every promisor pack to tell a missing object from a promised one: more
// than 60 s at full CPU in a clone with 12870 such packs and 1.68 million
// objects (2026-12-30), silent, for every single lookup. It does so for
// whatever repository its *configuration* describes, so a lookup that may
// come out empty runs in a repository whose configuration names no promisor,
// with the clone's object directory as its own: the same objects, and "not
// here" in a tenth of a second.
//
// Only for looking. What a command needs and the clone lacks has to be
// downloaded in the clone itself.
import 'dart:convert';
import 'dart:io';

/// The object directory of a checkout, from what `git rev-parse
/// --path-format=absolute --git-path objects` said there: git's own word for
/// it (a linked worktree's is the main checkout's; its `info/alternates`
/// come with it). It may itself begin or end with a space.
String gitObjectsDirOf(String stdout) =>
    stdout.replaceFirst(RegExp(r'\r?\n$'), '');

/// Makes a git command use the object directory [objects] in place of its
/// own repository's. (Not GIT_ALTERNATE_OBJECT_DIRECTORIES: that is a list
/// with a separator of its own on each platform, and it would add the other
/// repository's objects to the answer.)
Map<String, String> gitObjectsEnvironment(String objects) => <String, String>{
  'GIT_OBJECT_DIRECTORY': objects,
};

/// Formats one object directory for `GIT_ALTERNATE_OBJECT_DIRECTORIES`.
///
/// Git splits that variable on `:` (POSIX) or `;` (Windows), unless an entry
/// begins with `"`, in which case Git parses it with C-style unquoting
/// (`unquote_c_style`: `\` and `"` are escaped, and `;` / `:` inside are
/// literal). Always quoting lets paths containing `;`, `:`, `"`, `\` or
/// spaces work uniformly across platforms without bailing out.
String gitQuoteAlternateObjectDir(String objects) {
  final StringBuffer out = StringBuffer('"');
  for (int i = 0; i < objects.length; i++) {
    final int code = objects.codeUnitAt(i);
    switch (code) {
      case 0x5c: // \
        out.write(r'\\');
      case 0x22: // "
        out.write(r'\"');
      case 0x07:
        out.write(r'\a');
      case 0x08:
        out.write(r'\b');
      case 0x09:
        out.write(r'\t');
      case 0x0a:
        out.write(r'\n');
      case 0x0b:
        out.write(r'\v');
      case 0x0c:
        out.write(r'\f');
      case 0x0d:
        out.write(r'\r');
      default:
        if (code < 0x20 || code == 0x7f) {
          out.write('\\${code.toRadixString(8).padLeft(3, '0')}');
        } else {
          out.writeCharCode(code);
        }
    }
  }
  out.write('"');
  return out.toString();
}

/// Makes a git command also search [objects] as an alternate object directory.
Map<String, String> gitAlternateObjectsEnvironment(String objects) =>
    <String, String>{
      'GIT_ALTERNATE_OBJECT_DIRECTORIES': gitQuoteAlternateObjectDir(objects),
    };

/// Which of [ids] (commit ids; a tag's counts as its commit) the clone at
/// [root] has. Throws a [ProcessException] when git cannot tell.
Set<String> commitsHere(String root, Iterable<String> ids) {
  final List<String> asked = <String>{...ids}.toList();
  if (asked.isEmpty) return <String>{};
  ProcessResult checked(ProcessResult r, String what) {
    if (r.exitCode == 0) return r;
    throw ProcessException(
      'git',
      const <String>[],
      '$what: ${'${r.stderr}'.trim()}',
      r.exitCode,
    );
  }

  final ProcessResult dir = Process.runSync(
    'git',
    <String>['rev-parse', '--path-format=absolute', '--git-path', 'objects'],
    workingDirectory: root,
    stdoutEncoding: utf8,
    stderrEncoding: utf8,
  );
  final String objects = gitObjectsDirOf('${checked(dir, 'rev-parse').stdout}');
  // The least git takes for a repository, without any configuration.
  final Directory bare = Directory.systemTemp.createTempSync('git_objects_');
  try {
    File('${bare.path}/HEAD').writeAsStringSync('ref: refs/heads/none\n');
    Directory('${bare.path}/refs').createSync();
    final ProcessResult found = checked(
      Process.runSync(
        'git',
        <String>['rev-list', '--no-walk', '--ignore-missing', ...asked, '--'],
        workingDirectory: bare.path,
        environment: <String, String>{
          'GIT_DIR': bare.path,
          ...gitObjectsEnvironment(objects),
        },
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      ),
      'rev-list',
    );
    return <String>{
      for (final String line in '${found.stdout}'.split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    };
  } finally {
    bare.deleteSync(recursive: true);
  }
}
