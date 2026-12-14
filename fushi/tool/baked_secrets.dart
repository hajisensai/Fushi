// Baked-in secrets: the untracked `*_secret.dart` files under fushi/lib.
//
// A key the app ships inside its binary (Google desktop OAuth secret, log
// upload endpoint + token, dandanplay, TMDB, OpenSubtitles, AcoustID) lives in
// `<name>_secret.dart`, which is gitignored and never tracked. Next to it sits
// the tracked template `<name>_secret.example.dart` holding the empty defaults.
// This file turns every template whose target is missing into that target, so
// a fresh clone, a new worktree, a CI job or a dist worker compiles; CI's
// .github/actions/provide-baked-secrets writes the real values into the same
// paths, and on a dev machine the real values are simply edited into the
// untracked file (tool/setup_worktree.ps1 copies them from the main checkout).
//
// Why not a tracked placeholder hidden with `git update-index --skip-worktree`
// (the old scheme): the bit lives in one worktree's index and any concurrent
// index write drops it; from then on the real value is an ordinary local
// modification that `git add -u` stages. That is how merge commit 28ddd5347e
// (2026-12-01) committed the real log upload token
// (docs/bugs/BUG-5786-secret-files-tracked.md). An untracked, ignored path
// cannot be staged by accident; the guard tool/git_hooks/secret_guard.sh
// (pre-commit / pre-merge-commit hooks, the pre-push gate and
// history-guard.yml, over the index and every pushed commit) rejects
// `git add -f`, non-empty templates and a non-empty value assigned to a
// template's constant in any other file.
//
// Run from fushi/tool/gen_i18n.dart, which every place that analyzes, tests or
// builds the app runs first (see its header).
import 'dart:io';

/// Suffix of a tracked template; the target drops `.example`.
const String bakedSecretTemplateSuffix = '_secret.example.dart';

/// Suffix of an untracked target.
const String bakedSecretTargetSuffix = '_secret.dart';

/// One baked-in secret: the tracked [template] and the untracked [target].
class BakedSecretFile {
  const BakedSecretFile(this.template, this.target);

  final File template;
  final File target;
}

/// Every `*_secret.example.dart` under `<app>/lib`, sorted by path.
List<BakedSecretFile> bakedSecretFiles(Directory app) {
  final Directory lib = Directory('${app.path}/lib');
  if (!lib.existsSync()) return const <BakedSecretFile>[];
  final List<BakedSecretFile> out =
      <BakedSecretFile>[
        for (final FileSystemEntity e in lib.listSync(recursive: true))
          if (e is File && e.path.endsWith(bakedSecretTemplateSuffix))
            BakedSecretFile(
              e,
              File(
                e.path.substring(
                      0,
                      e.path.length - bakedSecretTemplateSuffix.length,
                    ) +
                    bakedSecretTargetSuffix,
              ),
            ),
      ]..sort(
        (BakedSecretFile a, BakedSecretFile b) =>
            a.template.path.compareTo(b.template.path),
      );
  return out;
}

/// The first lines of a target generated from [templateName].
String bakedSecretGeneratedHeader(String templateName) =>
    '// Generated from $templateName by fushi/tool/baked_secrets.dart.\n'
    '// Untracked (.gitignore): real values for this machine go here and never\n'
    '// into git. Delete this file to reset it to the empty defaults.\n';

/// Creates each missing target from its template; returns the targets it
/// wrote. Existing targets (real values, or an earlier copy) are left alone.
List<File> ensureBakedSecretFiles(Directory app) {
  final List<File> written = <File>[];
  for (final BakedSecretFile f in bakedSecretFiles(app)) {
    if (f.target.existsSync()) continue;
    final String name = f.template.uri.pathSegments.last;
    f.target.writeAsStringSync(
      bakedSecretGeneratedHeader(name) + f.template.readAsStringSync(),
    );
    written.add(f.target);
  }
  return written;
}
