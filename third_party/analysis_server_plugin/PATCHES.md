# Fushi local changes

Upstream: `analysis_server_plugin` 0.3.26 (pub.dev),
https://github.com/dart-lang/sdk/tree/main/pkg/analysis_server_plugin.
`lib/`, `LICENSE`, `README.md` and `CHANGELOG.md` are the published files.
`pubspec.yaml` drops `resolution: workspace` and the dev dependencies (the
upstream tests are not vendored).

## Keep the requested analysis scope (BUG-6161)

`lib/src/plugin_server.dart`, `_handleAnalysisSetConfigurations`: upstream
rebuilds the context collection from each existing context's root directory.
For `dart analyze <file>` the context root is the whole pub workspace, so the
plugin isolate analyzed every Dart file in the repository (14,210 files for
three named files) and a targeted analyze cost as much as a full one. The
patch rebuilds from `_computeEffectiveIncludedPaths()`, the same scope the
`setContextRoots` and `setAnalysisRoots` handlers use.

## Resolve each library once (BUG-6470)

`lib/src/plugin_server.dart`, `_collectResolvedUnit`, `_finishResolvedLibrary`
and `_handleResolvedLibrary` (upstream: `_handleResolvedUnit`): adding a file
makes the driver resolve its whole library and report every unit. Upstream
keeps only the defining unit and then calls `getResolvedLibrary`, which
resolves the same library a second time. The patch collects the units as they
are reported (one after another, no other event in between) and runs the rules
on them; the next event of any other kind, or a unit of another library, ends
the library. It does not count units, so a missing or repeated part cannot
leave a library waiting.

## No fine-grained dependencies (BUG-6470)

`lib/src/plugin_server.dart`, `_createContextCollection`: upstream passes
`withFineDependencies: true`. It records, per library, which elements of other
libraries were used, so that an edit re-resolves fewer dependents. A one-shot
`flutter analyze` never reads those records (it turns them off in the analysis
server itself) and they cost over a gigabyte here. The patch passes `false`.
Cost: in an IDE, changing the API of a library re-runs the plugin rules on
every analyzed library that depends on it, not only on those that used the
changed element. Editing a function body still re-runs only that library.

Nothing else differs from the published package.

## How it is used

The analysis server resolves the plugin entry package by itself. Every
`analysis_options.yaml` that mounts `fushi_lints` carries

```yaml
plugins:
  dependency_overrides:
    analysis_server_plugin:
      path: <relative>/third_party/analysis_server_plugin
```

`packages/fushi_lints/tool/gate.dart` rejects a mount without it.
`packages/fushi_lints/lib/src/host/plugin_host.dart` drives the same copy
without an analysis server (`fushi/tool/analyze.dart`, the second step of
every analyze that heavy.dart, the workers and CI run).

## Upgrading and removal

This copy pins `analyzer` exactly and `packages/fushi_lints/pubspec.yaml`
overrides `analysis_server_plugin` with it, so raising `analyzer` there does
not resolve until this copy is raised too: copy the new upstream `lib/` and
reapply the patches that are still needed.
`packages/fushi_lints/test/plugin_server_override_test.dart` checks that
override and guards the scope patch;
`packages/fushi_lints/test/plugin_server_resolves_once_test.dart` runs this
copy and fails when either BUG-6470 patch is lost.
Remove this directory, the overrides and the gate check once an upstream
release does all three by itself.
